import FanCore
import Foundation

/// One speed for each fan. nil is Automatic.
public typealias Speeds = [Int?]

public struct Preset: Codable, Equatable {
    public var name: String
    public var speeds: Speeds
    public init(name: String, speeds: Speeds) { self.name = name; self.speeds = speeds }
}

/// The saved settings of the app.
public final class Settings {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var lastSpeeds: Speeds {
        get { (defaults.array(forKey: "lastSpeeds") as? [Int])?.map { $0 > 0 ? $0 : nil } ?? [] }
        set { defaults.set(newValue.map { $0 ?? 0 }, forKey: "lastSpeeds") }
    }
    public var linked: Bool {
        get { defaults.object(forKey: "linked") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "linked") }
    }
    /// A new name when the check changes, so that it runs again.
    /// The Mac model on which the fan check passed, and the model for which the user accepted the beta.
    public var checkedModel: String? {
        get { defaults.string(forKey: "checkedModel2") }
        set { defaults.set(newValue, forKey: "checkedModel2") }
    }
    public var acceptedModel: String? {
        get { defaults.string(forKey: "acceptedModel") }
        set { defaults.set(newValue, forKey: "acceptedModel") }
    }
    public var presets: [Preset] {
        get { defaults.data(forKey: "presets").flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "presets") }
    }
}

/// What the user wants, and what the helper confirmed. Use it on the main queue only.
public final class FanSession {
    public let fans: FanController
    public let settings: Settings
    public private(set) var speeds: Speeds
    /// One line about the last fault, or nil.
    public private(set) var notice: String?
    public var onChange: () -> Void = {}
    /// After wake, the helper can still refuse a speed for a short time.
    public var wakeRetryDelay: TimeInterval = 2

    /// The time that the fan check waits for a speed, and the time between two looks.
    public var checkTime: TimeInterval = 30, checkStep: TimeInterval = 0.5

    /// Set on a model that is not tested. The first speed then starts a fan check.
    private let uncheckedModel: String?
    public let adaptiveCooling: Bool
    private let client: HelperClient
    private var confirmed: Speeds
    private var running = false
    private var next: Speeds?
    private var checkWakeLater = false
    private var wakeRetries = 0
    private var ending = false
    private var poweringOff = false
    /// Each fall back to Automatic starts a new generation. The result of an older command is then ignored.
    private var generation = 0
    private var allAutomatic: Speeds { fans.limits.map { _ in nil } }

    /// - Parameter fans: used only to read.
    /// - Parameter betaModel: the model of this Mac when it is not tested, or nil.
    public init(fans: FanController, client: HelperClient, settings: Settings, betaModel: String? = nil, adaptiveCooling: Bool = false) {
        self.adaptiveCooling = adaptiveCooling && !fans.hasSwitch && betaModel == nil
        uncheckedModel = betaModel
        self.fans = fans; self.client = client; self.settings = settings
        speeds = fans.limits.map { _ in nil }
        confirmed = speeds
        let automatic = speeds
        // The low speed must not return after wake or login, so Automatic becomes the last speed.
        client.onCancelledNow = { if $0.heat { settings.lastSpeeds = automatic } }
        client.onCancelled = { [weak self] in self?.cancelled($0) }
        client.onLost = { [weak self] in self?.lost() }
    }

    public var states: [FanState?] { fans.limits.indices.map { try? fans.state($0) } }
    public var fullBlast: Speeds { fans.limits.map(\.max) }
    public var isBeta: Bool { uncheckedModel != nil }
    /// On an M4, macOS controls no fan while one is manual, so the fans always go together.
    public var mustLink: Bool { fans.hasSwitch }
    public var isLinked: Bool { mustLink || settings.linked }
    /// On an M4, macOS needs some seconds to release the fans. `isReturning`: no speed is wanted, but the switch is still on.
    public var isWaitingForRelease: Bool { mustLink && running && speeds.contains { $0 != nil } }
    public var isReturning: Bool { mustLink && speeds.allSatisfy { $0 == nil } && fans.isReturning }

    // MARK: Commands

    /// Sets one fan, or all fans when they are linked. nil is Automatic.
    public func set(fan: Int, to rpm: Int?) {
        apply(fans.limits.indices.map { isLinked || $0 == fan ? rpm : speeds[$0] })
    }

    public func apply(_ wanted: Speeds) {
        guard !ending else { return }
        poweringOff = false // the user is still here, so the shutdown was cancelled
        var wanted = wanted + allAutomatic
        if mustLink, let highest = wanted.compactMap({ $0 }).max() { wanted = wanted.map { $0 ?? highest } }
        speeds = zip(fans.limits, wanted).map { limits, rpm in rpm.map(limits.clamp) }
        notice = nil
        if running, mustLink, speeds == allAutomatic {
            // Do not wait until macOS releases the fans. The helper stops its command and returns them when the connection ends.
            generation += 1
            running = false; checkWakeLater = false; next = nil
            confirmed = speeds
            settings.lastSpeeds = speeds
            client.close()
        } else if running { next = speeds } else { send(speeds) }
        onChange()
    }

    /// Sends the last speed again. Use it one time, at start.
    public func restore() {
        let last = settings.lastSpeeds
        if last.contains(where: { $0 != nil }) { apply(last) }
    }

