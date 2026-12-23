import AppCore
import AppKit

/// The toolbar icon and its menu. The menu reads the fans one time, when it opens.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let session: FanSession?
    private let problem: String?
    private let helperIsAllowed: () -> Bool
    private let show: () -> Void

    init(session: FanSession?, problem: String?, helperIsAllowed: @escaping () -> Bool = { true }, show: @escaping () -> Void) {
        self.session = session; self.problem = problem; self.helperIsAllowed = helperIsAllowed; self.show = show
        super.init()
        let image = NSImage(systemSymbolName: "fanblades", accessibilityDescription: "FanTerm")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "FanTerm"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let session else {
            menu.addItem(label(problem ?? ""))
            menu.addItem(.separator())
            menu.addItem(quit())
            return
        }
        menu.addItem(action("Show FanTerm") { [show] in show() })
        if session.isBeta { menu.addItem(label("Beta: not tested on this Mac model")) }
        if !helperIsAllowed() {
            menu.addItem(action("⚠︎ Allow the helper…") { HelperService.prepare() })
        }
        let notices = [session.notice, AppDelegate.oldAppRuns ? "Macs Fan Control is also running. Quit it first" : nil].compactMap { $0 }
        if !notices.isEmpty {
            menu.addItem(.separator())
            notices.forEach { menu.addItem(label("⚠︎ \($0)")) }
        }

        menu.addItem(.separator())
        menu.addItem(label("Available fans:"))
        let states = session.states, returning = session.isReturning
        for fan in session.fans.limits.indices {
            let state = states[fan]
            let request = session.adaptiveCooling ? session.speeds[fan] : nil
            let text: String
            switch state?.mode {
            case .manual:
                if let request {
                    text = "Requested \(request), target \(state!.target) RPM"
                } else { text = "Constant value of \(state!.target)" }
            case .automatic: text = returning ? "Returning to Automatic" : "Automatic"
            case nil: text = "Not readable"
            }
            let entry = NSMenuItem(title: "Fan \(fan) - \(text)", action: nil, keyEquivalent: "")
            entry.submenu = fanMenu(session, fan, current: state?.mode == .manual ? (request ?? state?.target) : nil)
            menu.addItem(entry)
        }

        menu.addItem(.separator())
        menu.addItem(label("Fan presets:"))
        let off = session.speeds.allSatisfy { $0 == nil }
        menu.addItem(action("Automatic", on: off) { session.apply(session.speeds.map { _ in nil }) })
        menu.addItem(action("Full blast", on: session.speeds == session.fullBlast) { session.apply(session.fullBlast) })
        let custom = NSMenuItem(title: "Custom", action: nil, keyEquivalent: "")
        custom.submenu = presetMenu(session)
        menu.addItem(custom)

        menu.addItem(.separator())
        menu.addItem(action("Start at Login", on: LoginItem.isOn) {
            do { try LoginItem.set(!LoginItem.isOn) } catch { NSAlert(error: error).runModal() }
        })
        menu.addItem(action("Remove FanTerm…") { Removal.ask(session) })
        menu.addItem(.separator())
        menu.addItem(quit())
    }

    private func fanMenu(_ session: FanSession, _ fan: Int, current: Int?) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        let limits = session.fans.limits[fan]
        menu.addItem(action("Automatic", on: current == nil) { session.set(fan: fan, to: nil) })
        menu.addItem(.separator())
        var speeds = [limits.min] + stride(from: 2000, to: limits.max, by: 500) + [limits.max]
        if let current, !speeds.contains(current) { speeds = (speeds + [current]).sorted() }
        for rpm in speeds { menu.addItem(action("\(rpm) RPM", on: rpm == current) { session.set(fan: fan, to: rpm) }) }
        menu.addItem(.separator())
        menu.addItem(action("Other speed…") { [show] in show() })
        if session.isLinked { menu.addItem(label("Fans are linked")) }
        return menu
    }

    private func presetMenu(_ session: FanSession) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        let presets = session.settings.presets
        for preset in presets { menu.addItem(action(preset.name, on: preset.speeds == session.speeds) { session.apply(preset.speeds) }) }
        if !presets.isEmpty { menu.addItem(.separator()) }
        let save = action("Save current…") { [weak self] in self?.savePreset(session) }
        save.isEnabled = session.speeds.contains { $0 != nil }
        menu.addItem(save)
        if !presets.isEmpty {
            let remove = NSMenuItem(title: "Remove", action: nil, keyEquivalent: ""), sub = NSMenu()
            for preset in presets { sub.addItem(action(preset.name) { session.settings.presets.removeAll { $0.name == preset.name } }) }
            remove.submenu = sub
            menu.addItem(remove)
        }
        return menu
    }

    private func savePreset(_ session: FanSession) {
        let speeds = session.speeds
        let alert = NSAlert()
        alert.messageText = "Save the current speeds"
        alert.informativeText = speeds.enumerated().map { "Fan \($0): \($1.map { "\($0) RPM" } ?? "Automatic")" }.joined(separator: "\n")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = speeds.compactMap { $0 }.first.map(String.init) ?? ""
        field.setAccessibilityLabel("Preset name")
        alert.accessoryView = field
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty else { return }
        session.settings.presets = session.settings.presets.filter { $0.name != name } + [Preset(name: name, speeds: speeds)]
    }

    // MARK: Items

    private func label(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""); item.isEnabled = false; return item
    }
    private func quit() -> NSMenuItem {
        let item = NSMenuItem(title: "Quit FanTerm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.target = NSApp
        return item
    }
    private func action(_ title: String, on: Bool = false, _ body: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self; item.state = on ? .on : .off; item.representedObject = body
        return item
    }
    @objc private func choose(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }
}
