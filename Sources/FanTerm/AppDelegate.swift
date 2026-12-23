import AppCore
import AppKit
import FanCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let oldApp = "com.crystalidea.macsfancontrol"

    private var session: FanSession?
    private var menu: StatusMenu?
    private var window: TerminalWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.keyboardMenu()
        if !Self.isSimulation {
            guard HelperService.isInstalled(Bundle.main.bundlePath) else {
                return Self.refuse("Move FanTerm to Applications", "Drag FanTerm to the Applications folder, then open it there.")
            }
            guard MacSupport.current != .none else {
                return Self.refuse("This Mac is not supported", "FanTerm is for a MacBook Pro with an M4 or M5 chip. This is a \(MacSupport.product), \(MacSupport.chip). FanTerm changed nothing.")
            }
            guard MacSupport.current == .tested || Self.acceptsBeta() else { return NSApp.terminate(nil) }
        }
        do { session = try Self.makeSession() } catch {
            // The SMC keys are not as expected, for example after a macOS update. Write nothing.
            menu = StatusMenu(session: nil, problem: "\(error)" == "\(FanError.notSupported("no fans"))" ? "This Mac has no fan" : "Fan control not available", show: {})
            NSLog("FanTerm: \(error)")
            return
        }
        guard let session else { return }
        let simulation = Self.isSimulation
        menu = StatusMenu(session: session, problem: nil, helperIsAllowed: { simulation || HelperService.isAllowed }) { [weak self] in self?.showWindow() }
        session.onChange = { [weak self] in self?.window?.sessionChanged() }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // The sensors and the SMC need a short time after wake.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { session.afterWake() }
        }
        center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in session.powerOff() }

        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == Self.oldApp { self?.checkOldApp() }
            }
        }
        checkOldApp()

        // The app has no Dock icon, so the first start shows the window.
        if CommandLine.arguments.contains("--show") || (!simulation && HelperService.isNewBuild) { showWindow() }
        if simulation { return restore() }
        HelperService.prepare { [weak self] ready in if ready { self?.restore() } }
    }

    /// Two programs that write fan speeds cancel each other, so do not restore then.
    private func restore() { if !Self.oldAppRuns { session?.restore() } }

    private static var isSimulation: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--simulate")
        #else
        return false
        #endif
    }

    /// The model is not tested, so the user decides, one time.
    private static func acceptsBeta() -> Bool {
        let settings = Settings()
        if settings.acceptedModel == MacSupport.model { return true }
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "FanTerm is in beta on this Mac"
        alert.informativeText = """
        Nobody has tested FanTerm on this model (\(MacSupport.model), \(MacSupport.chip)). Wrong fan control can make a Mac too hot. There is no warranty.

        The first speed starts a check of the fans. The fans return to Automatic at \(Int(MacSupport.current.heatLimit)) °C. Watch your Mac while you use it.
        """
        alert.addButton(withTitle: "Quit"); alert.addButton(withTitle: "I Accept the Risk")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        settings.acceptedModel = MacSupport.model
        return true
    }

    private static func refuse(_ title: String, _ text: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = text
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) { session?.end() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return false }

    /// Kept current by notifications, because a question to macOS each second costs CPU time.
    private(set) static var oldAppRuns = false
    private func checkOldApp() {
        Self.oldAppRuns = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.oldApp).isEmpty
        window?.sessionChanged()
    }

    private func showWindow() {
        guard let session else { return }
        if window == nil { window = TerminalWindowController(session: session) }
        window?.show()
    }

    private static func makeSession() throws -> FanSession {
        #if DEBUG
        if isSimulation { return try Simulation.makeSession() }
        #endif
        let fans = try FanController(port: try SMC())
        let client = HelperClient(replyTimeout: fans.hasSwitch ? 60 : 25) { XPCTransport(name: FanTermID.helper) }
        return FanSession(fans: fans, client: client, settings: Settings(),
                          betaModel: MacSupport.current == .beta ? MacSupport.model : nil,
                          adaptiveCooling: MacSupport.supportsAdaptiveCooling)
    }

    /// Not visible for a toolbar app, but it gives the window its standard keys.
    private static func keyboardMenu() -> NSMenu {
        func menu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
            let item = NSMenuItem(), sub = NSMenu(title: title)
            for (name, action, key) in items { sub.addItem(withTitle: name, action: action, keyEquivalent: key) }
            item.submenu = sub
            return item
        }
        let main = NSMenu()
        main.addItem(menu("FanTerm", [("Quit FanTerm", #selector(NSApplication.terminate(_:)), "q")]))
        main.addItem(menu("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                                   ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                                   ("Select All", #selector(NSText.selectAll(_:)), "a")]))
        main.addItem(menu("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"),
                                     ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")]))
        return main
    }
}
