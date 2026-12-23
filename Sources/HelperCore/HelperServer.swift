import Darwin
import Dispatch
import FanCore
import Foundation

/// The rules of the root helper. One client and Automatic on every fault.
///
/// Lines to the client: `ready`, `busy`, `ok`, `error <text>` (`error sleeping`: try again after wake) and `cancelled <heat|fault> <yes|no> <text>`.
/// `cancelled` means that the helper ended the manual speed. `yes` means that the SMC confirmed Automatic.
/// It always comes before the `error` of the same command.
/// All work is on one queue. No write to a client can block it.
public final class HelperServer {
    public struct Timing {
        public var heatCheck: TimeInterval, exitDelay: TimeInterval, busyDelay: TimeInterval
        /// On an M4, the longest time that a fan can be without control. The app sends one command for each fan, so the state is
        /// normal for a moment. No command makes this time longer.
        public var noControlGrace: TimeInterval
        /// The time between two looks at the fans that this helper set. A look costs three reads for each fan, so it is not each heat check.
        public var speedCheck: TimeInterval
        /// The longest time that a fan can be wrong: not manual, another target, or much slower than its target.
        /// A fan needs some seconds to start, and the check of the app allows 30 s, so this allows more.
        public var speedGrace: TimeInterval
        public init(heatCheck: TimeInterval = 2, exitDelay: TimeInterval = 15, busyDelay: TimeInterval = 0.5, noControlGrace: TimeInterval = 10,
                    speedCheck: TimeInterval = 10, speedGrace: TimeInterval = 60) {
            self.heatCheck = heatCheck; self.exitDelay = exitDelay; self.busyDelay = busyDelay; self.noControlGrace = noControlGrace
            self.speedCheck = speedCheck; self.speedGrace = speedGrace
        }
    }

    private let listener: ClientListener
    private let fans: FanController
    private let heat: HeatSensor
    private let adaptiveCooling: Bool
    private var cooling = AdaptiveCooling()
    private let timing: Timing
    private let log: (String) -> Void
    private let exit: () -> Void
    private let queue = DispatchQueue(label: "local.fanterm.helper")

    private var client: ClientLink?
    /// Clients that arrived before the end of the old client was seen.
    private var waiting: [ClientLink] = []
    private var input: [UInt8] = []
    private var heatTimer: DispatchSourceTimer?
    private var exitTimer: DispatchWorkItem?
    private var lastAutomatic: DispatchTime?
    private var unreadable = 0
    /// True from the first write of a speed until Automatic is confirmed.
    private var manual = false
    /// True from the sleep notice until the wake. A speed then waits for the wake.
    private var sleeping = false

    public init(listener: ClientListener, fans: FanController, heat: HeatSensor, timing: Timing = Timing(),
                adaptiveCooling: Bool = false,
                log: @escaping (String) -> Void, exit: @escaping () -> Void) {
        self.listener = listener; self.fans = fans; self.heat = heat
        self.adaptiveCooling = adaptiveCooling && !fans.hasSwitch
        self.timing = timing; self.log = log; self.exit = exit
    }

    /// Writes Automatic, then accepts clients. Writing Automatic first repairs the state after a crash.
    public func start() {
        queue.sync {
            manual = true
            goAutomatic("start")
            listener.start(on: queue, events: ClientEvents(
                connected: { [unowned self] in connected($0) },
                received: { [unowned self] in receive($1, from: $0) },
                ended: { [unowned self] link in
                    waiting.removeAll { $0 === link }
                    if client === link { lostClient() } else { link.close() }
                }))
            exitSoon()
        }
    }

    /// Writes Automatic and stops. For SIGTERM. Returns false if Automatic is not confirmed in the time.
    @discardableResult
    public func stop(tryFor seconds: TimeInterval = 5) -> Bool {
        interrupt.set(true)
        return queue.sync {
            let end = DispatchTime.now() + seconds
            while !goAutomatic("stop"), DispatchTime.now() < end { usleep(100_000) }
            listener.stop()
            dropClient()
            exitTimer?.cancel(); heatTimer?.cancel(); heatTimer = nil
            return !manual
        }
    }

