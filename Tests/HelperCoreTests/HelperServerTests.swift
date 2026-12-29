import Darwin
import FanSim
import Foundation
import Security
import Testing
@testable import FanCore
@testable import HelperCore

func unixAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8) }
    return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}

/// A helper with simulated fans on a real socket.
final class Rig {
    let adaptiveCooling: Bool
    let smc: SimulatedSMC
    let path = "/tmp/ft-\(UUID().uuidString.prefix(8)).sock"
    var server: HelperServer!
    let lock = NSLock()
    private var _quick: Float? = 50, _core: Float? = 50, _pressure: ThermalPressure? = .nominal, _exits = 0, _lines: [String] = []
    var lines: [String] { locked { _lines } }
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    var quick: Float? { get { locked { _quick } } set { locked { _quick = newValue } } }
    var core: Float? { get { locked { _core } } set { locked { _core = newValue } } }
    var pressure: ThermalPressure? { get { locked { _pressure } } set { locked { _pressure = newValue } } }
    var exits: Int { locked { _exits } }

    init(smc: SimulatedSMC = SimulatedSMC(), limit: Float = 105, adaptiveCooling: Bool = false,
         timing: HelperServer.Timing = .init(heatCheck: 0.05, exitDelay: 0.3, busyDelay: 0.1), before: (SimulatedSMC) throws -> Void = { _ in }) throws {
        self.adaptiveCooling = adaptiveCooling
        self.smc = smc
        smc.showDelay = 0.01
        try before(smc)
        server = HelperServer(
            listener: try #require(SocketListener(path: path)), fans: try FanController(port: smc, settle: 0.1, unlockTime: 1, returnTime: 0.2),
            heat: HeatSensor(limit: limit, quick: { self.quick }, hottestCore: { usleep(20_000); return self.core }, pressure: { self.pressure }),
            timing: timing, adaptiveCooling: adaptiveCooling, log: { line in self.locked { self._lines.append(line) } }, exit: { self.locked { self._exits += 1 } })
        server.start()
    }

    var isM4: Bool { (try? smc.read("Ftst")) != nil }
    var switchIsOn: Bool { (try? smc.read("Ftst"))?.byte == 1 }
    func mode(_ fan: Int) -> FanMode { (try! smc.read("F\(fan)\(isM4 ? "Md" : "md")").byte!) == 1 ? .manual : .automatic }
    func target(_ fan: Int) -> Float { try! smc.read("F\(fan)Tg").float! }
    var automatic: Bool { mode(0) == .automatic && mode(1) == .automatic && !switchIsOn }
    func eventually(_ seconds: Double = 2, _ check: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if check() { return true }; usleep(5000) }
        return check()
    }
}

final class Client {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    private var buffer = [UInt8]()
    init(_ rig: Rig) {
        var t = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        #expect(unixAddress(rig.path) { connect(fd, $0, $1) } == 0)
    }
    func line() -> String? {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let s = String(decoding: buffer[..<end], as: UTF8.self); buffer.removeSubrange(...end); return s
            }
            var b = [UInt8](repeating: 0, count: 256); let n = read(fd, &b, 256)
            guard n > 0 else { return nil }
            buffer += b.prefix(n)
        }
    }
    func send(_ s: String) { let b = Array(s.utf8); _ = write(fd, b, b.count) }
    func ask(_ s: String) -> String? { send(s + "\n"); return line() }
    func close() { Darwin.close(fd) }
}

