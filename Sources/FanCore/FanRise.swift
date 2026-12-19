/// Decides from measurements if macOS makes the fans faster when the Mac gets hot. For `fanterm-probe load-test`.
public struct FanRise {
    public enum Verdict: Equatable {
        /// Every fan turned clearly faster than its minimum for 10 s without a break, while macOS controlled it.
        case rises
        /// The Mac was hot for a minute, and a fan stayed at its minimum.
        case stays
        /// The Mac was not hot for long enough, so this says nothing.
        case unknown
    }
    /// macOS made the fans of a tested Mac faster only at about 95 C, so a short time at 90 C proves nothing.
    public static let hot: Float = 90, hotSeconds = 60.0, rise = 300
    /// A fan that starts can turn at 4000 RPM for a moment, and then go to its minimum. Seen on a Mac16,5.
    public static let riseSeconds = 10.0

    private let limits: [FanLimits]
    public private(set) var highest: [Int]
    public private(set) var timeHot = 0.0
    private var fast = 0.0, longestFast = 0.0
    public init(limits: [FanLimits]) { self.limits = limits; highest = limits.map { _ in 0 } }

    /// One measurement, `seconds` after the one before it.
    public mutating func add(speeds: [Int], hottest: Float, seconds: Double) {
        for (fan, rpm) in speeds.enumerated() where fan < highest.count { highest[fan] = max(highest[fan], rpm) }
        if hottest >= Self.hot { timeHot += seconds }
        fast = zip(limits, speeds).allSatisfy({ $1 >= $0.min + Self.rise }) ? fast + seconds : 0
        longestFast = max(longestFast, fast)
    }
    public var verdict: Verdict {
        if longestFast >= Self.riseSeconds { return .rises }
        return timeHot >= Self.hotSeconds ? .stays : .unknown
    }
}
