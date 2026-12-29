import Darwin
import FanSim
import Foundation
import Testing
@testable import AppCore
@testable import FanCore
@testable import HelperCore

/// Saved settings that disappear after the test.
final class Saved {
    let name = "fanterm-test-\(UUID().uuidString)"
    deinit {
        UserDefaults.standard.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        unlink(NSHomeDirectory() + "/Library/Preferences/\(name).plist")
    }
}

@MainActor final class App {
    let rig: Rig, session: FanSession, saved: Saved
    init(_ rig: Rig, _ saved: Saved = Saved(), path: String? = nil, linked: Bool = false, beta: String? = nil) throws {
        self.rig = rig
        self.saved = saved
        let settings = Settings(defaults: UserDefaults(suiteName: saved.name)!); settings.linked = linked
        session = FanSession(fans: try FanController(port: rig.smc),
                             client: HelperClient(path: path ?? rig.path, readyTimeout: 1, replyTimeout: 2), settings: settings, betaModel: beta, adaptiveCooling: rig.adaptiveCooling)
        session.checkTime = 0.6; session.checkStep = 0.05
    }
    func eventually(_ check: () -> Bool) async -> Bool {
        for _ in 0..<400 { if check() { return true }; try? await Task.sleep(nanoseconds: 5_000_000) }
        return check()
    }
}

