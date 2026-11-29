import Foundation
import UniformTypeIdentifiers

/// The formats Readme reads. `standard` is the app's; tests make their own to add formats.
struct BookFormats: Sendable {
    let all: [any BookFormat]

    init(_ all: [any BookFormat]) {
        self.all = all
    }

    static let standard = BookFormats([EPUBFormat(), PDFFormat()])

    /// The format of the file at `url`: by its first bytes, then by its extension. Nil when neither
    /// says, or for a file that can't be read and has no known extension.
    func detect(_ url: URL) -> (any BookFormat)? {
        let length = all.flatMap(\.magic).map(\.span).max() ?? 0
        if length > 0, let header = Self.header(of: url, length: length), !header.isEmpty,
           let found = all.first(where: { $0.sniff(header: header) }) {
            return found
        }
        let fileExtension = url.pathExtension.lowercased()
        guard !fileExtension.isEmpty else { return nil }
        return all.first { $0.extensions.contains(fileExtension) }
    }

    /// The format of a book kept in the library as `fileName` (`<id>.<storedExtension>`).
    func format(of fileName: String) -> (any BookFormat)? {
        let fileExtension = (fileName as NSString).pathExtension.lowercased()
        return all.first { $0.storedExtension == fileExtension }
    }

    func format(id: String) -> (any BookFormat)? {
        all.first { $0.id == id }
    }

    /// Every extension any format has, for drops and pickers.
    var extensions: [String] { all.flatMap(\.extensions) }

    /// What an open panel offers.
    var contentTypes: [UTType] {
        all.map { format in
            UTType(format.utType) ?? format.extensions.lazy.compactMap { UTType(filenameExtension: $0) }.first ?? .data
        }
    }

    private static func header(of url: URL, length: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: length)
    }
}

extension Book {
    /// The book's format, from the name it's kept under.
    var format: (any BookFormat)? { BookFormats.standard.format(of: fileName) }
}
