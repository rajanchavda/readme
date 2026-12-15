import Foundation

/// What the reader offers for the open book's format, as its web adapter says (`bookInfo()`
/// `capabilities`, matching `formats.json`). Controls go by these, never by the format's name.
struct BookCapabilities: Codable, Equatable, Sendable {
    var search: Bool
    var highlights: Bool
    var textSettings: Bool
    var zoom: Bool
    var timeLeft: Bool
    var spreads: Bool

    /// A book of flowing text, such as an EPUB: everything Readme has always offered. Also what's
    /// assumed before a book has said.
    static let reflowable = BookCapabilities(
        search: true, highlights: true, textSettings: true, zoom: false, timeLeft: true, spreads: true)

    /// Whether the text size commands zoom the pages instead, as for a PDF, whose text has no size
    /// of its own to change.
    var zoomsInsteadOfText: Bool { zoom && !textSettings }

    /// Whether `command` makes sense for the book. Commands about the book as a whole, such as the
    /// contents or the marker, always do.
    func allows(_ command: ReaderCommand) -> Bool {
        switch command {
        case .biggerText, .smallerText: textSettings || zoom
        case .fitPage, .fitWidth: zoom
        case .find: search
        case .toggleHighlights: highlights
        default: true
        }
    }
}
