import Foundation

/// EPUB: a zip of XHTML. Looks inside the zip before any web view does, to tell a book from junk
/// and a book that can be read from one that's copy-protected.
struct EPUBFormat: BookFormat {
    let id = "epub"
    let name = "EPUB book"
    let extensions = ["epub"]
    let mimeTypes = ["application/epub+zip"]
    let utType = "org.idpf.epub-container"
    let handlerRank = HandlerRank.default
    let magic = [Magic(offset: 0, bytes: [0x50, 0x4b, 0x03, 0x04])]
    let storedExtension = "epub"
    let bundleEntry = "book.epub"
    let layout = BookLayout.reflowable

    /// Font obfuscation, which a reading system undoes with the book's own identifier. Everything
    /// else in `encryption.xml` is real encryption, and needs a licence the app doesn't have.
    static let obfuscationAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#RC",
    ]

    /// Files that only protected books carry: Adobe ADEPT, Readium LCP and Apple FairPlay.
    static let protectionFiles = [
        "META-INF/rights.xml", "META-INF/license.lcpl", "META-INF/sinf.xml",
    ]

    /// The most that's read of any entry here. A real encryption.xml is a few kilobytes.
    static let readLimit = 1 << 20

    /// Throws `.notAnEPUB` for a file that isn't a zip with a mimetype or a container.xml, and
    /// `.copyProtected` for one with a protection file, or one that encrypts anything but fonts'
    /// obfuscation. An `encryption.xml` that can't be read or parsed counts as protection too: there's
    /// no telling what it hides. A file that can't be read at all is `.unreadable`.
    func inspect(_ url: URL) throws(ImportError) {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw .unreadable }
        guard let archive = ZipArchive(url) else { throw .notAnEPUB }
        guard archive.contains("mimetype") || archive.contains("META-INF/container.xml") else {
            throw .notAnEPUB
        }
        if Self.protectionFiles.contains(where: archive.contains) { throw .copyProtected }
        if archive.contains("META-INF/encryption.xml") {
            guard let data = archive.data(for: "META-INF/encryption.xml", limit: Self.readLimit),
                  let methods = Self.encryptionMethods(in: data),
                  methods.isSubset(of: Self.obfuscationAlgorithms)
            else { throw .copyProtected }
        }
    }

    /// The algorithm of each EncryptionMethod, or nil if the file doesn't parse.
    static func encryptionMethods(in data: Data) -> Set<String>? {
        let collector = MethodCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.shouldProcessNamespaces = true
        return parser.parse() ? collector.algorithms : nil
    }

    private final class MethodCollector: NSObject, XMLParserDelegate {
        var algorithms: Set<String> = []

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            if name == "EncryptionMethod" { algorithms.insert(attributes["Algorithm"] ?? "") }
        }
    }
}
