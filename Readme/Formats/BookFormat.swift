import Foundation

/// How a format's files are told by their first bytes: `bytes` starting at `offset`, or anywhere up
/// to `within` bytes after it. See `docs/formats.md`.
struct Magic: Equatable, Sendable {
    var offset: Int
    var within: Int = 0
    var bytes: [UInt8]

    init(offset: Int, within: Int = 0, bytes: [UInt8]) {
        self.offset = offset
        self.within = within
        self.bytes = bytes
    }

    /// How much of the file has to be read to tell.
    var span: Int { offset + within + bytes.count }

    func matches(_ header: Data) -> Bool {
        guard !bytes.isEmpty else { return false }
        let header = [UInt8](header)
        for start in offset...(offset + within) {
            guard start + bytes.count <= header.count else { return false }
            if header[start..<(start + bytes.count)].elementsEqual(bytes) { return true }
        }
        return false
    }
}

/// Whether Readme offers to open a type by default, or is only listed in Open With.
enum HandlerRank: String, Sendable {
    case `default`
    case alternate
}

/// Text that flows into pages, or pages of a set size.
enum BookLayout: String, Sendable {
    case reflowable
    case fixed
}

/// One kind of book file, as the native side knows it: how to recognise it, what to refuse before a
/// web view sees it, and how it's kept. Each value matches its entry in `Readme/Formats/formats.json`,
/// which `FormatManifestTests` checks. Opening and reading are the web adapter's
/// (`Readme/Web/formats/<id>.js`).
protocol BookFormat: Sendable {
    var id: String { get }
    var name: String { get }
    var extensions: [String] { get }
    var mimeTypes: [String] { get }
    var utType: String { get }
    var handlerRank: HandlerRank { get }
    var magic: [Magic] { get }
    /// The library keeps the book as `<id>.<storedExtension>`.
    var storedExtension: String { get }
    /// The book's name in its folder in a `.readmelibrary` file.
    var bundleEntry: String { get }
    var layout: BookLayout { get }
    /// A web adapter for a format whose adapter isn't in the app's `Web/formats/`, as a JavaScript
    /// expression for the adapter object (see `docs/formats.md`). Nil for the app's own formats.
    var webAdapter: String? { get }

    /// Whether the file's first bytes are this format's.
    func sniff(header: Data) -> Bool
    /// Throws an `ImportError` for a file of this format that can't be imported: junk, copy-protected
    /// or unreadable. Untyped here, as typed throws through `any BookFormat` lost the error's value.
    func inspect(_ url: URL) throws
    /// The title to list the book by, from what the book says (nil if nothing) and its file name.
    func cleanTitle(_ title: String?, fileName: String) -> String
}

extension BookFormat {
    var webAdapter: String? { nil }

    func sniff(header: Data) -> Bool {
        magic.contains { $0.matches(header) }
    }

    func cleanTitle(_ title: String?, fileName: String) -> String {
        title ?? fileName
    }
}
