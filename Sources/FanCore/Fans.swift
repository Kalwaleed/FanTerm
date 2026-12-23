import Foundation

public enum FanMode: UInt8 { case automatic = 0, manual = 1 }

extension SMCValue {
    public static func rpm(_ rpm: Float) -> SMCValue {
        SMCValue(type: "flt ", bytes: withUnsafeBytes(of: rpm.bitPattern.littleEndian) { Array($0) })
    }
    public static func mode(_ mode: FanMode) -> SMCValue { SMCValue(type: "ui8 ", bytes: [mode.rawValue]) }

    /// The finite float in this value, or nil for another type.
    public var float: Float? {
        guard type == "flt ", bytes.count == 4 else { return nil }
        let bits = bytes.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let value = Float(bitPattern: bits)
        return value.isFinite ? value : nil
    }
    /// A possible fan speed, or nil.
    var speed: Int? { float.flatMap { (0...20_000).contains($0) ? Int($0.rounded()) : nil } }
    public var byte: UInt8? { type == "ui8 " && bytes.count == 1 ? bytes[0] : nil }
}

public struct FanLimits: Equatable {
    public let min: Int, max: Int
    public init(min: Int, max: Int) { self.min = min; self.max = max }
    public func clamp(_ rpm: Int) -> Int { Swift.min(Swift.max(rpm, min), max) }
    public func contains(_ rpm: Int) -> Bool { (min...max).contains(rpm) }
}

public struct FanState: Equatable {
    public let mode: FanMode, target: Int, rpm: Int
    public init(mode: FanMode, target: Int, rpm: Int) { self.mode = mode; self.target = target; self.rpm = rpm }
}

public enum FanError: Error, Equatable, CustomStringConvertible {
    case notSupported(String)
    case outOfRange
    case notConfirmed(String)
    /// The SMC refused a read or a write. The text of the SMC error.
    case smc(String)
    /// macOS kept the fans of an M4.
    case notReleased
    /// The caller ended the wait for the fans.
    case interrupted

    public var description: String {
        switch self {
        case .notSupported(let why): return "fan control not available: \(why)"
        case .outOfRange: return "fan or speed out of range"
        case .notConfirmed(let key): return "the SMC did not confirm \(key)"
        case .smc(let text): return text
        case .notReleased: return "macOS did not release the fans. Try again in a minute"
        case .interrupted: return "interrupted"
        }
    }
}

/// One line of text per command. Full blast takes no client-supplied speeds.
public enum FanCommand: Equatable {
    case auto
    case fullBlast
    case set(fan: Int, rpm: Int)

    public init?(line: String) {
        if line == "auto" { self = .auto; return }
        if line == "full" { self = .fullBlast; return }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "set",
              let fan = Self.digits(parts[1], max: 1), let rpm = Self.digits(parts[2], max: 5) else { return nil }
        self = .set(fan: fan, rpm: rpm)
    }

    private static func digits(_ s: Substring, max: Int) -> Int? {
        guard (1...max).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(s)
    }

    public var line: String {
        switch self {
        case .auto: return "auto"
        case .fullBlast: return "full"
        case .set(let fan, let rpm): return "set \(fan) \(rpm)"
        }
    }
}

/// Reads and commands the fans. Each write is read back. A failed `set` returns all fans to Automatic.
public final class FanController {
    public let limits: [FanLimits]
    /// On an M4, macOS controls the fans in mode 3 (they stand still) and in mode 0 (they turn). It refuses manual mode
    /// until the test switch `Ftst` is on.
    /// While it is on, macOS does not control any fan. So all fans are manual, or the switch is off.
    /// An M5 has no switch. Source: github.com/agoodkind/macos-smc-fan (MIT), docs/research.md.
    public let hasSwitch: Bool
    private static let switchKey = "Ftst"
    /// `F0md` on an M5, `F0Md` on an M4.
    private let modeSuffix: String
    private let port: SMCPort
    private let settle: TimeInterval, unlockTime: TimeInterval, returnTime: TimeInterval
    /// When this gave the fans back to macOS.
    private var switchedOff: DispatchTime?

