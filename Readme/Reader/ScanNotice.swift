import Foundation

/// What the reader says about a book with no text to search or highlight, such as a PDF of scanned
/// pages: once for each book while the app runs, as it opens, rather than every time it's opened.
@MainActor
enum ScanNotice {
    static let text = "This PDF is scanned pages, so it has no text to search or highlight."
    private static var said: Set<String> = []

    /// Whether to say it now, for the book known by `key`, as it opens. Only a book that says it has
    /// no text, and only the first time.
    static func shouldSay(hasText: Bool?, key: String) -> Bool {
        guard hasText == false else { return false }
        return said.insert(key).inserted
    }
}