@MainActor @Suite(.serialized) struct Session {
    @Test func manualRequestSurvivesAnAutomaticFloorAndBoost() async throws {
        let rig = try Rig(adaptiveCooling: true) { $0.keys["F0Tg"] = .rpm(3700) }
        let app = try App(rig)
        app.session.set(fan: 0, to: 2700)
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2700, nil] })
        #expect(rig.target(0) == 3700)
        rig.pressure = .moderate
        rig.server.pressureChanged()
        #expect(await app.eventually { rig.target(0) == 6250 })
        #expect(app.session.speeds == [2700, nil] && app.session.notice == nil)
        #expect(app.session.settings.lastSpeeds == [2700, nil])
        app.session.apply([nil, nil])
        #expect(await app.eventually { rig.automatic })
    }

    @Test func fullBlastHoldsBothMaximaUntilPressureIsAboveHeavy() async throws {
        let rig = try Rig(adaptiveCooling: true), app = try App(rig)
        rig.pressure = .moderate
        app.session.apply(app.session.fullBlast)
        #expect(await app.eventually { app.session.settings.lastSpeeds == [6250, 6750] })
        #expect(rig.target(0) == 6250 && rig.target(1) == 6750)
        rig.pressure = .heavy
        rig.server.pressureChanged()
        try await Task.sleep(nanoseconds: 180_000_000)
        #expect(rig.target(0) == 6250 && rig.target(1) == 6750)
        #expect(app.session.speeds == [6250, 6750] && app.session.notice == nil)
        rig.pressure = .trapping
        rig.server.pressureChanged()
        #expect(await app.eventually { rig.automatic && app.session.speeds == [nil, nil] })
        #expect(app.session.settings.lastSpeeds == [nil, nil])
    }

    @Test func setSavesTheConfirmedSpeed() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.set(fan: 0, to: 2500)
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, nil] })
        #expect(rig.target(0) == 2500 && rig.mode(1) == .automatic)
    }
    @Test func linkedFansAndClamp() async throws {
        let rig = try Rig(), app = try App(rig, linked: true)
        app.session.set(fan: 0, to: 99999)
        #expect(app.session.speeds == [6250, 6750])
        #expect(await app.eventually { rig.target(0) == 6250 && rig.target(1) == 6750 })
        app.session.set(fan: 1, to: 100)
        #expect(await app.eventually { rig.target(0) == 1350 && rig.target(1) == 1350 })
    }
    @Test func fastChangesEndAtTheLast() async throws {
        let rig = try Rig(), app = try App(rig)
        for rpm in stride(from: 2000, through: 4000, by: 100) { app.session.set(fan: 0, to: rpm) }
        #expect(await app.eventually { app.session.settings.lastSpeeds == [4000, nil] })
        #expect(rig.target(0) == 4000)
    }
    @Test func oneFanToAutomaticKeepsTheOther() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 3000])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 3000] })
        app.session.set(fan: 0, to: nil)
        #expect(await app.eventually { app.session.settings.lastSpeeds == [nil, 3000] })
        #expect(rig.mode(0) == .automatic && rig.target(1) == 3000 && rig.mode(1) == .manual)
    }
    @Test func automaticClosesTheHelper() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500]); app.session.apply([nil, nil])
        #expect(await app.eventually { rig.automatic && rig.exits == 1 })
        #expect(app.session.notice == nil)
    }
    @Test func automaticRepairsTheSpeedOfAnotherProgram() async throws {
        let rig = try Rig(), app = try App(rig)
        try rig.smc.write("F0Tg", .rpm(3000)); try rig.smc.write("F0md", .mode(.manual))
        app.session.apply([2500, nil])
        #expect(await app.eventually { rig.target(0) == 2500 })
        try rig.smc.write("F1Tg", .rpm(3000)); try rig.smc.write("F1md", .mode(.manual))
        app.session.apply([nil, nil])
        #expect(await app.eventually { rig.automatic })
    }
    @Test func quitReturnsToAutomaticAndStartRestores() async throws {
        let rig = try Rig(), suite = Saved(), first = try App(rig, suite)
        first.session.apply([2500, 2600])
        #expect(await first.eventually { first.session.settings.lastSpeeds == [2500, 2600] })
        first.session.end()
        #expect(await first.eventually { rig.automatic })
        let second = try App(rig, suite)
        second.session.restore()
        #expect(await second.eventually { rig.target(0) == 2500 && rig.target(1) == 2600 })
    }
    @Test func overheatForgetsTheSpeed() async throws {
        let rig = try Rig(), suite = Saved(), app = try App(rig, suite)
        app.session.apply([1350, 1350])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [1350, 1350] })
        rig.core = 107; rig.quick = 107
        #expect(await app.eventually { app.session.notice?.contains("107 C") == true })
        #expect(rig.automatic && app.session.speeds == [nil, nil])
        #expect(app.session.settings.lastSpeeds == [nil, nil])
        rig.core = 50; rig.quick = 50
        app.session.afterWake(); try App(rig, suite).session.restore()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(rig.automatic)
    }
    @Test func setWhileHotForgetsTheSpeed() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.settings.lastSpeeds = [1350, nil]
        rig.core = 107; rig.quick = 107
        app.session.restore()
        #expect(await app.eventually { app.session.settings.lastSpeeds == [nil, nil] })
        // The speed is saved at once, the message comes a moment later on the main thread.
        #expect(await app.eventually { app.session.notice?.hasPrefix("Too hot (107 C)") == true })
    }
    @Test func lostHelperShowsAutomaticAndDoesNotSendAgain() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        rig.server.stop()
        #expect(await app.eventually { app.session.notice == ClientError.lost.description })
        #expect(app.session.speeds == [nil, nil])
        app.session.afterWake()
        #expect(rig.automatic)
        #expect(app.session.settings.lastSpeeds == [2500, 2500]) // for the next start
    }
    @Test func shutdownKeepsTheLastSpeed() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        app.session.powerOff(); rig.server.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(app.session.settings.lastSpeeds == [2500, 2500] && app.session.notice == nil)
    }
    @Test func wakeSendsAgainOnlyIfCleared() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        let writes = rig.smc.writes.count
        app.session.afterWake(); try await Task.sleep(nanoseconds: 100_000_000)
        #expect(rig.smc.writes.count == writes)
        try rig.smc.write("F0md", .mode(.automatic))
        app.session.afterWake()
        #expect(await app.eventually { rig.mode(0) == .manual && rig.target(0) == 2500 })
    }
    @Test func overheatDuringACommandDoesNotLockTheApp() async throws {
        for _ in 0..<10 {
            let rig = try Rig(), app = try App(rig)
            app.session.apply([2500, 2500])
            #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
            rig.core = 107; rig.quick = 107
            app.session.apply([1350, 1350])
            #expect(await app.eventually { app.session.notice != nil })
            try await Task.sleep(nanoseconds: 60_000_000)
            #expect(app.session.settings.lastSpeeds == [nil, nil])
            rig.core = 50; rig.quick = 50
            app.session.apply([3000, 3000])
            #expect(await app.eventually { rig.target(0) == 3000 && rig.target(1) == 3000 })
        }
    }
    @Test func cancelledShutdownKeepsControl() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([1350, 1350])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [1350, 1350] })
        app.session.powerOff()
        app.session.apply([nil, nil])
        #expect(await app.eventually { rig.automatic })
        app.session.apply([2500, 2500])
        #expect(await app.eventually { rig.target(1) == 2500 })
        rig.server.stop()
        #expect(await app.eventually { app.session.notice != nil }) // the fault is shown again
    }
    @Test func sameSpeedRepairsAChangeByAnotherProgram() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        try rig.smc.write("F0md", .mode(.automatic)); try rig.smc.write("F1md", .mode(.automatic))
        app.session.set(fan: 0, to: 2500)
        #expect(await app.eventually { rig.target(0) == 2500 && rig.target(1) == 2500 })
    }
    @Test func noticeIsTrueWhenAutomaticFailed() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([1350, nil])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [1350, nil] })
        rig.smc.failing = ["F0md"]; rig.core = 107; rig.quick = 107
        #expect(await app.eventually { app.session.notice?.contains("not confirmed") == true })
        rig.smc.failing = []
        #expect(await app.eventually { rig.automatic })
    }
    @Test func overheatIsSavedWhenTheMainThreadHangs() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([1350, 1350])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [1350, 1350] })
        rig.core = 107; rig.quick = 107
        usleep(400_000) // blocks the main thread
        app.session.end()
        #expect(app.session.settings.lastSpeeds == [nil, nil])
    }
    @Test func sensorFaultKeepsTheSavedSpeed() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        rig.core = nil; rig.quick = nil
        #expect(await app.eventually { app.session.notice?.contains("temperature not readable") == true })
        #expect(rig.automatic && app.session.settings.lastSpeeds == [2500, 2500])
    }
    // MARK: Beta and M4

    @Test func theFirstSpeedOnABetaModelChecksTheFans() async throws {
        let rig = try Rig(smc: .m4()), app = try App(rig, beta: "Mac16,1")
        app.session.set(fan: 0, to: 2500)
        #expect(app.session.notice?.hasPrefix("Checking") == true)
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] }) // linked on an M4
        #expect(app.session.settings.checkedModel == "Mac16,1" && app.session.notice == nil)
        #expect(rig.target(0) == 2500 && rig.target(1) == 2500)
        let writes = rig.smc.writes.count
        app.session.set(fan: 0, to: 3000)
        #expect(await app.eventually { app.session.settings.lastSpeeds == [3000, 3000] })
        #expect(!rig.smc.writes[writes...].contains("Ftst")) // no second check
    }
    @Test func aFanThatDoesNotFollowFailsTheCheck() async throws {
        let smc = SimulatedSMC(); smc.frozenSpeed = true
        let rig = try Rig(smc: smc), app = try App(rig, beta: "Mac17,1")
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.notice?.hasPrefix("Fan check failed") == true })
        #expect(rig.automatic && app.session.settings.checkedModel == nil && app.session.speeds == [nil, nil])
    }
    @Test func automaticDuringTheCheckStaysAutomatic() async throws {
        let rig = try Rig(), app = try App(rig, beta: "Mac17,1")
        app.session.apply([2500, 2500]); app.session.apply([nil, nil])
        #expect(await app.eventually { app.session.settings.checkedModel != nil && rig.automatic })
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(rig.automatic && app.session.speeds == [nil, nil])
    }
    @Test func m4AutomaticDoesNotWaitForTheRelease() async throws {
        let rig = try Rig(smc: .m4(releaseDelay: 0.8)), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { rig.switchIsOn })
        #expect(app.session.isWaitingForRelease)
        app.session.apply([nil, nil])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(rig.automatic && app.session.notice == nil && !app.session.isWaitingForRelease)
        app.session.apply([3000, 3000]) // the next speed works
        #expect(await app.eventually { rig.target(0) == 3000 && rig.target(1) == 3000 })
    }
    @Test func m4CheckPassesWhileMacOSTurnsTheFans() async throws {
        // The failure of build 4 on Mac16,5: the fans kept turning in mode 0, and the check waited for mode 3.
        let rig = try Rig(smc: .m4(stopDelay: 60)) { $0.turnAtMinimum() }, app = try App(rig, beta: "Mac16,5")
        #expect(app.session.fans.isAutomatic && !app.session.isReturning)
        app.session.apply([3000, 3000])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [3000, 3000] })
        #expect(app.session.settings.checkedModel == "Mac16,5" && app.session.notice == nil)
        app.session.apply([nil, nil])
        #expect(await app.eventually { app.session.fans.isAutomatic && !app.session.isReturning })
        #expect(app.session.fans.raw == "modes 0 0, switch 0")
    }
    @Test func m4SwitchThatStaysOnIsNotAutomatic() async throws {
        let rig = try Rig(smc: .m4()), app = try App(rig)
        #expect(!app.session.isReturning && app.session.fans.isAutomatic)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        #expect(!app.session.isReturning)
        rig.smc.failing = ["Ftst"]
        app.session.apply([nil, nil])
        #expect(await app.eventually { app.session.isReturning })
        #expect(!app.session.fans.isAutomatic)
        rig.smc.failing = []
        #expect(await app.eventually { app.session.fans.isAutomatic && !app.session.isReturning })
    }
    @Test func m4NeverHoldsOnlyOneFan() async throws {
        let rig = try Rig(smc: .m4()), app = try App(rig)
        app.session.apply([2500, nil])
        #expect(await app.eventually { rig.target(0) == 2500 && rig.target(1) == 2500 })
        app.session.set(fan: 0, to: nil)
        #expect(await app.eventually { rig.automatic })
    }

    // MARK: Sleep

    @Test func sleepKeepsTheSpeedAndWakeRestoresIt() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        rig.server.willSleep()
        #expect(rig.automatic)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(app.session.speeds == [2500, 2500] && app.session.notice == nil)
        rig.server.didWake()
        app.session.afterWake()
        #expect(await app.eventually { rig.target(0) == 2500 && rig.target(1) == 2500 && rig.mode(0) == .manual })
        #expect(app.session.settings.lastSpeeds == [2500, 2500])
    }
    @Test func aSpeedChangeJustBeforeSleepIsKeptForTheWake() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        rig.server.willSleep()
        app.session.apply([3000, 3000])
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(rig.automatic)
        #expect(app.session.speeds == [3000, 3000] && app.session.notice == nil)
        rig.server.didWake()
        app.session.afterWake()
        #expect(await app.eventually { rig.target(0) == 3000 && rig.target(1) == 3000 })
    }
    @Test func wakeTriesAgainWhenTheHelperIsStillAsleep() async throws {
        let rig = try Rig(), app = try App(rig)
        app.session.wakeRetryDelay = 0.2
        app.session.apply([2500, 2500])
        #expect(await app.eventually { app.session.settings.lastSpeeds == [2500, 2500] })
        rig.server.willSleep()
        app.session.afterWake() // the app wakes first
        try? await Task.sleep(nanoseconds: 100_000_000)
        rig.server.didWake()
        #expect(await app.eventually { rig.target(0) == 2500 && rig.mode(0) == .manual })
        #expect(app.session.notice == nil)
    }
    @Test func noHelperAndBusyHelper() async throws {
        let rig = try Rig(), none = try App(rig, path: "/tmp/fanterm-none.sock")
        none.session.apply([2500, nil])
        #expect(await none.eventually { none.session.notice == ClientError.notInstalled.description })
        #expect(none.session.speeds == [nil, nil])
        let a = Client(rig); _ = a.line()
        let b = try App(rig); b.session.apply([2500, nil])
        #expect(await b.eventually { b.session.notice == ClientError.busy.description })
        a.close()
    }
}