    /// - Parameter settle: the longest time to wait for a write to show in a read.
    /// - Parameter unlockTime: the longest time to wait until macOS releases the fans. 9 to 13 s on Mac16,5.
    /// - Parameter returnTime: the time that macOS keeps the fans before this takes them one more time. On Mac16,5 a new speed less than
    ///   2 s after Automatic was not possible in 12 s. The cause is not known, and in this time macOS controls the fans.
    public init(port: SMCPort, settle: TimeInterval = 1, unlockTime: TimeInterval = 30, returnTime: TimeInterval = 10) throws {
        self.port = port
        self.settle = settle; self.unlockTime = unlockTime; self.returnTime = returnTime
        let found: SMCValue?
        do { found = try port.read(Self.switchKey) }
        catch SMCError.refused(_, 0x84) { found = nil } // no such key
        // Another fault must not hide the switch, because then nobody would turn it off.
        catch { throw FanError.notSupported("switch not readable") }
        // A switch of another type is not the switch that this knows. It is not the same as no switch.
        if let found, found.byte == nil { throw FanError.notSupported("switch has type \(found.type), size \(found.bytes.count)") }
        hasSwitch = found != nil
        guard let count = try port.read("FNum").byte, (1...8).contains(count) else {
            throw FanError.notSupported("no fans")
        }
        limits = try (0..<Int(count)).map { fan in
            guard let low = try port.read("F\(fan)Mn").float, let high = try port.read("F\(fan)Mx").float,
                  low > 0, high > low, high < 20_000 else { throw FanError.notSupported("limits of fan \(fan)") }
            // The whole numbers inside the limits. Limits less than 1 RPM apart can have none, and `min...max` then stops the program.
            let whole = (min: Int(low.rounded(.up)), max: Int(high.rounded(.down)))
            guard whole.min < whole.max else { throw FanError.notSupported("limits of fan \(fan)") }
            return FanLimits(min: whole.min, max: whole.max)
        }
        let indices = limits.indices
        // Check the key, not its value: an unknown mode must not stop the write of Automatic.
        guard let suffix = ["md", "Md"].first(where: { suffix in
            indices.allSatisfy { (try? port.read("F\($0)\(suffix)"))?.byte != nil }
        }) else { throw FanError.notSupported("no mode key") }
        modeSuffix = suffix
    }

    public func modeKey(_ fan: Int) -> String { "F\(fan)\(modeSuffix)" }

    public func state(_ fan: Int) throws -> FanState {
        let raw = try port.read(modeKey(fan))
        guard let mode = raw.byte == Self.system ? .automatic : raw.byte.flatMap(FanMode.init) else {
            throw FanError.notSupported("mode of fan \(fan) is \(raw.bytes)")
        }
        guard let target = try port.read("F\(fan)Tg").speed, let rpm = try port.read("F\(fan)Ac").speed else {
            throw FanError.notSupported("speed of fan \(fan)")
        }
        return FanState(mode: mode, target: target, rpm: rpm)
    }

    private static let system: UInt8 = 3
    /// True when the switch is on, or when that is not known. macOS then does not control the fans.
    public var isSwitchOn: Bool { hasSwitch && (try? port.read(Self.switchKey))?.byte != 0 }
    /// macOS controls every fan: none is manual, and the switch is off.
    public var isAutomatic: Bool { !isSwitchOn && noneIsManual }
    /// No fan is manual, but the switch is on, so nobody controls the fans. Only on an M4.
    public var isReturning: Bool { isSwitchOn && noneIsManual }
    /// The switch is on and a fan is not manual, so nobody controls that fan. Only on an M4, and it costs nothing on other Macs.
    /// A mode that is not readable counts as not manual.
    public var hasFanWithNoControl: Bool {
        hasSwitch && isSwitchOn && limits.indices.contains { rawMode($0) != FanMode.manual.rawValue }
    }
    private var noneIsManual: Bool { limits.indices.allSatisfy { (try? state($0))?.mode == .automatic } }
    private func rawMode(_ fan: Int) -> UInt8? { (try? port.read(modeKey(fan)))?.byte }
    /// The values in the SMC, for a log. For example `modes 3 3, switch 0`.
    public var raw: String {
        func text(_ byte: UInt8?) -> String { byte.map { "\($0)" } ?? "?" }
        return "modes " + limits.indices.map { text(rawMode($0)) }.joined(separator: " ")
            + (hasSwitch ? ", switch " + text((try? port.read(Self.switchKey))?.byte) : "")
    }

