import AppKit

/// The small bar that floats by the words the reader selected: a dot for each colour, and one click
/// marks them in it. Over a highlight already there its own colour is ringed, another changes it, and
/// there's a Remove. Either way there's Quote Picture. It lives in the window, never in the page, so the curl's snapshots don't catch
/// it. Its colours are the theme's ink, as in the sidebars.
final class HighlightBar: NSVisualEffectView {
    enum Mode: Equatable {
        case add
        /// Over a highlight in this colour.
        case edit(HighlightColor)
    }

    enum Action: Equatable {
        case color(HighlightColor)
        /// A picture of the words, to share.
        case quote
        case remove
    }

    static func size(_ mode: Mode) -> NSSize {
        switch mode {
        case .add: NSSize(width: 258, height: 30)
        case .edit: NSSize(width: 330, height: 30)
        }
    }

    /// The gap between the bar and the words.
    static let gap: CGFloat = 8
    /// Between the bar's end and the first dot's target.
    private static let inset: CGFloat = 8

    var onPress: ((Action) -> Void)?
    private(set) var mode = Mode.add
    let dots = HighlightColor.allCases.map { ColorDot(color: $0) }
    let quoteButton = NSButton()
    private let divider = NSBox()
    private let removeDivider = NSBox()
    private let removeButton = NSButton()

    override init(frame: NSRect) {
        super.init(frame: NSRect(origin: .zero, size: Self.size(.add)))
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Self.size(.add).height / 2
        layer?.masksToBounds = true
        for (place, dot) in dots.enumerated() {
            dot.setFrameOrigin(NSPoint(x: Self.inset + CGFloat(place) * ColorDot.size.width, y: 0))
            dot.target = self
            dot.action = #selector(dotPressed)
            addSubview(dot)
        }
        let end = Self.inset + CGFloat(dots.count) * ColorDot.size.width
        divider.boxType = .separator
        divider.frame = NSRect(x: end + 5, y: 7, width: 1, height: 16)
        addSubview(divider)
        quoteButton.title = "Quote Picture…"
        quoteButton.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        quoteButton.imagePosition = .imageLeading
        quoteButton.imageHugsTitle = true
        quoteButton.toolTip = "Make a picture of these words to share"
        quoteButton.action = #selector(quotePressed)
        quoteButton.frame = NSRect(x: end + 6, y: 0, width: Self.size(.add).width - end - 10, height: 30)
        let quoteEnd = quoteButton.frame.maxX
        removeDivider.boxType = .separator
        removeDivider.frame = NSRect(x: quoteEnd + 1, y: 7, width: 1, height: 16)
        addSubview(removeDivider)
        removeButton.title = "Remove"
        removeButton.action = #selector(removePressed)
        removeButton.frame = NSRect(
            x: quoteEnd + 2, y: 0, width: Self.size(.edit(.yellow)).width - quoteEnd - 6, height: 30)
        for button in [quoteButton, removeButton] {
            button.isBordered = false
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.target = self
            addSubview(button)
        }
        show(.add)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("HighlightBar is created in code")
    }

    func show(_ mode: Mode) {
        self.mode = mode
        for dot in dots { dot.isRinged = mode == .edit(dot.color) }
        removeDivider.isHidden = mode == .add
        removeButton.isHidden = mode == .add
    }

    func setTheme(_ theme: Theme) {
        appearance = NSAppearance(named: theme == .night ? .darkAqua : .aqua)
        for button in [quoteButton, removeButton] { button.contentTintColor = ReadingCSS.colors(theme).ink }
        for dot in dots { dot.setTheme(theme) }
    }

    /// Where the bar goes for words at `target`, in the coordinates of the view it's in, which is
    /// `bounds` and has its origin at the bottom left: centred above them, or below if there's no
    /// room, and kept inside.
    static func frame(for target: CGRect, in bounds: CGRect, mode: Mode) -> CGRect {
        let inset: CGFloat = 8
        let size = size(mode)
        var x = target.midX - size.width / 2
        x = min(max(x, bounds.minX + inset), bounds.maxX - size.width - inset)
        var y = target.maxY + gap
        // The title bar's strip at the top isn't somewhere to float.
        if y + size.height > bounds.maxY - 36 { y = target.minY - gap - size.height }
        y = min(max(y, bounds.minY + inset), bounds.maxY - size.height - inset)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The colour a key picks while the bar shows: 1 to 4, in the dots' order.
    /// Shift is let through, as an AZERTY keyboard needs it for a digit.
    static func color(forKey key: String, modifiers: NSEvent.ModifierFlags) -> HighlightColor? {
        guard modifiers.isDisjoint(with: KeyShortcut.relevantModifiers.subtracting(.shift)),
              let place = ["1", "2", "3", "4"].firstIndex(of: key) else { return nil }
        return HighlightColor.allCases[place]
    }

    @objc private func dotPressed(_ dot: ColorDot) { onPress?(.color(dot.color)) }
    @objc private func quotePressed() { onPress?(.quote) }
    @objc private func removePressed() { onPress?(.remove) }

    /// For tests.
    func press(_ action: Action) { onPress?(action) }
    var isRemoveShown: Bool { !removeButton.isHidden }
}
