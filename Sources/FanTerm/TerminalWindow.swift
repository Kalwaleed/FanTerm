import AppCore
import AppKit
import FanCore

/// The terminal window. It reads the fans each second, and only while it is visible.
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    private let session: FanSession
    private var rows: [FanRow] = []
    private let status = Theme.label("", Theme.dim)
    private var link: TextButton!, automatic: TextButton!, full: TextButton!
    private var timer: Timer?

    init(session: FanSession) {
        self.session = session
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = session.isBeta ? "FanTerm BETA" : "FanTerm"
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        window.delegate = self
        build()
        window.setFrameAutosaveName("FanTerm")
        if !window.setFrameUsingName("FanTerm") { window.center() }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        rows = session.fans.limits.indices.map { fan in
            FanRow(fan: fan, limits: session.fans.limits[fan]) { [session] in session.set(fan: fan, to: $0) }
        }
        link = TextButton("LINK FANS", label: "Link fans") { [weak self] in
            guard let self else { return }
            guard !session.mustLink else { return NSSound.beep() }
            session.settings.linked.toggle(); refresh()
        }
        automatic = TextButton("AUTOMATIC", label: "All fans automatic") { [session] in session.apply(session.speeds.map { _ in nil }) }
        full = TextButton("FULL BLAST", label: "All fans full blast") { [session] in session.apply(session.fullBlast) }
        if session.mustLink { link.toolTip = "On this Mac, the fans always go together" }
        let buttons = NSStackView(views: [link, automatic, full]); buttons.spacing = Theme.cell * 2
        let rule = { Theme.label(String(repeating: "─", count: FanRow.columns), Theme.dim) }
        let stack = NSStackView(views: rows + [rule(), buttons, status])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 20, bottom: 16, right: 20)
        status.widthAnchor.constraint(equalToConstant: CGFloat(FanRow.columns) * Theme.cell).isActive = true
        status.maximumNumberOfLines = 2; status.lineBreakMode = .byWordWrapping
        status.cell?.wraps = true
        window?.contentView = stack
        window?.setContentSize(stack.fittingSize)
        window?.initialFirstResponder = rows.first?.slider
    }

    func show() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// The session changed. A hidden window has nothing to draw.
    func sessionChanged() { if window?.isVisible == true { refresh() } }

    /// Reads the fans and changes only the text that is different.
    private func refresh() {
        let states = session.states, returning = session.isReturning
        for (fan, row) in rows.enumerated() {
            row.show(states[fan], wanted: session.speeds[fan], returning: returning, adaptive: session.adaptiveCooling)
        }
        link.show(on: session.isLinked)
        automatic.show(on: session.speeds.allSatisfy { $0 == nil })
        full.show(on: session.speeds == session.fullBlast)
        let warning = session.notice ?? (AppDelegate.oldAppRuns ? "Macs Fan Control is also running. Quit it first" : nil)
        if !returning { returningSince = nil } else if returningSince == nil { returningSince = Date() }
        var text = "> ready"
        if session.adaptiveCooling && session.speeds.contains(where: { $0 != nil }) {
            text = session.speeds == session.fullBlast ? "> Full blast requested on both fans" :
                "> Last Auto target and heat can raise your RPM"
        }
        if session.isWaitingForRelease { text = "> macOS is releasing the fans, up to 40 s" }
        if returning { text = "> returning the fans to macOS" }
        if let warning { text = "! \(warning)" }
        // More important than another warning: nobody controls the fans.
        let stuck = returningSince.map { Date().timeIntervalSince($0) > 60 } ?? false
        if stuck { text = "! macOS did not take the fans again. Restart this Mac" }
        let isWarning = warning != nil || stuck
        if status.stringValue != text {
            status.stringValue = text
            status.textColor = isWarning ? Theme.amber : Theme.dim
            if isWarning {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    /// Follow the helper's changing target while adaptive control is active.
    private func tick() {
        ticks += 1
        let adaptive = session.adaptiveCooling && session.speeds.contains { $0 != nil }
        if ticks % (adaptive ? 2 : 5) == 0 || returningSince != nil { return refresh() }
        for (fan, row) in rows.enumerated() { row.show(rpm: session.fans.rpm(fan)) }
    }
    private var ticks = 0
    private var returningSince: Date?

    // MARK: The timer runs only while the window is visible: not closed, not minimized, not covered.

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true {
            guard timer == nil else { return }
            refresh()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate(); timer = nil
        }
    }
}

/// The block for one fan.
final class FanRow: NSStackView, NSTextFieldDelegate {
    /// The width of the window in characters: the slider, a space and the number box.
    static let columns = BlockSlider.cells + 2 + 12

    let slider: BlockSlider
    private let rpm: LiveText, state: LiveText
    private let box = NSTextField()
    private let limits: FanLimits
    private let commit: (Int?) -> Void
    private var wanted: Int?

    init(fan: Int, limits: FanLimits, commit: @escaping (Int?) -> Void) {
        self.limits = limits; self.commit = commit
        slider = BlockSlider(limits: limits, label: "Fan \(fan) speed")
        rpm = LiveText(columns: 14, color: Theme.green, font: Theme.bold, label: "Fan \(fan) current speed")
        state = LiveText(columns: 28, color: Theme.dim, font: Theme.font, label: "Fan \(fan) state")
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 6

        let name = Theme.label("FAN \(fan)", Theme.green, Theme.bold)
        name.widthAnchor.constraint(equalToConstant: 10 * Theme.cell).isActive = true
        let head = NSStackView(views: [name, rpm, state]); head.spacing = 0

        box.font = Theme.font; box.textColor = Theme.green; box.backgroundColor = Theme.background
        box.isBordered = false; box.drawsBackground = true; box.alignment = .right
        box.wantsLayer = true; box.layer?.borderWidth = 1; box.layer?.borderColor = Theme.dim.cgColor
        let right = NSMutableParagraphStyle(); right.alignment = .right
        box.placeholderAttributedString = NSAttributedString(string: "auto", attributes: [
            .font: Theme.font, .foregroundColor: Theme.dim, .paragraphStyle: right])
        box.setAccessibilityLabel("Fan \(fan) speed in RPM")
        box.toolTip = "\(limits.min) to \(limits.max)"
        box.delegate = self
        box.target = self; box.action = #selector(entered)
        (box.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        box.widthAnchor.constraint(equalToConstant: 8 * Theme.cell).isActive = true
        let unit = Theme.label("RPM", Theme.dim)
        let control = NSStackView(views: [slider, box, unit]); control.spacing = Theme.cell

        let low = "\(limits.min)", high = "\(limits.max)"
        let scale = Theme.label(low + String(repeating: " ", count: BlockSlider.cells - low.count - high.count) + high, Theme.dim)
        scale.setAccessibilityElement(false)
        for view in [head, control, scale] { addArrangedSubview(view) }

        slider.onMove = { [weak self] in self?.box.stringValue = "\($0)" }
        slider.onCommit = { [weak self] in self?.commit($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Rounded to 10 RPM, because a steady fan moves by a few RPM all the time.
    func show(rpm now: Int?) { rpm.show(now.map { "\(($0 + 5) / 10 * 10) RPM" } ?? "---- RPM") }

    func show(_ now: FanState?, wanted: Int?, returning: Bool = false, adaptive: Bool = false) {
        show(rpm: now?.rpm)
        let text: String
        switch now?.mode {
        case .manual:
            if adaptive, let wanted {
                text = "REQUEST \(wanted)  TARGET \(now!.target)"
            } else { text = "MANUAL > \(now!.target)" }
        case .automatic: text = wanted != nil ? "SETTING…" : returning ? "RETURNING…" : "AUTOMATIC"
        case nil: text = "NOT READABLE"
        }
        state.show(text)
        slider.show(wanted)
        let changed = wanted != self.wanted
        self.wanted = wanted
        if changed || box.currentEditor() == nil, !slider.isMoving { set(box, wanted.map(String.init) ?? "") }
    }
    private func set(_ field: NSTextField, _ text: String) { if field.stringValue != text { field.stringValue = text } }

    /// Return in the number box. The limits apply. An empty box is Automatic.
    @objc private func entered() {
        let text = box.stringValue.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return commit(nil) }
        guard text.count <= 9, text.utf8.allSatisfy({ (48...57).contains($0) }), let typed = Int(text) else {
            NSSound.beep()
            box.stringValue = wanted.map(String.init) ?? ""
            return
        }
        box.stringValue = "\(limits.clamp(typed))"
        commit(limits.clamp(typed))
    }
    /// Escape or a click in another place cancels the text.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard (notification.userInfo?["NSTextMovement"] as? Int) != NSTextMovement.return.rawValue else { return }
        box.stringValue = wanted.map(String.init) ?? ""
    }
}