    /// Only the current speed. One read, for frequent use.
    public func rpm(_ fan: Int) -> Int? { (try? port.read("F\(fan)Ac"))?.speed }

    /// - Parameter goOn: asked while this waits for macOS to release the fans. false ends the wait.
    public func set(fan: Int, rpm: Int, goOn: () -> Bool = { true }) throws {
        guard limits.indices.contains(fan), limits[fan].contains(rpm) else { throw FanError.outOfRange }
        let target = SMCValue.rpm(Float(rpm)), key = "F\(fan)Tg"
        do {
            // Target first, so that manual mode starts with the new target and not with an old one.
            // In Automatic the SMC stores the target but reads 0, so confirm it only after the mode changes.
            if hasSwitch {
                try? port.write(key, target) // macOS can refuse this while it holds the fans
                try takeFromMacOS(fan, goOn)
                // An M4 can report a fault (0x87) and still use the value, so only the read below decides.
                try? port.write(key, target)
            } else {
                try port.write(key, target)
                try confirmedWrite(modeKey(fan), .mode(.manual))
            }
            try confirm(key, target)
        } catch {
            try? automatic()
            throw error as? FanError ?? .smc("\(error)")
        }
    }

    private func takeFromMacOS(_ fan: Int, _ goOn: () -> Bool) throws {
        func take() -> Bool { (try? port.write(modeKey(fan), .mode(.manual))) != nil && (try? confirm(modeKey(fan), .mode(.manual))) != nil }
        if isSwitchOn, take() { return }
        while let switchedOff, DispatchTime.now() < switchedOff + returnTime {
            guard goOn() else { throw FanError.interrupted }
            usleep(100_000)
        }
        try confirmedWrite(Self.switchKey, SMCValue(type: "ui8 ", bytes: [1]))
        let end = DispatchTime.now() + unlockTime
        while !take() {
            guard goOn() else { throw FanError.interrupted }
            guard DispatchTime.now() < end else { throw FanError.notReleased }
            usleep(100_000)
        }
    }

    /// Returns every fan to Automatic. One failure does not stop the others.
    public func automatic() throws {
        var failure: FanError?
        func attempt(_ body: () throws -> Void) {
            do { try body() } catch { failure = error as? FanError ?? .smc("\(error)") }
        }
        for fan in limits.indices {
            attempt {
                let key = modeKey(fan)
                // This fan is not manual, and then the SMC of an M4 refuses a write.
                let mode = try port.read(key).byte
                if mode == Self.system || (hasSwitch && mode == FanMode.automatic.rawValue) { return }
                try port.write(key, .mode(.automatic))
                if hasSwitch { try? port.write("F\(fan)Tg", .rpm(0)) }
                try confirm(key) { $0.byte == FanMode.automatic.rawValue || $0.byte == Self.system }
            }
        }
        // Last, because macOS takes the fans again when the switch is off.
        if hasSwitch {
            attempt {
                guard try port.read(Self.switchKey).byte != 0 else { return }
                try confirmedWrite(Self.switchKey, SMCValue(type: "ui8 ", bytes: [0]))
                switchedOff = DispatchTime.now()
            }
        }
        if let failure { throw failure }
    }

    private func confirmedWrite(_ key: String, _ value: SMCValue) throws {
        try port.write(key, value)
        try confirm(key, value)
    }

    private func confirm(_ key: String, _ value: SMCValue) throws { try confirm(key) { $0 == value } }
    private func confirm(_ key: String, _ isRight: (SMCValue) -> Bool) throws {
        let end = DispatchTime.now() + settle  // not the wall clock, which can move back
        while try !isRight(port.read(key)) {
            guard DispatchTime.now() < end else { throw FanError.notConfirmed(key) }
            usleep(5_000)
        }
    }
}
