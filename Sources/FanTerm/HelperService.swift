import AppCore
import AppKit
import FanCore
import ServiceManagement

/// The root helper in the app bundle. macOS runs it only after an administrator allows it in System Settings.
/// macOS also refuses a helper file that was changed, and then asks for the permission again.
enum HelperService {
    private static let service = SMAppService.daemon(plistName: FanTermID.helper + ".plist")
    private static let buildKey = "helperBuild"
    private static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }

    static var isAllowed: Bool { service.status == .enabled }
    /// True at the first start and after an update.
    static var isNewBuild: Bool { UserDefaults.standard.string(forKey: buildKey) != build }
    /// macOS starts the helper before login, so the app must be in the Applications folder of the Mac.
    static func isInstalled(_ path: String) -> Bool { path.hasPrefix("/Applications/") }

    private static var setup: HelperSetup?

    /// Makes sure that the helper runs, and tells the user what to do if it does not. `done` gets true when it runs.
    static func prepare(done: @escaping (Bool) -> Void = { _ in }) {
        guard setup == nil else { return done(false) }
        let new = HelperSetup(service: service, log: { NSLog("FanTerm: helper: \($0)") }) { XPCTransport.helperAnswers(FanTermID.helper, $0) }
        setup = new
        new.run(renew: isNewBuild) { result in
            setup = nil
            if result != .failed { UserDefaults.standard.set(build, forKey: buildKey) }
            done(result == .ready)
            switch result {
            case .ready: break
            case .needsPermission: askForPermission()
            case .failed: reportFailure()
            }
        }
    }

    static func unregister(done: @escaping (Error?) -> Void) {
        guard [.enabled, .requiresApproval].contains(service.status) else { return done(nil) }
        service.unregister { error in DispatchQueue.main.async { done(error) } }
    }

    private static func reportFailure() {
        let alert = NSAlert()
        alert.messageText = "The FanTerm helper does not start"
        alert.informativeText = "macOS controls the fans. Quit FanTerm and open it again. If that does not help, restart the Mac."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private static func askForPermission() {
        let alert = NSAlert()
        alert.messageText = "Allow the FanTerm helper"
        alert.informativeText = """
        Only a root program can set the fan speed, so FanTerm has a small helper.

        In System Settings, under Login Items & Extensions, turn on FanTerm in the background list. Then choose a speed.
        """
        alert.addButton(withTitle: "Open System Settings"); alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
    }
}
