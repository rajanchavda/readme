import Foundation

/// A book's title and author as the reader typed them.
struct EditedDetails: Equatable {
    var title: String
    var author: String?

    /// Without spaces at either end. Nil when there's no title; an empty author is no author.
    init?(title: String, author: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        self.title = title
        self.author = author.isEmpty ? nil : author
    }
}
