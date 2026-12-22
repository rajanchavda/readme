import AppKit

/// A round button in one of the highlight colours, ringed when it's the one in use. The highlight
/// bar and the Highlights sidebar's filter are rows of them.
final class ColorDot: NSButton {
    static let size = NSSize(width: 26, height: 30)
    private static let diameter: CGFloat = 14

    let color: HighlightColor
    private var theme = Theme.paper

    var isRinged = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isRinged)
        }
    }

    init(color: HighlightColor) {
        self.color = color
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        title = ""
        isBordered = false
        toolTip = color.title
        setAccessibilityLabel(color.title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ColorDot is created in code")
    }

    func setTheme(_ theme: Theme) {
        self.theme = theme
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSRect(
            x: bounds.midX - Self.diameter / 2, y: bounds.midY - Self.diameter / 2,
            width: Self.diameter, height: Self.diameter)
        NSColor(hex: color.hex(theme)).setFill()
        NSBezierPath(ovalIn: dot).fill()
        guard isRinged else { return }
        ReadingCSS.colors(theme).ink.setStroke()
        let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -2.75, dy: -2.75))
        ring.lineWidth = 1.5
        ring.stroke()
    }
}

extension NSColor {
    /// From "#rrggbb".
    convenience init(hex: String) {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
