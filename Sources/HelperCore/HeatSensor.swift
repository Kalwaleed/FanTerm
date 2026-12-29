import Darwin
import FanCore

/// Decides if the Mac is too hot for a manual speed.
public final class HeatSensor {
    /// See MacSupport.heatLimit.
    let limit: Float
    /// From this value of the quick sensor, all cores are read. Under GPU load the quick sensor was up to
    /// 4.5 C below the hottest core, so it has a margin of 15 C.
    var quickLimit: Float { limit - 15 }

    /// One sensor, near the hottest core. It is cheap, but it decides nothing near the limit.
    public var quick: () -> Float?
    /// The hottest core, from all core sensors. Slower.
    public var hottestCore: () -> Float?
    /// The macOS thermal pressure level. nil when it is not known.
    public var pressure: () -> ThermalPressure?

    /// - Parameter fullScanEvery: each Nth `read` reads all cores, whatever the quick sensor says. 15 is each 30 s with a check each 2 s.
    public init(limit: Float = 105, fullScanEvery: Int = 15, quick: @escaping () -> Float?, hottestCore: @escaping () -> Float?,
                pressure: @escaping () -> ThermalPressure?) {
        self.limit = limit; self.fullScanEvery = max(fullScanEvery, 1)
        self.quick = quick; self.hottestCore = hottestCore; self.pressure = pressure
    }

    /// The quick sensor can be wrong for a long time, for example when it stops at one value. So it never decides alone for long.
    private let fullScanEvery: Int
    /// Calls of `read` since the cores were last read.
    private var sinceScan = 0

    /// False after the quick sensor read more than 10 C below the cores. Then the cores decide each time.
    private var quickIsTrusted = true

    /// Reads all cores and compares the quick sensor with them. Use it before each new speed.
    /// The sensors can be silent for a short time, for example after wake, so this tries three times.
    public func readAll() -> Reading {
        if let level = pressure(), level >= .moderate { return .tooHot("macOS heat warning") }
        return readCore().map(judge) ?? .unreadable
    }

    /// A boost needs actual core readings even when pressure is nominal.
    /// - Parameter fullBlast: every fan is requested at its maximum. Automatic can then only make the fans slower, so Heavy
    ///   pressure does not end it. The core limit and each higher pressure still do.
    func coolingSample(fullBlast: Bool) throws -> (core: Float, pressure: ThermalPressure) {
        guard let level = pressure() else { throw CoolingFault("macOS pressure unavailable") }
        guard level < .heavy || (fullBlast && level == .heavy) else { throw CoolingFault("macOS heat warning", heat: true) }
        guard let core = readCore(), core > 5, core < 150 else { throw CoolingFault("temperature not readable") }
        guard core < limit else { throw CoolingFault("\(Int(core)) C", heat: true) }
        return (core, level)
    }

    private func readCore() -> Float? {
        for attempt in 0..<3 {
            if attempt > 0 { usleep(100_000) }
            if let core = hottestCore() { return core }
        }
        return nil
    }

    /// Call it after each read of the cores. It also compares the quick sensor with them. The trust never returns.
    private func judge(_ core: Float) -> Reading {
        sinceScan = 0
        if quickIsTrusted, let quick = quick(), quick < core - 10 { quickIsTrusted = false }
        return core >= limit ? .tooHot("\(Int(core)) C") : .safe
    }

    public enum Reading: Equatable { case safe, tooHot(String), unreadable }

    public func read() -> Reading {
        if let level = pressure(), level >= .moderate { return .tooHot("macOS heat warning") }
        sinceScan += 1
        if sinceScan < fullScanEvery, quickIsTrusted, let quick = quick(), quick < quickLimit { return .safe }
        // High, not readable, not trusted, or time for a full scan: the core sensors decide.
        // A scan that fails stays due, so silent cores are a fault and the quick sensor cannot hide them.
        return hottestCore().map(judge) ?? .unreadable
    }

    /// The core sensors in a list of key names: `Tp` and `Tg` keys that hold a float.
    /// The type decides, not a read: a key that is silent now can give a value later.
    /// A key with no known type is not in the result. Call this again to try it again.
    static func coreKeys(_ names: [String], type: (String) -> (type: String, size: Int)?) -> [String] {
        names.filter { ($0.hasPrefix("Tp") || $0.hasPrefix("Tg")) && type($0).map { $0.type == "flt " && $0.size == 4 } == true }
    }

    /// Decides if one scan of the core sensors has enough values to trust its hottest value.
    struct CoreScan {
        /// Keys that gave a value at least one time. A Mac can have keys of the right type that never give one,
        /// and they must not count as silent sensors.
        private var seen: Set<String> = []

        /// The hottest value, or nil when less than half of the sensors that ever gave a value give one now.
        /// It also needs 4 values (or all keys, if there are fewer), so that a few early sensors do not decide alone.
        mutating func hottest(_ keys: [String], value: (String) -> Float?) -> Float? {
            let values = keys.compactMap { key in value(key).map { (key: key, value: $0) } }
            seen.formUnion(values.map(\.key))
            guard values.count >= min(4, keys.count), values.count * 2 >= seen.count else { return nil }
            return values.map(\.value).max()
        }
    }

    /// The sensors of this Mac.
    public static func hardware(_ smc: SMC, limit: Float) -> HeatSensor {
        func value(_ key: String) -> Float? {
            guard let v = (try? smc.read(key))?.float, v > 5, v < 150 else { return nil }
            return v
        }
        // The key list is long, so it is read one time, when it is first necessary.
        var names: [String]?
        var scan = CoreScan()
        let monitor = ThermalMonitor()
        return HeatSensor(
            limit: limit,
            quick: { value("TVDM") },
            hottestCore: {
                if names == nil { names = (try? smc.allKeys())?.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Tg") } }
                // The SMC object keeps each type that it read, so this costs a call only for a key that failed before.
                let keys = coreKeys(names ?? []) { try? smc.type(of: $0) }
                guard !keys.isEmpty else { names = nil; return nil }
                return scan.hottest(keys, value: value)
            },
            pressure: { monitor?.level })
    }
}
