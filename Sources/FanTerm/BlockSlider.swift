import AppKit
import FanCore

/// A slider made of block characters. It reports a speed while it moves, and commits on release.
final class BlockSlider: NSView {
    static let cells = 40
    var onMove: (Int) -> Void = { _ in }
    var onCommit: (Int) -> Void = { _ in }
    private(set) var isMoving = false

    private let limits: FanLimits
    private var value: Int?
    private var drawn = -1
    private let bright: [NSAttributedString.Key: Any] = [.font: Theme.font, .foregroundColor: Theme.green]
    private let dark: [NSAttributedString.Key: Any] = [.font: Theme.font, .foregroundColor: Theme.dim]

    init(limits: FanLimits, label: String) {
        self.limits = limits
        super.init(frame: .zero)
        focusRingType = .none  // draw() shows the focus in green
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(label)
        setAccessibilityMinValue(limits.min)
        setAccessibilityMaxValue(limits.max)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(Self.cells) * Theme.cell, height: Theme.line) }

    /// nil is Automatic: the bar is empty.
    func show(_ rpm: Int?) {
        guard !isMoving, rpm != value || drawn < 0 else { return }
        value = rpm
        update()
    }

    private var filled: Int {
        guard let value else { return 0 }
        let part = Double(limits.clamp(value) - limits.min) / Double(limits.max - limits.min)
        return max(1, Int((part * Double(Self.cells)).rounded()))
    }
    private func update() {
        if filled != drawn { drawn = filled; needsDisplay = true }
        setAccessibilityValue(value.map { "\($0) RPM" } ?? "Automatic")
    }

    override func draw(_ dirtyRect: NSRect) {
        (String(repeating: "█", count: filled) as NSString).draw(at: .zero, withAttributes: bright)
        (String(repeating: "░", count: Self.cells - filled) as NSString)
            .draw(at: NSPoint(x: CGFloat(filled) * Theme.cell, y: 0), withAttributes: dark)
        if window?.firstResponder === self {
            Theme.green.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
        }
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); isMoving = true; move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func mouseUp(with event: NSEvent) { move(event); commit() }
    private func move(_ event: NSEvent) {
        let part = min(max(convert(event.locationInWindow, from: nil).x / bounds.width, 0), 1)
        let raw = Double(limits.min) + Double(part) * Double(limits.max - limits.min)
        change(to: part == 0 ? limits.min : part == 1 ? limits.max : Int((raw / 50).rounded()) * 50)
    }
    private func change(to rpm: Int) {
        value = limits.clamp(rpm)
        update()
        onMove(value!)
    }
    private func commit() {
        isMoving = false
        if let value { onCommit(value) }
    }

    // MARK: Keyboard. Arrows move 50 RPM, Shift-arrows 500. The speed is sent when the key is released.

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    private func step(_ event: NSEvent) -> Int? {
        let size = event.modifierFlags.contains(.shift) ? 500 : 50
        switch event.keyCode {
        case 123, 125: return -size
        case 124, 126: return size
        default: return nil
        }
    }
    override func keyDown(with event: NSEvent) {
        guard let step = step(event) else { return super.keyDown(with: event) }
        isMoving = true
        change(to: (value ?? limits.min) + (value == nil ? 0 : step))
    }
    override func keyUp(with event: NSEvent) {
        guard isMoving, step(event) != nil else { return super.keyUp(with: event) }
        commit()
    }
    override func resignFirstResponder() -> Bool { if isMoving { commit() }; needsDisplay = true; return super.resignFirstResponder() }

    override func accessibilityPerformIncrement() -> Bool { change(to: (value ?? limits.min) + 100); commit(); return true }
    override func accessibilityPerformDecrement() -> Bool { change(to: (value ?? limits.min) - 100); commit(); return true }
}