@Suite(.serialized) struct Helper {
    @Test func moderatePressureAllowsOnlyConfirmedFullBlast() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        #expect(c.ask("full") == "ok")
        rig.pressure = .moderate
        rig.server.pressureChanged()
        usleep(180_000)
        #expect(rig.target(0) == 6250 && rig.target(1) == 6750)
        rig.core = 105
        #expect(c.line() == "cancelled heat yes 105 C")
        #expect(rig.automatic)
        #expect(c.ask("full") == "cancelled heat yes 105 C")
        #expect(rig.automatic)
    }

    @Test func fullBlastStartsAndHoldsAtHeavyPressure() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        rig.pressure = .heavy
        #expect(c.ask("full") == "ok")
        rig.server.pressureChanged()
        usleep(180_000)
        #expect(rig.mode(0) == .manual && rig.mode(1) == .manual)
        #expect(rig.target(0) == 6250 && rig.target(1) == 6750)
        rig.core = 105
        #expect(c.line() == "cancelled heat yes 105 C")
        #expect(rig.automatic)
    }

    @Test func pressureAboveHeavyEndsFullBlast() throws {
        for level in [ThermalPressure.trapping, .sleeping] {
            let rig = try Rig(adaptiveCooling: true), c = Client(rig)
            _ = c.line()
            #expect(c.ask("full") == "ok")
            rig.pressure = level
            #expect(c.line() == "cancelled heat yes macOS heat warning")
            #expect(rig.automatic)
            #expect(c.ask("full") == "cancelled heat yes macOS heat warning")
            #expect(rig.automatic)
        }
    }

    @Test func heavyPressureRefusesEachRequestBelowFullBlast() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        rig.pressure = .heavy
        // One fan at its maximum is not Full blast: the other fan is on Automatic.
        for command in ["set 0 3000", "set 0 6250"] {
            #expect(c.ask(command) == "cancelled heat yes macOS heat warning")
            #expect(c.line() == "error macOS heat warning")
            #expect(rig.automatic)
        }
        // A lower request ends Full blast.
        #expect(c.ask("full") == "ok")
        #expect(c.ask("set 0 3000") == "cancelled heat yes macOS heat warning")
        #expect(rig.automatic)
    }

    @Test func fullBlastRequiresPressureAndCoreReadings() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        rig.pressure = nil
        #expect(c.ask("full") == "cancelled fault yes macOS pressure unavailable")
        _ = c.line()
        rig.pressure = .moderate
        #expect(c.ask("full") == "ok")
        rig.core = nil
        #expect(c.line() == "cancelled fault yes temperature not readable")
        #expect(rig.automatic)
    }

    @Test func fullBlastStopsOnPartialFailureOrLostTarget() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        rig.smc.failing = ["F1Tg"]
        #expect(c.ask("full")?.hasPrefix("cancelled fault yes fan control failed") == true)
        #expect(rig.automatic)
        _ = c.line()
        rig.smc.failing = []
        #expect(c.ask("full") == "ok")
        try rig.smc.write("F0Tg", .rpm(2000))
        #expect(c.line() == "cancelled fault yes fan 0 lost its target")
        #expect(rig.automatic)
    }

    @Test func stalledFullBlastTimesOut() throws {
        let rig = try Rig(adaptiveCooling: true, timing: Self.quickSpeedCheck), c = Client(rig)
        _ = c.line()
        rig.smc.frozenSpeed = true
        #expect(c.ask("full") == "ok")
        #expect(c.line() == "cancelled fault yes fan 0 did not reach speed")
        #expect(rig.automatic)
    }

    @Test func fullBlastRequiresSupportedModelWithoutSwitch() throws {
        for rig in [try Rig(adaptiveCooling: false), try Rig(smc: .m4(), adaptiveCooling: true)] {
            let c = Client(rig)
            _ = c.line()
            #expect(c.ask("full") == "error full blast unavailable")
            #expect(rig.automatic)
        }
    }

    @Test func fullBlastEndsOnSleepOrDisconnect() throws {
        let rig = try Rig(adaptiveCooling: true), c = Client(rig)
        _ = c.line()
        #expect(c.ask("full") == "ok")
        #expect(rig.server.willSleep() && rig.automatic)
        #expect(c.ask("full") == "error sleeping")
        rig.server.didWake()
        #expect(c.ask("full") == "ok")
        c.close()
        #expect(rig.eventually { rig.automatic })
    }

    @Test func startRepairsManualMode() throws {
        let rig = try Rig { try $0.write("F0Tg", .rpm(1350)); try $0.write("F0md", .mode(.manual)) }
        #expect(rig.automatic)
    }
    @Test func setAndAuto() throws {
        let rig = try Rig(), c = Client(rig)
        #expect(c.line() == "ready")
        #expect(c.ask("set 0 2500") == "ok")
        #expect(rig.target(0) == 2500 && rig.mode(0) == .manual && rig.mode(1) == .automatic)
        #expect(c.ask("auto") == "ok")
        #expect(rig.automatic)
    }
    @Test func badInputIsRefusedAndChangesNothing() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        let writes = rig.smc.writes.count
        for s in ["set 0 99999", "set 0 100", "set 5 2500", "rm -rf", "", "SET 0 2500", "set 0 2500 "] {
            #expect(c.ask(s)?.hasPrefix("error") == true)
        }
        c.send("\u{0}\u{1}\n"); #expect(c.line()?.hasPrefix("error") == true)
        #expect(rig.smc.writes.count == writes && rig.target(0) == 2500)
    }
    @Test func longLineEndsTheClient() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        c.send(String(repeating: "x", count: 5000))
        #expect(c.line() == nil)
        #expect(rig.eventually { rig.automatic })
    }
    @Test func secondClientIsBusy() throws {
        let rig = try Rig(), a = Client(rig)
        _ = a.line(); _ = a.ask("set 0 2500")
        let b = Client(rig)
        #expect(b.line() == "busy"); #expect(b.line() == nil)
        #expect(rig.target(0) == 2500 && rig.mode(0) == .manual)
        #expect(a.ask("set 0 3000") == "ok")
    }
    @Test func theSignatureRuleIsValid() throws {
        let text = try #require(ClientSignature.rule(app: FanTermID.app, team: "ABCDE12345"))
        var rule: SecRequirement?
        #expect(SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess)
    }
    @Test func theRuleRefusesOtherText() {
        #expect(ClientSignature.rule(app: "a\" or anchor apple generic or identifier \"b", team: "ABCDE12345") == nil)
        #expect(ClientSignature.rule(app: FanTermID.app, team: "") == nil)
    }
    @Test func aQuickReconnectIsNotBusy() throws {
        // The end of the old client can arrive after the new client.
        let rig = try Rig(), a = Client(rig); _ = a.line()
        let b = Client(rig); usleep(30_000); a.close()
        #expect(b.line() == "ready")
    }

    // MARK: M4

    @Test func m4WaitsForTheFansAndReturnsThem() throws {
        let rig = try Rig(smc: .m4()), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2500") == "ok"); #expect(c.ask("set 1 2500") == "ok")
        #expect(rig.switchIsOn && rig.target(0) == 2500 && rig.target(1) == 2500)
        #expect(c.ask("auto") == "ok")
        #expect(rig.automatic)
    }
    @Test func m4OneFanAloneIsCancelled() throws {
        let rig = try Rig(smc: .m4(), timing: .init(heatCheck: 0.05, exitDelay: 0.3, busyDelay: 0.1, noControlGrace: 0.3)), c = Client(rig)
        #expect(c.line() == "ready")
        #expect(c.ask("set 0 2500") == "ok")
        #expect(rig.switchIsOn && rig.mode(1) == .automatic) // nobody controls fan 1
        #expect(c.line() == "cancelled fault yes a fan had no control")
        #expect(rig.eventually { rig.automatic })
        // The old fault must not end the next speed.
        #expect(c.ask("set 0 2500") == "ok"); #expect(c.ask("set 1 2500") == "ok")
        usleep(700_000)
        #expect(rig.switchIsOn && rig.mode(0) == .manual && rig.mode(1) == .manual)
        #expect(rig.lines.filter { $0.contains("no control") }.count == 1)
    }
    @Test func m4AllFansManualAreKept() throws {
        let rig = try Rig(smc: .m4(), timing: .init(heatCheck: 0.05, exitDelay: 0.3, busyDelay: 0.1, noControlGrace: 0.3)), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2500") == "ok"); #expect(c.ask("set 1 2500") == "ok")
        usleep(700_000)
        #expect(rig.switchIsOn && rig.mode(0) == .manual && rig.mode(1) == .manual)
        #expect(!rig.lines.contains { $0.contains("no control") })
    }
    @Test func oneFanAloneIsKeptOnAMacWithNoSwitch() throws {
        let rig = try Rig(timing: .init(heatCheck: 0.05, exitDelay: 0.3, busyDelay: 0.1, noControlGrace: 0.1)), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2500") == "ok")
        usleep(400_000)
        #expect(rig.mode(0) == .manual && rig.mode(1) == .automatic)
    }
    @Test func m4StartTurnsTheSwitchOffAfterACrash() throws {
        let rig = try Rig(smc: .m4()) { try $0.write("Ftst", SMCValue(type: "ui8 ", bytes: [1])) }
        #expect(rig.automatic)
    }
    @Test func m4DisconnectTurnsTheSwitchOff() throws {
        let rig = try Rig(smc: .m4()), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500"); c.close()
        #expect(rig.eventually { rig.automatic })
    }
    @Test func m4SwitchThatStaysOnIsTriedAgain() throws {
        let rig = try Rig(smc: .m4()), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.smc.failing = ["Ftst"]
        #expect(c.ask("auto")?.hasPrefix("error") == true)
        rig.smc.failing = []
        #expect(rig.eventually { rig.automatic })
    }
    @Test func m4ThatNeverReleasesTheFansReturnsToAutomatic() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 60)), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2500")?.hasPrefix("error") == true)
        #expect(rig.automatic)
    }
    @Test func m4SetsAgainDirectlyAfterAutomatic() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 0.2, stopDelay: 0.4)), c = Client(rig)
        _ = c.line()
        for _ in 0..<3 {
            #expect(c.ask("set 0 2500") == "ok"); #expect(c.ask("set 1 2500") == "ok")
            #expect(c.ask("auto") == "ok")
        }
        #expect(!rig.lines.contains { $0.contains("FAILED") || $0.contains("not set") })
    }
    @Test func m4LogShowsTheModesAndTheTimeSinceAutomatic() throws {
        let rig = try Rig(smc: .m4(stopDelay: 60)), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500"); _ = c.ask("auto"); _ = c.ask("set 0 3000")
        #expect(rig.lines.contains { $0.hasPrefix("fan 0 to 2500: modes 3 3, switch 0") })
        #expect(rig.lines.contains("Automatic: command (modes 0 0, switch 0)"))
        #expect(rig.lines.contains { $0.hasPrefix("fan 0 to 3000: modes 0 0, switch 0, 0.") && $0.hasSuffix(" s after Automatic") })
    }
    @Test func m4StartWritesNothingWhileMacOSTurnsTheFans() throws {
        let rig = try Rig(smc: .m4(stopDelay: 60)) { $0.turnAtMinimum() }
        #expect(rig.automatic && rig.smc.writes.isEmpty && rig.target(1) == 1458)
        #expect(rig.eventually { rig.exits == 1 })
    }
    @Test func m4FailedWaitSaysWhy() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 60)), c = Client(rig)
        _ = c.line()
        #expect(c.ask("set 0 2500")?.contains("macOS did not release the fans") == true)
        #expect(rig.lines.contains { $0.hasPrefix("fan 0 not set after") && $0.contains("modes 3 3, switch 0") })
        #expect(rig.automatic)
    }
    @Test func m4ClientThatEndsDuringTheWaitEndsIt() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 60)), c = Client(rig)
        _ = c.line(); c.send("set 0 2500\n"); usleep(200_000)
        #expect(rig.switchIsOn)
        c.close()
        #expect(rig.eventually(0.5) { rig.automatic })
    }
    @Test func m4SensorFaultEndsTheWait() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 60)), c = Client(rig)
        _ = c.line()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { rig.quick = nil; rig.core = nil }
        #expect(c.ask("set 0 2500")?.hasPrefix("cancelled fault yes") == true)
        #expect(rig.automatic)
    }
    @Test func m4HeatEndsTheWait() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 60), limit: 95), c = Client(rig)
        _ = c.line()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { rig.quick = 96; rig.core = 96 }
        #expect(c.ask("set 0 2500") == "cancelled heat yes 96 C")
        #expect(rig.automatic)
    }
    @Test func m4SleepEndsTheWait() throws {
        let rig = try Rig(smc: .m4(releaseDelay: 60)), c = Client(rig)
        _ = c.line(); c.send("set 0 2500\n"); usleep(200_000)
        let start = Date()
        #expect(rig.server.willSleep())
        #expect(Date().timeIntervalSince(start) < 0.6 && rig.automatic)
        #expect(c.line() == "error sleeping")
    }
    @Test func disconnectReturnsToAutomaticThenExits() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 1 2500")
        c.close()
        #expect(rig.eventually { rig.automatic })
        #expect(rig.exits == 0)
        #expect(rig.eventually { rig.exits == 1 })
    }
    @Test func reconnectCancelsTheExit() throws {
        let rig = try Rig(), a = Client(rig)
        _ = a.line(); a.close(); usleep(100_000)
        let b = Client(rig)
        #expect(b.line() == "ready")
        usleep(500_000)
        #expect(rig.exits == 0)
        #expect(b.ask("set 0 2500") == "ok")
    }
    @Test func noClientExits() throws { let rig = try Rig(); #expect(rig.eventually { rig.exits == 1 }) }

    @Test func overheatReturnsToAutomaticThenTellsTheClient() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.core = 106; rig.quick = 110
        #expect(c.line() == "cancelled heat yes 106 C")
        #expect(rig.automatic)
        #expect(c.ask("set 0 2500") == "cancelled heat yes 106 C")
        #expect(c.line() == "error too hot: 106 C")
        #expect(rig.automatic)
        rig.core = 60; rig.quick = 60
        #expect(c.ask("set 0 2500") == "ok")
    }
    @Test func overheatWorksWhenTheClientDoesNotRead() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.core = 120; rig.quick = 120
        #expect(rig.eventually { rig.automatic })
        withExtendedLifetime(c) {}
    }
    @Test func highQuickSensorAloneIsSafe() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); rig.quick = 108; rig.core = 101
        #expect(c.ask("set 0 1350") == "ok")
        usleep(200_000)
        #expect(rig.mode(0) == .manual)
    }
    @Test func gpuHeatIsSeenWhenTheQuickSensorIsLower() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); rig.quick = 85; rig.core = 85
        #expect(c.ask("set 0 1350") == "ok")
        rig.core = 105; rig.quick = 100.5 // 4.5 C lower: measured on this Mac
        #expect(c.line() == "cancelled heat yes 105 C")
    }
    @Test func pressureTriggersWithNoWait() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.pressure = .moderate; rig.server.pressureChanged()
        #expect(c.line() == "cancelled heat yes macOS heat warning")
        #expect(rig.automatic)
    }
    @Test func unreadableTemperature() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.quick = nil; rig.core = nil
        #expect(c.line() == "cancelled fault yes temperature not readable")
        #expect(rig.automatic)
        #expect(c.ask("set 0 2500") == "cancelled fault yes temperature not readable")
        #expect(c.line() == "error temperature not readable")
    }
    @Test func overheatSaysWhenAutomaticFailed() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.smc.failing = ["F0md"]; rig.core = 107; rig.quick = 107
        #expect(c.line() == "cancelled heat no 107 C")
        rig.smc.failing = []
        #expect(rig.eventually { rig.automatic })
    }
    @Test func oldFailureDoesNotCancelANewSpeed() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.smc.failing = ["F0md"]
        #expect(c.ask("auto")?.hasPrefix("error") == true)
        rig.smc.failing = []
        #expect(c.ask("auto") == "ok")
        #expect(c.ask("set 0 3000") == "ok")
        usleep(300_000)
        #expect(rig.target(0) == 3000 && rig.mode(0) == .manual)
    }
    @Test func aSpeedAfterAFailedAutomaticConfirmsAutomaticFirst() throws {
        // A long time between heat checks, so that only the command can repair the state.
        let rig = try Rig(timing: .init(heatCheck: 5, exitDelay: 0.3, busyDelay: 0.1)), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500"); _ = c.ask("set 1 2500")
        rig.smc.failing = ["F1md"]
        #expect(c.ask("auto")?.hasPrefix("error") == true)
        rig.smc.failing = []
        #expect(c.ask("set 0 3000") == "ok")
        #expect(rig.lines.contains { $0.hasPrefix("Automatic: before a new speed") })
        #expect(rig.target(0) == 3000 && rig.mode(0) == .manual && rig.mode(1) == .automatic)
    }
    @Test func aSpeedIsRefusedWhileAutomaticStaysFailed() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500"); _ = c.ask("set 1 2500")
        rig.smc.failing = ["F1md"]
        #expect(c.ask("auto")?.hasPrefix("error") == true)
        let targets = rig.smc.writes.filter { $0.hasSuffix("Tg") }.count
        #expect(c.ask("set 0 3000") == "error the SMC did not confirm Automatic")
        usleep(200_000)
        #expect(rig.smc.writes.filter { $0.hasSuffix("Tg") }.count == targets && rig.mode(0) == .automatic)
        rig.smc.failing = []
        #expect(rig.eventually { rig.automatic })
        #expect(c.ask("set 0 3000") == "ok")
    }
    @Test func autoRepairsTheSpeedOfAnotherProgram() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line()
        try rig.smc.write("F0Tg", .rpm(3000)); try rig.smc.write("F0md", .mode(.manual))
        #expect(c.ask("auto") == "ok")
        #expect(rig.automatic)
    }
    @Test func shortSensorGapDoesNotRefuseASpeed() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); rig.quick = nil; rig.core = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { rig.quick = 50; rig.core = 50 }
        #expect(c.ask("set 0 2500") == "ok")
    }
    @Test func quickSensorBelowTheCoresIsNotTrusted() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); rig.quick = 50; rig.core = 80
        #expect(c.ask("set 0 1350") == "ok")
        rig.core = 106
        #expect(c.line() == "cancelled heat yes 106 C")
    }
    @Test func coreHeatIsSeenWhenTheQuickSensorStaysLow() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); rig.quick = 60; rig.core = 60
        #expect(c.ask("set 0 1350") == "ok")
        rig.core = 106 // the quick sensor stays at 60 C
        #expect(c.line() == "cancelled heat yes 106 C")
        #expect(rig.automatic)
    }
    @Test func silentCoresAreAFaultWhenTheQuickSensorIsLow() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.core = nil // the quick sensor stays at 50 C
        #expect(c.line() == "cancelled fault yes temperature not readable")
    }
    @Test func theQuickSensorIsComparedDuringAHeldSpeed() {
        var quick: Float = 60, core: Float = 60, scans = 0
        let heat = HeatSensor(fullScanEvery: 3, quick: { quick }, hottestCore: { scans += 1; return core }, pressure: { .nominal })
        #expect(heat.readAll() == .safe && scans == 1)
        for _ in 0..<2 { #expect(heat.read() == .safe) }
        #expect(scans == 1)
        core = 80 // 20 C above the quick sensor: seen at the next full scan
        #expect(heat.read() == .safe && scans == 2)
        quick = 50
        #expect(heat.read() == .safe && scans == 3) // not trusted: the cores decide each time
    }
    @Test func keysThatNeverGiveAValueDoNotCountAsSilent() {
        let keys = (0..<146).map { "Tp\($0)" }
        var scan = HeatSensor.CoreScan(), live = 66
        let value: (String) -> Float? = { key in Int(key.dropFirst(2))! < live ? 50 : nil }
        #expect(scan.hottest(keys, value: value) == 50) // 80 keys never give a value
        live = 40
        #expect(scan.hottest(keys, value: value) == 50) // 40 of 66 is enough
        live = 30
        #expect(scan.hottest(keys, value: value) == nil) // less than half of the 66 that gave a value before
        live = 66
        #expect(scan.hottest(keys, value: value) == 50)
    }
    @Test func aFewEarlySensorsDoNotDecideAlone() {
        let keys = (0..<146).map { "Tp\($0)" }
        var scan = HeatSensor.CoreScan()
        #expect(scan.hottest(keys) { $0 == "Tp0" || $0 == "Tp1" || $0 == "Tp2" ? 50 : nil } == nil)
        #expect(scan.hottest(["Tp0", "Tp1"]) { _ in 50 } == 50) // a Mac with 2 sensors
        #expect(scan.hottest([]) { _ in 50 } == nil)
    }
    @Test func coreKeysAreChosenByTypeNotByARead() {
        let types = ["Tp01": ("flt ", 4), "Tg05": ("flt ", 4), "Tp0X": ("ui8 ", 1), "TVDM": ("flt ", 4)]
        #expect(HeatSensor.coreKeys(["Tp01", "Tg05", "Tp0X", "TVDM", "Tp09", "F0Ac"]) { types[$0] } == ["Tp01", "Tg05"])
    }
    static let quickSpeedCheck = HelperServer.Timing(heatCheck: 0.05, exitDelay: 0.3, busyDelay: 0.1, speedCheck: 0.05, speedGrace: 0.3)
    @Test func aFanThatDoesNotTurnIsCancelled() throws {
        let rig = try Rig(timing: Self.quickSpeedCheck), c = Client(rig)
        _ = c.line(); rig.smc.frozenSpeed = true
        #expect(c.ask("set 0 2500") == "ok") // the SMC confirms the target
        #expect(c.line() == "cancelled fault yes fan 0 did not hold its speed")
        #expect(rig.automatic)
        // The old fault must not end the next speed.
        rig.smc.frozenSpeed = false
        #expect(c.ask("set 0 2500") == "ok")
        usleep(700_000)
        #expect(rig.mode(0) == .manual && rig.target(0) == 2500)
        #expect(rig.lines.filter { $0.contains("did not hold") }.count == 1)
    }
    @Test func theSameSpeedAgainDoesNotKeepAFanThatDoesNotTurn() throws {
        let rig = try Rig(timing: Self.quickSpeedCheck), c = Client(rig)
        _ = c.line(); rig.smc.frozenSpeed = true
        let start = Date()
        var answers: [String] = []
        // The same speed each 0.1 s, for longer than the time that a wrong fan can have.
        while Date().timeIntervalSince(start) < 1.5, !answers.contains(where: { $0.hasPrefix("cancelled") }) {
            answers.append(c.ask("set 0 2500") ?? "none"); usleep(100_000)
        }
        #expect(answers.contains("cancelled fault yes fan 0 did not hold its speed"))
    }
    @Test func aTargetThatAnotherProgramChangesIsCancelled() throws {
        let rig = try Rig(timing: Self.quickSpeedCheck), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500"); _ = c.ask("set 1 2500")
        try rig.smc.write("F1Tg", .rpm(4000))
        #expect(c.line() == "cancelled fault yes fan 1 did not hold its speed")
        #expect(rig.automatic)
    }
    @Test func aShortFaultOfAFanIsNotCancelled() throws {
        let rig = try Rig(timing: Self.quickSpeedCheck), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        try rig.smc.write("F0Tg", .rpm(4000)); usleep(120_000); try rig.smc.write("F0Tg", .rpm(2500))
        usleep(600_000)
        #expect(rig.mode(0) == .manual && !rig.lines.contains { $0.contains("did not hold") })
    }
    @Test func aFanOnAutomaticIsNotChecked() throws {
        let rig = try Rig(timing: Self.quickSpeedCheck), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500") // fan 1 stays on Automatic, with target 0
        usleep(600_000)
        #expect(rig.mode(0) == .manual && rig.mode(1) == .automatic && !rig.lines.contains { $0.contains("did not hold") })
    }
    @Test func failedWriteReturnsToAutomatic() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 1 2500")
        rig.smc.stuck = ["F0Tg"]
        #expect(c.ask("set 0 3000")?.hasPrefix("error") == true)
        #expect(rig.automatic)
    }
    @Test func failedAutomaticIsTriedAgainAndBlocksExit() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.smc.failing = ["F0md"]
        c.close(); usleep(600_000)
        #expect(rig.exits == 0)
        rig.smc.failing = []
        #expect(rig.eventually { rig.automatic })
        #expect(rig.eventually { rig.exits == 1 })
    }
    // MARK: Sleep

    @Test func sleepReturnsToAutomaticWithNoMessage() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); #expect(c.ask("set 0 2500") == "ok")
        #expect(rig.server.willSleep())
        #expect(rig.automatic)
        // The next line answers this command. A `cancelled` line would make the app forget the speed.
        #expect(c.ask("set 0 2500") == "error sleeping")
    }
    @Test func aSpeedWaitsForTheWake() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.server.willSleep()
        #expect(c.ask("set 0 3000") == "error sleeping")
        #expect(rig.automatic)
        #expect(c.ask("auto") == "ok")
        rig.server.didWake()
        #expect(c.ask("set 0 3000") == "ok")
        #expect(rig.target(0) == 3000)
    }
    @Test func sleepWithNoSpeedWritesNothing() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line()
        let before = rig.smc.writes.count
        #expect(rig.server.willSleep())
        #expect(rig.smc.writes.count == before)
    }
    @Test func sleepWaitsAtMostItsTime() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.smc.failing = ["F0md"]
        let start = Date()
        #expect(!rig.server.willSleep(tryFor: 0.3))
        #expect(Date().timeIntervalSince(start) < 0.6)
        rig.smc.failing = []
        #expect(rig.eventually { rig.automatic }) // the heat timer tries again
    }
    @Test func stopTriesAgainAfterAFault() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.smc.failing = ["F0md"]
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { rig.smc.failing = [] }
        #expect(rig.server.stop(tryFor: 2))
        #expect(rig.automatic)
    }
    @Test func stopReportsAFailure() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 1350")
        rig.smc.failing = ["F0md"]
        #expect(!rig.server.stop(tryFor: 0.3))
    }
    @Test func startRepairsAnUnknownMode() throws {
        let rig = try Rig { $0.keys["F0md"] = SMCValue(type: "ui8 ", bytes: [7]) }
        #expect(rig.automatic)
    }
    @Test func aBurstOfCommandsDoesNotDelayStop() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.smc.stuck = ["F0Tg"]
        c.send(String(repeating: "set 0 3000\n", count: 20)); usleep(50_000)
        let start = Date(); _ = rig.server.stop(tryFor: 1)
        #expect(Date().timeIntervalSince(start) < 0.6)
        #expect(rig.automatic)
    }
    @Test func immediateReconnectIsNotBusy() throws {
        let rig = try Rig()
        for _ in 0..<300 {
            let c = Client(rig)
            #expect(c.line() == "ready")
            c.close()
        }
    }
    @Test func stopReturnsToAutomatic() throws {
        let rig = try Rig(), c = Client(rig)
        _ = c.line(); _ = c.ask("set 0 2500")
        rig.server.stop()
        #expect(rig.automatic)
        #expect(c.line() == nil)
    }
}
