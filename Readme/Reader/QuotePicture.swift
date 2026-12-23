import AppKit

/// A passage to make a picture of, and the book it's from.
struct Quote: Equatable {
    var text: String
    var title: String
    var author: String?
    /// The highlight's colour, or nil for words that aren't highlighted.
    var color: HighlightColor?

    init(passage: String, title: String, author: String?, color: HighlightColor?) {
        text = Self.tidy(passage)
        self.title = Self.tidy(title)
        let author = Self.tidy(author ?? "")
        self.author = author.isEmpty ? nil : author
        self.color = color
    }

    /// Line breaks and runs of spaces become one space.
    private static func tidy(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum QuoteShape: CaseIterable {
    case square, tall, wide

    var name: String {
        switch self {
        case .square: "Square"
        case .tall: "Tall"
        case .wide: "Wide"
        }
    }

    var pixels: CGSize {
        switch self {
        case .square: CGSize(width: 1080, height: 1080)
        case .tall: CGSize(width: 1080, height: 1350)
        case .wide: CGSize(width: 1920, height: 1080)
        }
    }

    /// The width of the picture in the mockup, which every other measure goes by.
    private var units: CGFloat {
        switch self {
        case .square: 440
        case .tall: 384
        case .wide: 512
        }
    }

    /// One unit, in pixels.
    var unit: CGFloat { pixels.width / units }

    var sizeLine: String { "\(Int(pixels.width)) × \(Int(pixels.height)) pixels" }
}

/// Where everything goes on a picture of a passage. The same rules as on Windows (QuotePicture.cs).
@MainActor
enum QuotePicture {
    enum Part { case passage, title, author }

    /// In pixels, from the picture's top left. The lines are drawn from `margin`, or from as far in from
    /// the right for right-to-left text.
    struct Layout: Equatable {
        var passage: GeneratedCover.Lines
        var passageTop: CGFloat
        var title: String
        var titleTop: CGFloat
        var author: String?
        var authorTop: CGFloat
        /// The passage was too long, and ends in "…".
        var isCut: Bool
    }

    // In units.
    static let margin: CGFloat = 38
    static let titleSize: CGFloat = 17
    static let authorSize: CGFloat = 15
    static let titleLineHeight: CGFloat = 1.25
    static let authorLineHeight: CGFloat = 1.3
    /// As large as a passage is set by itself.
    private static let automatic: CGFloat = 36
    static let smallest: CGFloat = 14
    /// As large as the slider goes.
    static let most: CGFloat = 72
    private static let gap: CGFloat = 16
    /// The passage's, as a share of its size.
    static let lineHeight: CGFloat = 1.42
    /// More characters than any shape holds at the smallest size.
    private static let characters = 3_000

    /// The passage is set at `size`, in units, or as near under it as fits. With none it's as large as
    /// fits, within reason.
    static func layout(_ quote: Quote, shape: QuoteShape, font: BookFont, size: CGFloat? = nil) -> Layout {
        let unit = shape.unit
        let inner = shape.pixels.width - 2 * margin * unit
        let bottom = shape.pixels.height - margin * unit
        let authorTop = bottom - (quote.author == nil ? 0 : authorSize * authorLineHeight * unit)
        let titleTop = authorTop - titleSize * titleLineHeight * unit
        let top = margin * unit
        let room = titleTop - gap * unit - top

        let start = min(max(size ?? automatic, smallest), most)
        var passage = GeneratedCover.fit(
            String(quote.text.prefix(characters)), width: inner, height: room, start: start * unit, smallest: smallest * unit,
            lineHeight: lineHeight, isProse: true, font: { self.font(font, .passage, size: $0) })
        let isCut = letters(passage.lines.joined()) != letters(quote.text)
        if isCut, let last = passage.lines.last, !last.hasSuffix("…") {
            passage.lines[passage.lines.count - 1] = last + "…"
        }
        let height = CGFloat(passage.lines.count) * passage.size * lineHeight
        return Layout(
            passage: passage, passageTop: top + (room - height) / 2,
            title: line(quote.title, width: inner, size: titleSize * unit) { self.font(font, .title, size: $0) },
            titleTop: titleTop,
            author: quote.author.map {
                line($0, width: inner, size: authorSize * unit) { self.font(font, .author, size: $0) }
            },
            authorTop: authorTop, isCut: isCut)
    }

    /// The largest size, in units, that the whole passage fits at.
    static func largest(_ quote: Quote, shape: QuoteShape, font: BookFont) -> CGFloat {
        layout(quote, shape: shape, font: font, size: most).passage.size / shape.unit
    }

    /// The text on one line, ending in an ellipsis if it's too wide.
    private static func line(_ text: String, width: CGFloat, size: CGFloat, font: (CGFloat) -> NSFont) -> String {
        GeneratedCover.fit(
            text, width: width, height: size, start: size, smallest: size, lineHeight: 1, isProse: true, font: font
        ).lines[0]
    }

    private static func letters(_ text: String) -> String {
        text.filter { $0 != " " }
    }

    static func font(_ font: BookFont, _ part: Part, size: CGFloat) -> NSFont {
        BundledFonts.register()
        let name: String? = switch (font, part) {
        case (.ebGaramond, .passage): "EBGaramond-Regular"
        case (.ebGaramond, .title): "EBGaramond-SemiBold"
        case (.ebGaramond, .author): "EBGaramond-Italic"
        case (.literata, .passage): "Literata-Regular"
        case (.literata, .title): "Literata-SemiBold"
        case (.literata, .author): "Literata-Italic"
        case (.newYork, _): nil
        }
        if let name, let font = NSFont(name: name, size: size) { return font }
        let system = NSFont.systemFont(ofSize: size, weight: part == .title ? .semibold : .regular)
        var descriptor = system.fontDescriptor.withDesign(.serif) ?? system.fontDescriptor
        if part == .author { descriptor = descriptor.withSymbolicTraits(.italic) }
        return NSFont(descriptor: descriptor, size: size) ?? system
    }

    /// "<title> quote.png", without what a file name can't have on either platform.
    nonisolated static func fileName(for title: String) -> String {
        // Not `.controlCharacters`, which has the joiners inside emoji and Persian words in it too.
        let spaced = String(String.UnicodeScalarView(title.unicodeScalars.map {
            $0.properties.generalCategory == .control || "/\\:*?\"<>|".unicodeScalars.contains($0) ? " " : $0
        }))
        var name = spaced.split(separator: " ").joined(separator: " ")
        name = String(name.drop { $0 == "." || $0 == " " })
        // Well short of the 260 characters Windows' share menu takes for a whole path.
        while name.utf8.count > 120 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Quote.png" : "\(name) quote.png"
    }
}