    /// The Mac goes to sleep: the fans go to Automatic, so that they can stop. macOS waits until this returns.
    /// The client gets no message, so the app keeps its speed and sends it again after wake.
    /// Returns false if Automatic is not confirmed in the time. The heat timer then keeps trying.
    @discardableResult
    public func willSleep(tryFor seconds: TimeInterval = 2) -> Bool {
        interrupt.set(true) // a command can wait for the fans of an M4, and the sleep must not wait for it
        return queue.sync {
            sleeping = true
            interrupt.set(false)
            let end = DispatchTime.now() + seconds
            while !goAutomatic("sleep"), DispatchTime.now() < end { usleep(100_000) }
            return !manual
        }
    }

    /// The Mac wakes, also for a short maintenance wake. The helper sets no speed by itself.
    public func didWake() { queue.async { self.sleeping = false } }

    /// Call this when macOS reports a new thermal pressure level.
    public func pressureChanged() { queue.async { if self.manual { self.checkHeat() } } }

    // MARK: Clients

    private func connected(_ link: ClientLink) {
        // The old client can be gone already, with its end not seen yet.
        if client?.isGone == true { lostClient() }
        guard client != nil else { return accept(link) }
        waiting.append(link)
        queue.asyncAfter(deadline: .now() + timing.busyDelay) { [weak self] in
            guard let self, waiting.contains(where: { $0 === link }) else { return }
            waiting.removeAll { $0 === link }
            if client == nil { accept(link) } else { _ = link.send("busy"); link.close() }
        }
    }

    private func accept(_ link: ClientLink) {
        exitTimer?.cancel(); exitTimer = nil
        input = []
        client = link
        log("client connected")
        reply("ready")
    }

    private func receive(_ bytes: [UInt8], from link: ClientLink) {
        guard client === link else { return }
        let more = input.contains(10)
        input += bytes
        guard input.count <= 512 else { log("refused too much input"); return lostClient() }
        if !more { performNextLine(link) }
    }

    /// One line for each turn of the queue, so that a stop or a heat check never waits for more than one command.
    private func performNextLine(_ link: ClientLink) {
        guard client === link else { return }
        guard let end = input.firstIndex(of: 10) else {
            if input.count > 32 { log("refused a long line"); lostClient() }
            return
        }
        let line = input[..<end]
        input.removeSubrange(...end)
        let more = input.contains(10)
        perform(String(bytes: line, encoding: .utf8).flatMap(FanCommand.init(line:)))
        if more { queue.async { [weak self] in self?.performNextLine(link) } }
        else if client === link, input.count > 32 { log("refused a long line"); lostClient() }
    }

    /// Exact CPU time of this process. One line each 5 minutes while a speed is held, so it costs nothing.
    private func reportCPU() {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        if let last = lastReport {
            guard now - last.time >= 300_000_000_000 else { return }
            let part = Double(cpu - last.cpu) / Double(now - last.time) * 100
            log(String(format: "helper CPU %.4f%% of one core in %.0f s", part, Double(now - last.time) / 1e9))
        }
        lastReport = (now, cpu)
    }
    private var lastReport: (time: UInt64, cpu: UInt64)?

    private func lostClient() {
        goAutomatic("client gone")
        dropClient()
        exitSoon()
    }

    private func dropClient() {
        client?.close()
        client = nil
        input = []
    }

    private func reply(_ line: String) {
        if let client, !client.send(line) { lostClient() }
    }

    private func exitSoon() {
        exitTimer?.cancel()
        let work = DispatchWorkItem { [unowned self] in
            guard client == nil, waiting.isEmpty else { return }
            // Never exit while a fan can still be manual.
            if manual { goAutomatic("retry"); exitSoon() } else { log("exit, no client"); exit() }
        }
        exitTimer = work
        queue.asyncAfter(deadline: .now() + timing.exitDelay, execute: work)
    }

    // MARK: Commands

