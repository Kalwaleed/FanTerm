import Dispatch
import FanCore
import Testing
@testable import HelperCore

@Suite struct AdaptiveCoolingTests {
    @Test func curveRaisesImmediatelyAndLowersOnlyAfterSustainedCooling() {
        var curve = CoolingCurve()
        let start = DispatchTime.now()
        for (temperature, percent) in [(79, 0), (80, 50), (85, 65), (90, 80), (95, 100)] {
            curve.update(core: Float(temperature), pressure: .nominal, now: start)
            #expect(curve.percent == percent)
        }
        curve.update(core: 50, pressure: .nominal, now: start + 1)
        curve.update(core: 50, pressure: .nominal, now: start + 10)
        #expect(curve.percent == 100)
        curve.update(core: 50, pressure: .moderate, now: start + 11)
        curve.update(core: 50, pressure: .nominal, now: start + 12)
        #expect(curve.percent == 100)
        curve.update(core: 50, pressure: .nominal, now: start + 22)
        #expect(curve.percent == 0)
    }

    @Test func samplesAutomaticOncePerFanAndReleasesTheFloorOnAuto() throws {
        let rig = try Rig(adaptiveCooling: true) { smc in
            smc.keys["F0Tg"] = .rpm(4100)
            smc.keys["F1Tg"] = .rpm(2900)
        }
        let c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2000") == "ok")
        #expect(rig.target(0) == 4100 && rig.mode(1) == .automatic)
        #expect(c.ask("set 1 3100") == "ok")
        #expect(rig.target(1) == 3100)
        #expect(c.ask("full") == "ok")
        #expect(c.ask("set 0 2000") == "ok")
        #expect(rig.target(0) == 4100 && rig.target(1) == 6750)
        #expect(c.ask("auto") == "ok")
        #expect(c.ask("set 0 2200") == "ok")
        #expect(rig.target(0) == 2200)
        c.close()
    }

    @Test func raisesOnlyControlledFansAndTracksPressureWithNoSliderMovement() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2000") == "ok")
        rig.core = 90
        #expect(rig.eventually { rig.target(0) == 5000 })
        #expect(rig.mode(1) == .automatic)
        #expect(c.ask("set 1 6000") == "ok")
        #expect(rig.target(1) == 6000)
        rig.pressure = .moderate
        rig.server.pressureChanged()
        #expect(rig.eventually { rig.target(0) == 6250 && rig.target(1) == 6750 })
        #expect(c.ask("set 1 2000") == "ok")
        #expect(rig.target(1) == 6750)
        rig.pressure = .heavy
        #expect(c.line() == "cancelled heat yes macOS heat warning")
        #expect(rig.automatic)
        c.close()
    }

    @Test func neverTakesBackAReleasedFanDuringBoost() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2000") == "ok")
        try rig.smc.write("F0md", .mode(.automatic))
        rig.core = 95
        #expect(c.line() == "cancelled fault yes fan 0 lost its target")
        #expect(rig.automatic)
        c.close()
    }
}
