import AppKit
import CoreText

/// The choices in the Quote Picture sheet.
struct QuoteLook: Equatable {
    var theme: Theme
    var shape: QuoteShape
    /// Whether the highlight's colour is behind the words.
    var showsColor: Bool
    var font: BookFont
    /// The passage's size in units (QuotePicture), or nil for as large as fits.
    var size: CGFloat?
}

/// Draws a picture of a passage, at the shape's own size whatever the screen's scale.
@MainActor
enum QuoteRenderer {
    /// How strongly a highlight is drawn, as on the page.
    private static let washStrength: CGFloat = 0.3

    static func image(_ quote: Quote, look: QuoteLook) -> CGImage? {
        let size = look.shape.pixels
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        // Smoothing for a screen's subpixels leaves coloured edges in a picture.
        context.setShouldSmoothFonts(false)

        let colors = ReadingCSS.colors(look.theme)
        let unit = look.shape.unit
        let layout = QuotePicture.layout(quote, shape: look.shape, font: look.font, size: look.size)
        context.setFillColor(colors.page.cgColor)
        context.fill(CGRect(origin: .zero, size: size))

        func draw(
            _ text: String, _ part: QuotePicture.Part, size fontSize: CGFloat, ink: NSColor, top: CGFloat, height: CGFloat,
            wash: NSColor? = nil, isRightToLeft: Bool
        ) {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = isRightToLeft ? .rightToLeft : .leftToRight
            let font = QuotePicture.font(look.font, part, size: fontSize)
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style]))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let margin = QuotePicture.margin * unit
            let x = isRightToLeft ? size.width - margin - width : margin
            if let wash {
                // Whole pixels, so one line's wash meets the next's with no seam and no overlap.
                let (from, to) = (top.rounded(), (top + height).rounded())
                context.setFillColor(wash.withAlphaComponent(washStrength).cgColor)
                context.fill(CGRect(
                    x: (x - 3 * unit).rounded(), y: size.height - to, width: (width + 6 * unit).rounded(), height: to - from))
            }
            // The font's own height goes in the middle of the line's, as on a web page.
            let baseline = top + (height - (font.ascender - font.descender)) / 2 + font.ascender
            context.textPosition = CGPoint(x: x, y: size.height - baseline)
            CTLineDraw(line, context)
        }

        let wash = look.showsColor ? quote.color.map { NSColor(hex: $0.hex(look.theme)) } : nil
        let lineHeight = layout.passage.size * QuotePicture.lineHeight
        let isRightToLeft = isRightToLeft(quote.text)
        for (index, line) in layout.passage.lines.enumerated() {
            draw(
                line, .passage, size: layout.passage.size, ink: colors.ink, top: layout.passageTop + CGFloat(index) * lineHeight,
                height: lineHeight, wash: wash, isRightToLeft: isRightToLeft)
        }
        draw(
            layout.title, .title, size: QuotePicture.titleSize * unit, ink: colors.ink, top: layout.titleTop,
            height: QuotePicture.titleSize * QuotePicture.titleLineHeight * unit, isRightToLeft: false)
        if let author = layout.author {
            draw(
                author, .author, size: QuotePicture.authorSize * unit, ink: colors.soft, top: layout.authorTop,
                height: QuotePicture.authorSize * QuotePicture.authorLineHeight * unit, isRightToLeft: false)
        }
        return context.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// By the first letter, as a browser decides it. Hebrew, Arabic and the scripts beside them.
    private static func isRightToLeft(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first(where: \.properties.isAlphabetic) else { return false }
        return switch first.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: true
        default: false
        }
    }
}