    private func perform(_ command: FanCommand?) {
        switch command {
        case nil:
            log("refused a bad command")
            reply("error bad command")
        case .auto:
            // Always write: another program can hold a speed that this helper did not set.
            manual = true
            reply(goAutomatic("command") ? "ok" : "error \(Self.notAutomatic)")
        case .fullBlast:
            guard adaptiveCooling else { return reply("error full blast unavailable") }
            guard !sleeping else { return reply("error sleeping") }
            if automaticFailed, !goAutomatic("before full blast") { return reply("error \(Self.notAutomatic)") }
            updateCooling(Dictionary(uniqueKeysWithValues: fans.limits.indices.map { ($0, fans.limits[$0].max) }))
        case .set(let fan, let rpm):
            guard fans.limits.indices.contains(fan), fans.limits[fan].contains(rpm) else {
                return reply("error \(FanError.outOfRange)")
            }
            guard !sleeping else { return reply("error sleeping") }
            // An Automatic that failed is still open, and the heat timer would end this speed with no message.
            // So confirm Automatic first, or set nothing.
            if automaticFailed, !goAutomatic("before a new speed") { return reply("error \(Self.notAutomatic)") }
            if adaptiveCooling { return updateCooling([fan: rpm]) }
            guard canSetSpeed() else { return }
            manual = true
            startHeatTimer()
            let start = DispatchTime.now()
            func seconds(since time: DispatchTime? = nil) -> String {
                String(format: "%.1f s", Double(DispatchTime.now().uptimeNanoseconds - (time ?? start).uptimeNanoseconds) / 1e9)
            }
            // On an M4, the time that macOS needs to release the fans can depend on both values.
            if fans.hasSwitch { log("fan \(fan) to \(rpm): \(fans.raw)" + (lastAutomatic.map { ", \(seconds(since: $0)) after Automatic" } ?? "")) }
            var hot: String?, faults = 0
            do {
                // On an M4 this can take 40 s, and nobody controls the fans for a part of it. So look at the same faults as the timer.
                var nextCheck = start + timing.heatCheck
                try fans.set(fan: fan, rpm: rpm) { [self] in
                    guard !interrupt.isSet, client?.isGone != true else { return false }
                    guard DispatchTime.now() >= nextCheck else { return true }
                    nextCheck = DispatchTime.now() + timing.heatCheck
                    switch heat.read() {
                    case .safe: faults = 0
                    case .tooHot(let why): hot = why
                    case .unreadable: faults += 1
                    }
                    return hot == nil && faults < 3
                }
                log("fan \(fan) set to \(rpm) in \(seconds())")
                // A new target gets the full time again. The same target does not, so no command can keep a wrong fan.
                if held[fan]?.rpm != rpm { held[fan] = (rpm, nil) }
                reply("ok")
            } catch FanError.interrupted {
                log("fan \(fan) not set, stopped after \(seconds())")
                if interrupt.isSet { goAutomatic("interrupted"); return reply("error sleeping") }
                if let hot { cancel("heat", hot); return reply("error too hot: \(hot)") }
                if faults >= 3 { cancel("fault", Self.notReadable); return reply("error \(Self.notReadable)") }
                lostClient()
            } catch {
                log("fan \(fan) not set after \(seconds()): \(error) (\(fans.raw))")
                goAutomatic("write failed")
                reply("error \(error)")
            }
        }
    }

    private func canSetSpeed() -> Bool {
        switch heat.readAll() {
        case .safe: return true
        case .tooHot(let why):
            cancel("heat", why)
            reply("error too hot: \(why)")
        case .unreadable:
            cancel("fault", Self.notReadable)
            reply("error \(Self.notReadable)")
        }
        return false
    }

    /// An empty request comes from the safety timer. Only commands receive a reply.
    private func updateCooling(_ requests: [Int: Int] = [:]) {
        manual = true
        startHeatTimer()
        do {
            try cooling.update(requests, fans: fans, heat: heat, grace: min(10, timing.speedGrace),
                               interrupted: { self.interrupt.isSet || self.client?.isGone != false }, log: log)
            if !requests.isEmpty { reply("ok") }
        } catch FanError.interrupted {
            if !interrupt.isSet { return lostClient() }
            goAutomatic("interrupted")
            if !requests.isEmpty { reply("error sleeping") }
        } catch {
            let fault = error as? CoolingFault ?? CoolingFault("fan control failed: \(error)")
            cancel(fault.heat ? "heat" : "fault", fault.reason)
            if !requests.isEmpty { reply("error \(fault.reason)") }
        }
    }

