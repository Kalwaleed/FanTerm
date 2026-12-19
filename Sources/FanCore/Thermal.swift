import CFanSys

/// The macOS thermal pressure levels (OSThermalNotification.h, macOS branch).
public enum ThermalPressure: UInt64, Comparable {
    case nominal = 0, moderate, heavy, trapping, sleeping
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Reads the thermal pressure level that macOS publishes.
public final class ThermalMonitor {
    private var token: Int32 = NOTIFY_TOKEN_INVALID

    public init?() {
        guard notify_register_check(kOSThermalNotificationPressureLevelName, &token) == NOTIFY_STATUS_OK else { return nil }
    }
    deinit { notify_cancel(token) }

    /// nil when the level cannot be read or is not a known level.
    public var level: ThermalPressure? {
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return nil }
        return ThermalPressure(rawValue: state)
    }
}