    /// Sends the speed again only if sleep cleared it.
    public func afterWake() {
        wakeRetries = 3
        checkWakeLater = running
        guard !running, speeds.contains(where: { $0 != nil }) else { return }
        let held = zip(states, speeds).allSatisfy { state, rpm in
            guard let rpm else { return true }
            guard let state, state.mode == .manual else { return false }
            return adaptiveCooling ? state.target >= rpm : state.target == rpm
        }
        if !held { send(speeds) }
    }

    /// The Mac shuts down or the app quits. The helper returns the fans to Automatic. The last speed stays saved.
    public func end() {
        ending = true
        client.closeAndWait()
    }
    /// launchd can stop the helper before the app at shutdown. That is not a fault.
    /// The user can also cancel the shutdown, so control continues.
    public func powerOff() { poweringOff = true }

    // MARK: Helper

    private func send(_ wanted: Speeds) {
        var commands: [FanCommand] = []
        // The helper has no command for one fan to Automatic. Return all, then set the others again.
        let states = states
        if wanted.indices.contains(where: { wanted[$0] == nil && (confirmed[$0] != nil || states[$0]?.mode == .manual) }) {
            commands.append(.auto)
        }
        if adaptiveCooling && wanted == fullBlast {
            commands.append(.fullBlast)
        } else {
            for (fan, rpm) in wanted.enumerated() { if let rpm { commands.append(.set(fan: fan, rpm: rpm)) } }
        }
        guard !commands.isEmpty else { return settings.lastSpeeds = wanted }
        running = true
        if let uncheckedModel, settings.checkedModel != uncheckedModel, wanted.contains(where: { $0 != nil }) {
            return check(uncheckedModel, then: wanted)
        }
        let current = generation
        client.run(commands) { [weak self] in if self?.generation == current { self?.finished(wanted, $0) } }
    }

    private func finished(_ wanted: Speeds, _ result: Result<Void, ClientError>) {
        running = false
        guard !ending else { return }
        switch result {
        case .success:
            confirmed = wanted
            settings.lastSpeeds = wanted
            if let next { self.next = nil; send(next) }
            else if wanted.allSatisfy({ $0 == nil }) { client.close() }
            else if checkWakeLater { afterWake() }
        case .failure(.refused("sleeping")):
            // Not a fault: the Mac goes to sleep. The speed stays, and the wake sends it again.
            next = nil
            if wakeRetries > 0 {
                wakeRetries -= 1
                DispatchQueue.main.asyncAfter(deadline: .now() + wakeRetryDelay) { [weak self] in self?.retryAfterWake() }
            }
        case .failure(let error): fallBack(error.description)
        }
        onChange()
    }

    // MARK: Fan check

    /// One time on a model that is not tested: set a middle speed, see that the fans follow, return to Automatic and see that too.
    private func check(_ model: String, then wanted: Speeds) {
        let current = generation
        let middle = fans.limits.map { ($0.min + $0.max) / 2 }
        notice = "Checking the fans of this Mac. This can take two minutes"
        func isCurrent() -> Bool { generation == current && !ending }
        func failed(_ why: String) { if isCurrent() { fallBack("Fan check failed: \(why). FanTerm does not control this Mac"); onChange() } }
        client.run(middle.enumerated().map { .set(fan: $0, rpm: $1) }) { [self] result in
            guard isCurrent() else { return }
            if case .failure(let error) = result { return failed(error.description) }
            wait(checkTime, while: isCurrent, for: { [self] in
                zip(fans.limits.indices, middle).allSatisfy { fan, rpm in abs((fans.rpm(fan) ?? 0) - rpm) <= rpm * 15 / 100 }
            }) { [self] followed in
                // Automatic in each case, also when the fans did not follow.
                client.run([.auto]) { [self] result in
                    guard isCurrent() else { return }
                    if case .failure(let error) = result { return failed(error.description) }
                    guard followed else { return failed("the fans did not reach \(middle[0]) RPM") }
                    wait(checkTime, while: isCurrent, for: { [self] in fans.isAutomatic }) { [self] returned in
                        guard returned else { return failed("macOS did not take the fans again") }
                        settings.checkedModel = model
                        notice = nil; running = false
                        let last = next ?? wanted
                        next = nil
                        send(last)
                        onChange()
                    }
                }
            }
        }
    }

    private func wait(_ seconds: TimeInterval, while isCurrent: @escaping () -> Bool, for check: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        guard isCurrent() else { return }
        if check() { return done(true) }
        guard seconds > 0 else { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + checkStep) { [self] in wait(seconds - checkStep, while: isCurrent, for: check, done: done) }
    }

    private func retryAfterWake() {
        let left = wakeRetries
        afterWake()
        wakeRetries = left
    }

    private func cancelled(_ event: Cancelled) {
        guard !ending else { return }
        if event.heat { settings.lastSpeeds = allAutomatic }
        let cause = event.heat ? "Too hot (\(event.why))" : "Speed cancelled, \(event.why)"
        fallBack(cause + (event.confirmed ? ". The fans returned to Automatic" : ". Automatic is not confirmed, the helper tries again"))
        onChange()
    }

    /// The last speed stays saved for the next start. The app does not send it again by itself.
    private func lost() {
        guard !ending else { return }
        if poweringOff { speeds = allAutomatic; confirmed = speeds; return }
        fallBack(ClientError.lost.description)
        onChange()
    }

    private func fallBack(_ text: String) {
        generation += 1
        running = false; checkWakeLater = false
        speeds = allAutomatic; confirmed = speeds; next = nil
        notice = text
        client.close()
    }
}
