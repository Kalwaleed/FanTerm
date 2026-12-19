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

    public init(limit: Float = 105, quick: @escaping () -> Float?, hottestCore: @escaping () -> Float?, pressure: @escaping () -> ThermalPressure?) {
        self.limit = limit; self.quick = quick; self.hottestCore = hottestCore; self.pressure = pressure
    }

    /// False after the quick sensor read more than 10 C below the cores. Then the cores decide each time.
    private var quickIsTrusted = true

    /// Reads all cores and compares the quick sensor with them. Use it before each new speed.
    /// The sensors can be silent for a short time, for example after wake, so this tries three times.
    public func readAll() -> Reading {
        if let level = pressure(), level >= .moderate { return .tooHot("macOS heat warning") }
        for attempt in 0..<3 {
            if attempt > 0 { usleep(100_000) }
            guard let core = hottestCore() else { continue }
            if let quick = quick(), quick < core - 10 { quickIsTrusted = false }
            return judge(core)
        }
        return .unreadable
    }

    private func judge(_ core: Float) -> Reading { core >= limit ? .tooHot("\(Int(core)) C") : .safe }

    public enum Reading: Equatable { case safe, tooHot(String), unreadable }

    public func read() -> Reading {
        if let level = pressure(), level >= .moderate { return .tooHot("macOS heat warning") }
        if quickIsTrusted, let quick = quick(), quick < quickLimit { return .safe }
        // High, not readable or not trusted: the core sensors decide.
        return hottestCore().map(judge) ?? .unreadable
    }

    /// The sensors of this Mac.
    public static func hardware(_ smc: SMC, limit: Float) -> HeatSensor {
        func value(_ key: String) -> Float? {
            guard let v = (try? smc.read(key))?.float, v > 5, v < 150 else { return nil }
            return v
        }
        // The key list is long, so it is read one time, when it is first necessary.
        var cores: [String]?
        let monitor = ThermalMonitor()
        return HeatSensor(
            limit: limit,
            quick: { value("TVDM") },
            hottestCore: {
                if cores == nil {
                    // Keep every core key of the right type. A key that is silent now can give a value later.
                    cores = (try? smc.allKeys())?.filter {
                        ($0.hasPrefix("Tp") || $0.hasPrefix("Tg")) && (try? smc.read($0))?.float != nil
                    }
                }
                guard let keys = cores, !keys.isEmpty else { cores = nil; return nil }
                let values = keys.compactMap(value)
                return values.count * 2 >= keys.count ? values.max() : nil
            },
            pressure: { monitor?.level })
    }
}