    @discardableResult
    private func goAutomatic(_ why: String) -> Bool {
        guard manual else { return true }
        do {
            // A redundant mode write can erase the Automatic target before the first request.
            if !adaptiveCooling || !fans.isAutomatic { try fans.automatic() }
            manual = false
            cooling = AdaptiveCooling()
            automaticFailed = false
            held = [:]
            heatTimer?.cancel(); heatTimer = nil
            lastAutomatic = DispatchTime.now()
            log("Automatic: \(why) (\(fans.raw))")
            return true
        } catch {
            // The heat timer keeps trying.
            log("AUTOMATIC FAILED (\(why)): \(error) (\(fans.raw))")
            automaticFailed = true
            startHeatTimer()
            return false
        }
    }
    private var automaticFailed = false
    /// Set from another thread. It ends a command that waits for the fans.
    private let interrupt = Flag()
    private static let notReadable = "temperature not readable"
    private static let notAutomatic = "the SMC did not confirm Automatic"

    // MARK: Heat

    private func startHeatTimer() {
        guard heatTimer == nil else { return }
        unreadable = 0
        noControlSince = nil
        held = [:]; lastSpeedCheck = nil
        lastReport = nil
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + timing.heatCheck, repeating: timing.heatCheck,
                       leeway: .milliseconds(Int(timing.heatCheck * 100)))
        timer.setEventHandler { [unowned self] in checkHeat() }
        timer.resume()
        heatTimer = timer
    }

    private func checkHeat() {
        reportCPU()
        if automaticFailed { goAutomatic("retry"); return }
        if adaptiveCooling { return updateCooling() }
        switch heat.read() {
        case .safe: unreadable = 0
        case .tooHot(let why): cancel("heat", why)
        case .unreadable:
            // Sensors can be silent for a short time after wake.
            unreadable += 1
            if unreadable >= 3 { cancel("fault", Self.notReadable) }
        }
        checkControl()
        checkSpeeds()
    }

    /// A speed that the SMC confirmed can still be lost: another program changes the fan, or the fan does not turn.
    /// The heat limit also covers this, but only when the Mac is hot already.
    private func checkSpeeds() {
        guard manual, !automaticFailed, !held.isEmpty else { return }
        let now = DispatchTime.now()
        if let last = lastSpeedCheck, now < last + timing.speedCheck { return }
        lastSpeedCheck = now
        for fan in held.keys.sorted() {
            guard let want = held[fan] else { continue }
            if isHeld(fan, want.rpm) { held[fan]?.wrongSince = nil; continue }
            guard let since = want.wrongSince else { held[fan]?.wrongSince = now; continue }
            if now >= since + timing.speedGrace { return cancel("fault", "fan \(fan) did not hold its speed") }
        }
    }
    /// Manual, the target that this helper wrote, and at least 70% of it. A fan that is not readable is not held.
    private func isHeld(_ fan: Int, _ rpm: Int) -> Bool {
        guard let state = try? fans.state(fan) else { return false }
        return state.mode == .manual && abs(state.target - rpm) <= 1 && state.rpm * 10 >= rpm * 7
    }
    /// The fans that this helper set, with the target, and the time since a look first saw the fan wrong.
    /// Automatic and each start of the heat timer clear it, so a fault of an old speed does not end a new one.
    private var held: [Int: (rpm: Int, wrongSince: DispatchTime?)] = [:]
    private var lastSpeedCheck: DispatchTime?

    /// On an M4, macOS controls no fan while the switch is on. A fan that is not manual then has no control at all,
    /// for example when a client sets only one fan. That must not last.
    private func checkControl() {
        guard manual, !automaticFailed, fans.hasFanWithNoControl else { noControlSince = nil; return }
        let now = DispatchTime.now()
        guard let since = noControlSince else { noControlSince = now; return }
        if now >= since + timing.noControlGrace { cancel("fault", "a fan had no control") }
    }
    /// When a heat check first saw a fan without control. A check never runs during a command.
    /// Each start of the heat timer clears it, so a fault of an old speed does not end a new one.
    private var noControlSince: DispatchTime?

    /// Fans first, then the message. A client that does not answer thus cannot delay the fans.
    private func cancel(_ kind: String, _ why: String) {
        if !manual { log("Refused: \(kind), \(why)") }
        let confirmed = goAutomatic("\(kind), \(why)")
        reply("cancelled \(kind) \(confirmed ? "yes" : "no") \(why)")
    }
}

/// A value that two threads can use.
final class Flag {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ new: Bool) { lock.lock(); value = new; lock.unlock() }
}
