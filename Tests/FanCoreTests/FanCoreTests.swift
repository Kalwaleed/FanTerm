import FanSim
import Foundation
import Testing
@testable import FanCore

func controller(_ smc: SimulatedSMC) throws -> FanController {
    try FanController(port: smc, settle: 0.02)
}

@Suite struct Encoding {
    @Test func rpmIsLittleEndianFloat() {
        #expect(SMCValue.rpm(2500).bytes == [0x00, 0x40, 0x1C, 0x45])
        #expect(SMCValue.rpm(2500).type == "flt ")
        #expect(SMCValue.rpm(2500).float == 2500)
    }
    @Test func floatRefusesOtherTypes() {
        #expect(SMCValue(type: "ui8 ", bytes: [1]).float == nil)
        #expect(SMCValue(type: "flt ", bytes: [1, 2]).float == nil)
        #expect(SMCValue(type: "flt ", bytes: [0, 0, 0xC0, 0x7F]).float == nil) // NaN
    }
    @Test func fourCharacterCodes() {
        #expect(fourCC("F0Tg") == 0x4630_5467)
        #expect(fourCCString(0x4630_5467) == "F0Tg")
    }
}

@Suite struct LimitsTests {
    @Test(arguments: [(99999, 6250), (100, 1350), (0, 1350), (-5, 1350), (2500, 2500), (1350, 1350), (6250, 6250)])
    func clamp(input: Int, expected: Int) {
        #expect(FanLimits(min: 1350, max: 6250).clamp(input) == expected)
    }
}

