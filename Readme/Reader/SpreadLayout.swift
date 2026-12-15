import Foundation

/// How wide the page's columns are and how many fit. The bridge lays the columns out at the width
/// asked for and shares what's left of the page out as equal margins, inside and out (bridge.js
/// `spread`). Two pages are shown only where foliate's own layout would have fitted them, which keeps
/// every margin at least about 5% of the book's width, well clear of the spine's shadow.
enum SpreadLayout {
    /// foliate's own #container, the view less a 3.5% gutter on each side.
    static let containerShare = 0.93
    /// foliate's own column gap, as a share of the view (`--_gap: 7%`).
    static let gapShare = 0.07

    /// Width a character takes in a rendered line, as a share of the font size. Calibrated on the
    /// test book in the web view, so it covers spaces and the slack justified, hyphenated lines
    /// leave (`LineLengthTests` checks it). `ui-serif` is New York on macOS.
    static func characterWidth(_ font: BookFont) -> Double {
        switch font {
        case .ebGaramond: 0.365
        case .literata: 0.458
        case .newYork: 0.448
        }
    }

    /// The width a column should have for `lineWidth` characters a line at this size.
    static func columnWidth(fontSize: Double, font: BookFont, lineWidth: LineWidth) -> Double {
        lineWidth.characters * characterWidth(font) * fontSize
    }

    /// The width of a column when `columns` share a view this wide: foliate's container takes its
    /// share of the view, and the gaps between columns come out of that. Its gap is a share of the
    /// container, `gapShare / containerShare` of it, and the outer gutters are the rest.
    static func availableColumnWidth(windowWidth: Double, columns: Int) -> Double {
        let container = windowWidth * containerShare
        let gap = container * gapShare / containerShare
        return container / Double(columns) - gap
    }

    /// One or two pages across. Two only if each column could hold a full line of `lineWidth`
    /// characters at this size, and never when the book area is taller than wide, where
    /// foliate shows one column whatever is asked. A `windowHeight` of 0 means the height isn't known.
    static func columns(
        windowWidth: Double, fontSize: Double, lineWidth: LineWidth, windowHeight: Double = 0,
        font: BookFont = .ebGaramond
    ) -> Int {
        if windowHeight > windowWidth { return 1 }
        let wanted = columnWidth(fontSize: fontSize, font: font, lineWidth: lineWidth)
        return availableColumnWidth(windowWidth: windowWidth, columns: 2) >= wanted ? 2 : 1
    }

    /// How tall a page of fixed pages must still be, as a share of the book's height, for two to
    /// be shown side by side: two pages each shrunk below this are harder to read than one.
    static let pdfSpreadHeightShare = 0.6

    /// One or two fixed pages (a PDF's) across a book area `width` by `height`, for pages `pageAspect`
    /// (width over height) in shape. Two when two pages fitted side by side, each shown whole, are
    /// each at least `pdfSpreadHeightShare` of the height: so a landscape window shows two portrait
    /// pages and a portrait one shows one.
    static func pdfColumns(width: Double, height: Double, pageAspect: Double) -> Int {
        guard width > 0, height > 0, pageAspect > 0 else { return 1 }
        let shownHeight = min(height, width / (2 * pageAspect))
        return shownHeight >= pdfSpreadHeightShare * height ? 2 : 1
    }
}
