import FanCore
import Foundation

/// A fan SMC that exists only in memory. It copies the behavior seen on Mac17,10 on 2026-12-17:
/// in Automatic, a target write is stored but the target reads 0. The stored target shows when the mode becomes manual.
public final class SimulatedSMC: SMCPort {
    public var keys: [String: SMCValue] = [:]
    private var _writes: [String] = [], _stuck: Set<String> = [], _failing: Set<String> = []
    private let lock = NSRecursiveLock()
    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    public var writes: [String] { locked { _writes } }
    /// Keys that accept a write and do not change.
    public var stuck: Set<String> { get { locked { _stuck } } set { locked { _stuck = newValue } } }
    /// Keys that refuse a write.
    public var failing: Set<String> { get { locked { _failing } } set { locked { _failing = newValue } } }
    /// The fans do not turn, whatever the target is.
    public var frozenSpeed = false
    /// Reads of keys that are not simulated go here.
    public var base: SMCPort?
    /// After the change to manual, the target reads 0 for this time. 135 ms on the real Mac.
    public var showDelay: TimeInterval = 0
    private var showAt: [Character: Date] = [:]
    private var stored: [Character: SMCValue] = [:]
    private let modeSuffix: String
    /// An M4: macOS holds the fans until `Ftst` is 1 for this time. From public research and the log of a Mac16,5 (2026-12-19).
    private let releaseDelay: TimeInterval?
    /// After `Ftst` is 0, macOS lets the fans turn at their minimum in mode 0. After this time it stops them: mode 3.
    /// It took 82 s and more than 146 s on that Mac.
    private let stopDelay: TimeInterval
    private var released: Date?, stops: Date?

    public static func m4(releaseDelay: TimeInterval = 0.2, stopDelay: TimeInterval = 0.1) -> SimulatedSMC {
        SimulatedSMC(modeSuffix: "Md", releaseDelay: releaseDelay, stopDelay: stopDelay)
    }

    public init(fans: Int = 2, modeSuffix: String = "md", releaseDelay: TimeInterval? = nil, stopDelay: TimeInterval = 0, base: SMCPort? = nil) {
        self.modeSuffix = modeSuffix; self.releaseDelay = releaseDelay; self.stopDelay = stopDelay
        self.base = base
        keys["FNum"] = SMCValue(type: "ui8 ", bytes: [UInt8(fans)])
        for f in 0..<fans {
            keys["F\(f)Mn"] = .rpm(1350)
            keys["F\(f)Mx"] = .rpm(f == 0 ? 6250 : 6750)
            keys["F\(f)Tg"] = .rpm(0)
            keys["F\(f)Ac"] = .rpm(0)
            keys["F\(f)\(modeSuffix)"] = releaseDelay == nil ? .mode(.automatic) : Self.system
        }
        if releaseDelay != nil { keys["Ftst"] = SMCValue(type: "ui8 ", bytes: [0]) }
    }

    private static let system = SMCValue(type: "ui8 ", bytes: [3])
    private var modeKeys: [String] { keys.keys.filter { $0.hasSuffix(modeSuffix) } }
    private func release() {
        if let at = stops, Date() >= at {
            stops = nil
            for key in modeKeys { let fan = key.dropFirst().first!; keys[key] = Self.system; keys["F\(fan)Tg"] = .rpm(0); keys["F\(fan)Ac"] = .rpm(0) }
        }
        guard let at = released, Date() >= at else { return }
        for key in modeKeys where keys[key] == Self.system { keys[key] = .mode(.automatic) }
    }

    public func read(_ key: String) throws -> SMCValue {
        locked { release() }
        if let value = locked({ () -> SMCValue? in
            if key.hasSuffix("Tg"), let fan = key.dropFirst().first, let at = showAt[fan], Date() < at { return .rpm(0) }
            return keys[key]
        }) { return value }
        if let base, !key.hasPrefix("F") { return try base.read(key) }
        throw SMCError.refused(key: key, result: 0x84)
    }

    public func write(_ key: String, _ value: SMCValue) throws {
        lock.lock(); defer { lock.unlock() }
        _writes.append(key)
        if failing.contains(key) { throw SMCError.refused(key: key, result: 1) }
        if stuck.contains(key) { return }
        if key == "Ftst", let releaseDelay {
            release()
            if keys[key] != value {
                if value.bytes == [1] { released = Date().addingTimeInterval(releaseDelay); stops = nil }
                else { released = nil; if modeKeys.contains(where: { keys[$0] != Self.system }) { turnAtMinimum() } }
            }
            keys[key] = value
            return
        }
        release()
        if releaseDelay != nil, key.hasSuffix(modeSuffix), released.map({ Date() < $0 }) ?? true { throw SMCError.refused(key: key, result: 0x82) }
        let fan = key.dropFirst().first!
        if key.hasSuffix("Tg") {
            stored[fan] = value
            if keys["F\(fan)\(modeSuffix)"] == .mode(.manual) { show(fan) }
        } else {
            let old = keys[key]
            keys[key] = value
            if value == .mode(.manual) { if old != value { showAt[fan] = Date().addingTimeInterval(showDelay) }; show(fan) } else { keys["F\(fan)Tg"] = .rpm(0); keys["F\(fan)Ac"] = .rpm(0) }
        }
    }

    /// macOS controls the fans of an M4 and lets them turn. Fan 1 gets 8% more, as on the Mac16,5.
    public func turnAtMinimum() {
        locked {
            stops = Date().addingTimeInterval(stopDelay)
            for key in modeKeys {
                let fan = key.dropFirst().first!, speed = SMCValue.rpm(fan == "0" ? 1350 : 1458)
                keys[key] = .mode(.automatic); keys["F\(fan)Tg"] = speed; keys["F\(fan)Ac"] = speed
            }
        }
    }

    private func show(_ fan: Character) {
        keys["F\(fan)Tg"] = stored[fan] ?? .rpm(0)
        if !frozenSpeed { keys["F\(fan)Ac"] = stored[fan] ?? .rpm(0) }
    }
}
