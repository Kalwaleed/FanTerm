import Darwin
import Foundation
import IOKit

/// The names that the app and the helper share.
public enum FanTermID {
    public static let app = "io.github.kalwaleed.fanterm"
    public static let helper = "io.github.kalwaleed.fanterm.helper"
}

/// Which Macs FanTerm can control. A Mac is `tested` only after the hardware test (scripts/step1.sh) passed on that model.
public enum MacSupport: Equatable {
    /// `beta`: the chip is known, but this model is not tested. The app asks first and checks the fans, and the heat limit is lower.
    case tested, beta, none

    static let testedModels: Set<String> = ["Mac17,10"]
    static let chips = ["Apple M4", "Apple M5"]

    /// - Parameter product: the name of the product, for example "MacBook Pro (16-inch)". Only laptops are supported.
    public init(model: String, chip: String, product: String) {
        if Self.testedModels.contains(model) { self = .tested }
        else if product.hasPrefix("MacBook"), Self.chips.contains(where: { chip == $0 || chip.hasPrefix($0 + " ") }) { self = .beta }
        else { self = .none }
    }

    /// The helper returns the fans to Automatic at this core temperature. 101 C is normal on the tested Mac.
    public var heatLimit: Float { self == .tested ? 105 : 95 }

    public static var supportsAdaptiveCooling: Bool { model == "Mac17,10" }

    public static let model = text("hw.model"), chip = text("machdep.cpu.brand_string")
    public static let product: String = {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return "unknown" }
        defer { IOObjectRelease(entry) }
        let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data
        return data.map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } ?? "unknown"
    }()
    public static let current = MacSupport(model: model, chip: chip, product: product)

    private static func text(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "unknown" }
        var text = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &text, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: text)
    }
}
