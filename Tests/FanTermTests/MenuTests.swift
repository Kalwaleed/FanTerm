import AppKit
import FanSim
import Testing
@testable import AppCore
@testable import FanCore
@testable import FanTerm

@MainActor @Suite(.serialized) struct Menu {
    let smc = SimulatedSMC()
    let session: FanSession
    init() throws {
        let name = "local.fanterm.menu-test"
        UserDefaults.standard.removePersistentDomain(forName: name)
        session = FanSession(fans: try FanController(port: smc, settle: 0.02), client: HelperClient(path: "/tmp/fanterm-none.sock"),
                             settings: Settings(defaults: UserDefaults(suiteName: name)!))
    }
    func open(_ status: StatusMenu) -> NSMenu { let m = NSMenu(); status.menuNeedsUpdate(m); return m }
    func titles(_ m: NSMenu?) -> [String] { m?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? [] }

    @Test func adaptiveMenuChecksRequestAndShowsActualTarget() throws {
        let adaptive = FanSession(fans: session.fans, client: HelperClient(path: "/tmp/fanterm-none.sock"),
                                  settings: session.settings, adaptiveCooling: true)
        adaptive.apply([2500, nil])
        try smc.write("F0Tg", .rpm(5000))
        try smc.write("F0md", .mode(.manual))
        let menu = open(StatusMenu(session: adaptive, problem: nil, show: {}))
        let item = menu.items[3]
        #expect(item.title == "Fan 0 - Requested 2500, target 5000 RPM")
        #expect(item.submenu?.items.first { $0.state == .on }?.title == "2500 RPM")
    }

    @Test func shapeMatchesTheOldMenu() throws {
        let status = StatusMenu(session: session, problem: nil, show: {})
        try smc.write("F1Tg", .rpm(2500)); try smc.write("F1md", .mode(.manual))
        let menu = open(status)
        #expect(titles(menu) == ["Show FanTerm", "-", "Available fans:", "Fan 0 - Automatic", "Fan 1 - Constant value of 2500", "-",
                                 "Fan presets:", "Automatic", "Full blast", "Custom", "-", "Start at Login", "Remove FanTerm…", "-", "Quit FanTerm"])
        #expect(titles(menu.items[4].submenu) == ["Automatic", "-", "1350 RPM", "2000 RPM", "2500 RPM", "3000 RPM", "3500 RPM", "4000 RPM",
                                                  "4500 RPM", "5000 RPM", "5500 RPM", "6000 RPM", "6500 RPM", "6750 RPM", "-",
                                                  "Other speed…", "Fans are linked"])
        #expect(menu.items[4].submenu?.items.first { $0.state == .on }?.title == "2500 RPM")
    }
    @Test func presetsAreListedAndRemoved() {
        session.settings.presets = [Preset(name: "Quiet", speeds: [2000, nil]), Preset(name: "2500", speeds: [2500, 2500])]
        let status = StatusMenu(session: session, problem: nil, show: {})
        let custom = open(status).items.first { $0.title == "Custom" }?.submenu
        #expect(titles(custom) == ["Quiet", "2500", "-", "Save current…", "Remove"])
        let remove = custom!.items.last!.submenu!
        remove.performActionForItem(at: 0)
        #expect(session.settings.presets.map(\.name) == ["2500"])
        #expect(session.settings.presets[0].speeds == [2500, 2500])
    }
    @Test func itemsSendTheSpeeds() {
        let status = StatusMenu(session: session, problem: nil, show: {})
        let menu = open(status)
        menu.performActionForItem(at: titles(menu).firstIndex(of: "Full blast")!)
        #expect(session.speeds == [6250, 6750])
        session.settings.linked = false
        open(status).items[3].submenu!.performActionForItem(at: 3)
        #expect(session.speeds == [2000, 6750])
    }
    @Test func theMenuAsksForThePermission() {
        let menu = open(StatusMenu(session: session, problem: nil, helperIsAllowed: { false }, show: {}))
        #expect(titles(menu).prefix(2) == ["Show FanTerm", "⚠︎ Allow the helper…"])
    }
    @Test func onlyTheApplicationsFolderIsPermitted() {
        #expect(HelperService.isInstalled("/Applications/FanTerm.app"))
        for path in ["/Volumes/FanTerm/FanTerm.app", "/Users/a/Applications/FanTerm.app", "/Users/a/Downloads/FanTerm.app",
                     "/private/var/folders/x/AppTranslocation/y/d/FanTerm.app"] { #expect(!HelperService.isInstalled(path)) }
    }
    @Test func removalNeedsEveryFanOnAutomatic() throws {
        #expect(session.fans.isAutomatic)
        try smc.write("F1Tg", .rpm(2500)); try smc.write("F1md", .mode(.manual))
        #expect(!session.fans.isAutomatic)
        let m4 = SimulatedSMC.m4(), fans = try FanController(port: m4)
        #expect(fans.isAutomatic)
        try m4.write("Ftst", SMCValue(type: "ui8 ", bytes: [1])) // the modes are right, but macOS does not control the fans
        #expect(!fans.isAutomatic)
    }
    @Test func problemMenuHasOnlyQuit() {
        #expect(titles(open(StatusMenu(session: nil, problem: "Fan control not available", show: {}))) == ["Fan control not available", "-", "Quit FanTerm"])
    }
}