@Suite struct Parser {
    @Test func accepted() {
        #expect(FanCommand(line: "auto") == .auto)
        #expect(FanCommand(line: "full") == .fullBlast)
        #expect(FanCommand(line: "full 0") == nil)
        #expect(FanCommand(line: "set 0 2500") == .set(fan: 0, rpm: 2500))
        #expect(FanCommand(line: "set 1 6750") == .set(fan: 1, rpm: 6750))
    }
    @Test(arguments: ["", " ", "AUTO", "auto ", " auto", "auto 1", "set", "set 0", "set 0 ", "set 0 2500 1",
                      "set  0 2500", "set -1 2500", "set 0 -2500", "set 0 +2500", "set 0 2500.5", "set 0 1e4",
                      "set 0 0x9c4", "set 0 ٢٥٠٠", "set 10 2500", "set 0 250000", "set 0 99999999999999999999",
                      "set a b", "set 0 2500;auto", "auto\u{0}", "max", "set 0 nan"])
    func refused(line: String) { #expect(FanCommand(line: line) == nil) }
    @Test func encodingIsReversible() {
        for c in [FanCommand.auto, .fullBlast, .set(fan: 1, rpm: 1350)] { #expect(FanCommand(line: c.line) == c) }
    }
}

@Suite struct Controller {
    @Test func aSwitchOfAnotherTypeIsNotSupported() {
        let smc = SimulatedSMC(); smc.keys["Ftst"] = .rpm(0)
        #expect(throws: FanError.notSupported("switch has type flt , size 4")) { try controller(smc) }
    }
    @Test func limitsWithNoWholeSpeedAreNotSupported() {
        let smc = SimulatedSMC(); smc.keys["F0Mn"] = .rpm(1000.2); smc.keys["F0Mx"] = .rpm(1000.8)
        #expect(throws: FanError.notSupported("limits of fan 0")) { try controller(smc) }
        smc.keys["F0Mx"] = .rpm(1001.5) // one whole speed is not a range
        #expect(throws: FanError.notSupported("limits of fan 0")) { try controller(smc) }
    }
    @Test func readsFans() throws {
        let c = try controller(SimulatedSMC())
        #expect(c.limits == [FanLimits(min: 1350, max: 6250), FanLimits(min: 1350, max: 6750)])
        #expect(try c.state(0) == FanState(mode: .automatic, target: 0, rpm: 0))
    }
    @Test func targetIsWrittenBeforeTheMode() throws {
        let smc = SimulatedSMC(); let c = try controller(smc)
        try c.set(fan: 0, rpm: 2500)
        #expect(smc.writes == ["F0Tg", "F0md"])
    }
    @Test func speedChangesWhileManual() throws {
        let smc = SimulatedSMC(); let c = try controller(smc)
        try c.set(fan: 0, rpm: 2500); try c.set(fan: 0, rpm: 3000)
        #expect(try c.state(0).target == 3000)
    }
    @Test func setIsReadBack() throws {
        let smc = SimulatedSMC(); let c = try controller(smc)
        try c.set(fan: 1, rpm: 2500)
        #expect(try c.state(1) == FanState(mode: .manual, target: 2500, rpm: 2500))
        #expect(try c.state(0).mode == .automatic)
    }
    @Test(arguments: [(0, 1349), (0, 6251), (1, 6751), (2, 2500), (-1, 2500)])
    func outOfRangeIsRefusedWithNoWrite(fan: Int, rpm: Int) throws {
        let smc = SimulatedSMC(); let c = try controller(smc)
        #expect(throws: FanError.self) { try c.set(fan: fan, rpm: rpm) }
        #expect(smc.writes.isEmpty)
    }
    @Test(arguments: ["F0Tg", "F0md"])
    func failedReadBackReturnsAllFansToAutomatic(key: String) throws {
        let smc = SimulatedSMC(); let c = try controller(smc)
        try c.set(fan: 1, rpm: 3000)
        smc.stuck = [key]
        #expect(throws: FanError.self) { try c.set(fan: 0, rpm: 2500) }
        #expect(try c.state(0).mode == .automatic)
        #expect(try c.state(1).mode == .automatic)
    }
    @Test func automaticTriesEveryFan() throws {
        let smc = SimulatedSMC(); let c = try controller(smc)
        try c.set(fan: 0, rpm: 2500); try c.set(fan: 1, rpm: 2500)
        smc.failing = ["F0md"]
        #expect(throws: FanError.self) { try c.automatic() }
        #expect(try c.state(1).mode == .automatic)
    }
    @Test func otherMacsUseAnUppercaseModeKey() throws {
        let smc = SimulatedSMC(modeSuffix: "Md")
        let c = try controller(smc)
        try c.set(fan: 0, rpm: 2500)
        #expect(smc.writes == ["F0Tg", "F0Md"])
        try c.automatic()
        #expect(try c.state(0).mode == .automatic)
    }
    @Test func m4TargetFaultIsDecidedByTheRead() throws {
        /// Reports a fault for each target write. `applies` is false when the value is also lost.
        struct Faulty: SMCPort {
            let smc = SimulatedSMC.m4(releaseDelay: 0.05), applies: Bool
            func read(_ key: String) throws -> SMCValue { try smc.read(key) }
            func write(_ key: String, _ value: SMCValue) throws {
                if !key.hasSuffix("Tg") { return try smc.write(key, value) }
                if applies { try smc.write(key, value) }
                throw SMCError.refused(key: key, result: 0x87)
            }
        }
        let works = try FanController(port: Faulty(applies: true), settle: 0.1, unlockTime: 1)
        try works.set(fan: 0, rpm: 2500)
        #expect(try works.state(0).target == 2500)
        let lost = try FanController(port: Faulty(applies: false), settle: 0.1, unlockTime: 1)
        #expect(throws: FanError.notConfirmed("F0Tg")) { try lost.set(fan: 0, rpm: 2500) }
        #expect(try lost.state(0).mode == .automatic && !lost.isSwitchOn)
    }
    @Test func m4WaitsOnlyDirectlyAfterAutomatic() throws {
        let smc = SimulatedSMC.m4(releaseDelay: 0.05, stopDelay: 60); smc.turnAtMinimum()
        let c = try FanController(port: smc, settle: 0.1, unlockTime: 1, returnTime: 0.5)
        func time(_ body: () throws -> Void) rethrows -> Double { let s = Date(); try body(); return Date().timeIntervalSince(s) }
        #expect(try time { try c.set(fan: 0, rpm: 2500) } < 0.4) // macOS had the fans for a long time
        try c.automatic()
        #expect(c.isAutomatic)
        #expect(try time { try c.set(fan: 0, rpm: 2500) } >= 0.5)
        try c.automatic()
        #expect(throws: FanError.interrupted) { try c.set(fan: 0, rpm: 2500) { c.isSwitchOn } } // macOS controls the fans in this wait
        #expect(c.isAutomatic)
    }
    @Test(arguments: [Float(1e19), -1, 30_000])
    func impossibleSpeedsAreRefused(value: Float) throws {
        let smc = SimulatedSMC(), c = try controller(smc)
        smc.keys["F0Ac"] = .rpm(value)
        #expect(throws: FanError.self) { try c.state(0) }
        #expect(c.rpm(0) == nil)
    }
    @Test func badHardwareIsRefused() {
        #expect(throws: (any Error).self) { try controller(SimulatedSMC(fans: 0)) }
        let smc = SimulatedSMC(); smc.keys["F0Mx"] = .rpm(0)
        #expect(throws: (any Error).self) { try controller(smc) }
        let old = SimulatedSMC(); old.keys["F0md"] = nil
        #expect(throws: (any Error).self) { try controller(old) }
    }
}

@Suite struct Rise {
    private func verdict(_ speeds: [Int], _ heat: Float, _ seconds: Double) -> FanRise.Verdict {
        var rise = FanRise(limits: [FanLimits(min: 1350, max: 5777), FanLimits(min: 1350, max: 5777)])
        rise.add(speeds: [1350, 1458], hottest: 50, seconds: 100)
        rise.add(speeds: speeds, hottest: heat, seconds: seconds)
        return rise.verdict
    }
    @Test func theThreeResults() {
        #expect(verdict([2500, 2600], 94, 12) == .rises)
        #expect(verdict([4009, 1782], 99, 5) == .unknown) // the short peak of a fan that starts, as on the Mac16,5
        #expect(verdict([1360, 1460], 94, 70) == .stays)
        #expect(verdict([2500, 1460], 94, 70) == .stays) // one fan is not enough
        #expect(verdict([1360, 1460], 94, 20) == .unknown)
        #expect(verdict([1360, 1460], 80, 500) == .unknown)
    }
}

@Suite struct Models {
    @Test func onlyTheTestedModelIsNotBeta() {
        #expect(MacSupport(model: "Mac17,10", chip: "Apple M5 Max", product: "MacBook Pro") == .tested)
        for product in ["Mac mini", "Mac Studio", "iMac", "unknown", ""] { #expect(MacSupport(model: "Mac16,10", chip: "Apple M4", product: product) == .none) }
        // The tests on GitHub run on a virtual Mac, which has its own product name.
        #expect(MacSupport.product.hasPrefix("Mac") || MacSupport.product.hasPrefix("Apple Virtual Machine"))
        for chip in ["Apple M4", "Apple M4 Pro", "Apple M4 Max", "Apple M5", "Apple M5 Pro"] { #expect(MacSupport(model: "Mac99,1", chip: chip, product: "MacBook Pro (14-inch)") == .beta) }
        for chip in ["Apple M1 Max", "Apple M3 Ultra", "Apple M6", "Apple M40", "Intel(R) Core(TM) i9", "unknown"] { #expect(MacSupport(model: "Mac99,1", chip: chip, product: "MacBook Pro (14-inch)") == .none) }
        #expect(MacSupport.tested.heatLimit == 105 && MacSupport.beta.heatLimit == 95)
        #expect(MacSupport.model != "unknown" && MacSupport.chip.hasPrefix("Apple"))
    }
    @Test func anUnreadableSwitchIsNotIgnored() {
        struct Broken: SMCPort {
            func read(_ key: String) throws -> SMCValue { if key == "Ftst" { throw SMCError.call(key: key, code: 1) }; return try SimulatedSMC().read(key) }
            func write(_ key: String, _ value: SMCValue) throws {}
        }
        #expect(throws: FanError.self) { try FanController(port: Broken()) }
    }
}
