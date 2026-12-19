import AppKit

/// Green phosphor. No blink, glow, scanline or animation.
enum Theme {
    static let background = NSColor(srgbRed: 0.02, green: 0.05, blue: 0.03, alpha: 1)
    static let green = NSColor(srgbRed: 0.25, green: 1.0, blue: 0.45, alpha: 1)
    static let dim = NSColor(srgbRed: 0.14, green: 0.62, blue: 0.28, alpha: 1)
    static let amber = NSColor(srgbRed: 1.0, green: 0.72, blue: 0.2, alpha: 1)
    static let size: CGFloat = 13
    static let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    static let bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
    /// The width of one character.
    static let cell = ("0" as NSString).size(withAttributes: [.font: font]).width
    static let line: CGFloat = 20

    static func label(_ text: String = "", _ color: NSColor = green, _ font: NSFont = font) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font; label.textColor = color; label.lineBreakMode = .byTruncatingTail
        return label
    }
}

/// One line of changing text with a fixed width. A label would start a window layout for each change.
final class LiveText: NSView {
    private let columns: Int
    private let attributes: [NSAttributedString.Key: Any]
    private(set) var text = ""

    init(columns: Int, color: NSColor, font: NSFont, label: String) {
        self.columns = columns
        attributes = [.font: font, .foregroundColor: color]
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(columns) * Theme.cell, height: Theme.line) }

    func show(_ new: String) {
        guard new != text else { return }
        text = new
        setAccessibilityValue(new)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) { (text as NSString).draw(at: NSPoint(x: 0, y: 2), withAttributes: attributes) }
}

/// A text button: `[ AUTOMATIC ]`.
final class TextButton: NSButton {
    private let body: () -> Void
    private let name: String

    init(_ name: String, label: String, _ body: @escaping () -> Void) {
        self.body = body; self.name = name
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        target = self; action = #selector(press)
        setAccessibilityLabel(label)
        show(on: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// A button for the current state is bright and has a mark.
    func show(on: Bool) {
        let text = on ? "[*\(name) ]" : "[ \(name) ]"
        guard attributedTitle.string != text else { return }
        attributedTitle = NSAttributedString(string: text, attributes: [.font: on ? Theme.bold : Theme.font, .foregroundColor: Theme.green])
        setAccessibilityValue(on ? "on" : "off")
    }
    @objc private func press() { body() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
