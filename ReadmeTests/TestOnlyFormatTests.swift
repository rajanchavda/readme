import AppKit
import Foundation
import Testing
@testable import Readme

/// A format that exists only here: a file starting `RDTEST1` and a newline, then a title line and a
/// paragraph a line. Everything it needs is in this file — its manifest entry, its native adapter and
/// its web adapter — which shows that a format is one adapter plus one registry entry.
private enum TestOnly {
    static let manifestEntry = """
        {
          "id": "rdtest",
          "name": "Readme test book",
          "extensions": ["rdtest"],
          "mimeTypes": ["application/x-readme-test"],
          "utType": "com.rajanchavda.readme.test-book",
          "handlerRank": "alternate",
          "magic": [{ "offset": 0, "bytes": "52445445535431" }],
          "storedExtension": "rdtest",
          "bundleEntry": "book.rdtest",
          "layout": "reflowable",
          "capabilities": {
            "search": false, "highlights": false, "textSettings": true,
            "zoom": false, "timeLeft": false, "spreads": true
          }
        }
        """

    struct Format: BookFormat {
        let id = "rdtest"
        let name = "Readme test book"
        let extensions = ["rdtest"]
        let mimeTypes = ["application/x-readme-test"]
        let utType = "com.rajanchavda.readme.test-book"
        let handlerRank = HandlerRank.alternate
        let magic = [Magic(offset: 0, bytes: Array("RDTEST1".utf8))]
        let storedExtension = "rdtest"
        let bundleEntry = "book.rdtest"
        let layout = BookLayout.reflowable

        func inspect(_ url: URL) throws {
            guard let data = FileManager.default.contents(atPath: url.path) else { throw ImportError.unreadable }
            guard sniff(header: data) else { throw ImportError.notAnEPUB }
        }

        var webAdapter: String? { TestOnly.webAdapter }
    }

    /// The web adapter: the book foliate is given is one section of paragraphs.
    static let webAdapter = """
        ({
            id: 'rdtest', layout: 'reflowable', extension: 'rdtest', mimeType: 'application/x-readme-test',
            capabilities: { search: false, highlights: false, textSettings: true, zoom: false, timeLeft: false, spreads: true },
            headerSize: 7,
            sniff: bytes => String.fromCharCode(...bytes.slice(0, 7)) === 'RDTEST1',
            open: async file => {
                const [title, ...lines] = (await file.text()).split('\\n').slice(1).filter(Boolean)
                const escape = text => text.replace(/[&<>]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' })[c])
                const html = '<!doctype html><html><head><title>' + escape(title) + '</title></head><body>'
                    + lines.map(line => '<p>' + escape(line) + '</p>').join('') + '</body></html>'
                const url = URL.createObjectURL(new Blob([html], { type: 'text/html' }))
                const section = {
                    id: 'text', linear: 'yes', size: html.length, load: () => url, unload: () => {},
                    createDocument: async () => new DOMParser().parseFromString(html, 'text/html'),
                }
                const book = {
                    metadata: { title, author: 'Test Author' }, dir: 'ltr', sections: [section],
                    toc: [{ label: title, href: 'text' }],
                    resolveHref: () => ({ index: 0, anchor: () => null }),
                    splitTOCHref: href => [href, null], getTOCFragment: doc => doc.body,
                    getCover: async () => null,
                }
                return {
                    book,
                    fraction: detail => Math.min(1, Math.max(0, detail.fraction ?? 0)),
                    chapterMinutesLeft: () => 0,
                    page: detail => Math.trunc(detail?.location?.current ?? 0) + 1,
                    pageCount: detail => detail?.location?.total ?? 1,
                    selectionFraction: () => 0,
                    tocFraction: async () => 0,
                    search: async () => ({ matches: [], isCapped: false }),
                }
            },
        })
        """

    static func book(in folder: URL) throws -> URL {
        let paragraphs = (1...40).map { "Paragraph \($0) of the test-only book, long enough to fill a line or two." }
        let text = (["RDTEST1", "A Test-Only Book"] + paragraphs).joined(separator: "\n")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("test-only.rdtest")
        try Data(text.utf8).write(to: url)
        return url
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct TestOnlyFormatTests {
    let folder: URL
    let store: LibraryStore
    let formats = BookFormats([EPUBFormat(), TestOnly.Format()])

    init() throws {
        folder = try libraryFolder()
        store = LibraryStore(directory: folder)
    }

    private func clean() { try? FileManager.default.removeItem(at: folder) }

    @Test func itsAdapterMatchesItsManifestEntry() throws {
        let entry = try JSONDecoder().decode(FormatEntry.self, from: Data(TestOnly.manifestEntry.utf8))
        #expect(entry.differences(from: TestOnly.Format()) == [])
    }

    @Test func itImportsAndOpens() async throws {
        defer { clean() }
        let original = try TestOnly.book(in: folder.appendingPathComponent("incoming", isDirectory: true))
        let book = try await BookImporter(store: store, formats: formats).importBook(from: original)
        #expect(book.title == "A Test-Only Book")
        #expect(book.author == "Test Author")
        #expect(book.fileName == book.id + ".rdtest")
        #expect(formats.format(of: book.fileName)?.id == "rdtest")
        #expect(store.books == [book])

        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = BookWebView(frame: frame, formats: formats)
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        let location = try await view.open(store.fileURL(for: book), at: nil)
        #expect(location.page == 1)
        #expect(location.isAtStart)
        let entry = try JSONDecoder().decode(FormatEntry.self, from: Data(TestOnly.manifestEntry.utf8))
        let info = try #require(await view.info())
        #expect(info.format == "rdtest")
        #expect(info.capabilities == entry.capabilities)
        let next = try #require(await view.next())
        #expect(next.page > 1)
    }

    /// The app's own registry doesn't know it, so it's refused as before.
    @Test func theAppAloneRefusesIt() async throws {
        defer { clean() }
        let original = try TestOnly.book(in: folder.appendingPathComponent("incoming", isDirectory: true))
        await #expect(throws: ImportError.notAnEPUB) {
            try await BookImporter(store: store).importBook(from: original)
        }
    }
}
