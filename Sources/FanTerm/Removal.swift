import AppCore
import AppKit
import FanCore

/// Remove FanTerm: the fans go to Automatic first, then the helper, the login item, the settings and the app go.
enum Removal {
    static func ask(_ session: FanSession) {
        let alert = NSAlert()
        alert.messageText = "Remove FanTerm?"
        alert.informativeText = "The fans return to Automatic. Then FanTerm removes its helper and settings, and moves itself to the Trash."
        alert.addButton(withTitle: "Remove"); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        session.end()
        waitForAutomatic(session, tries: 200) // 40 s, because the helper tries again after a fault
    }

    private static func waitForAutomatic(_ session: FanSession, tries: Int) {
        if session.fans.isAutomatic { return remove() }
        guard tries > 0 else {
            return stop("Automatic is not confirmed for every fan, so nothing is removed. Quit other fan programs, open FanTerm and try again.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitForAutomatic(session, tries: tries - 1) }
    }

    private static func remove() {
        HelperService.unregister { error in
            if let error { return stop("macOS did not remove the helper: \(error.localizedDescription)") }
            if LoginItem.isOn { try? LoginItem.set(false) }
            NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, error in
                DispatchQueue.main.async {
                    if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
                    if error != nil { return stop("The helper is removed. Move FanTerm from Applications to the Trash.") }
                    NSApp.terminate(nil)
                }
            }
        }
    }

    /// The session has ended, so the app cannot continue.
    private static func stop(_ text: String) {
        let alert = NSAlert(); alert.messageText = "Remove FanTerm"; alert.informativeText = text
        alert.runModal()
        NSApp.terminate(nil)
    }
}
