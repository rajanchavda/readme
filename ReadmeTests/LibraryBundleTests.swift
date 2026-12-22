import Foundation
import Testing
@testable import Readme

/// A place `fraction` of the way through a book, for the export and import tests.
func bundlePlace(_ fraction: Double, chapter: String? = "Chapter 1") -> ReaderLocation {
    ReaderLocation(
        cfi: "epubcfi(/6/4!/4/2/1:0)", fraction: fraction, chapterTitle: chapter, chapterMinutesLeft: 3,
        isAtStart: false, isAtEnd: false, page: 12, pageCount: 40)
}

/// A date that survives an ISO 8601 round trip.
func bundleDate(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

@Suite struct LibraryBundleTests {
    let folder: URL
    let url: URL

    init() throws {
        folder = try libraryFolder()
        url = folder.appendingPathComponent("out.readmelibrary")
    }

    private func clean() { try? FileManager.default.removeItem(at: folder) }

    private func item(id: String, book epub: URL, highlights: [Highlight] = [], marker: Marker? = nil,
                      position: ReaderLocation? = nil) -> BundleItem {
        BundleItem(
            id: id, info: BundledBook(title: "Long", author: "Someone", addedAt: bundleDate(1000), lastReadAt: bundleDate(2000)),
            book: epub, highlights: highlights, marker: marker, position: position)
    }

    /// A zip with just this manifest in it.
    private func writeManifest(_ json: String, extra: [String: Data] = [:]) throws {
        let writer = try ZipWriter(url: url)
        try writer.add("manifest.json", data: Data(json.utf8))
        for (name, data) in extra { try writer.add(name, data: data) }
        try writer.finish()
    }

    @Test func roundTripsEveryPart() async throws {
        defer { clean() }
        let epub = try exportFixture("long.epub")
        let id = try await BookID.of(epub)
        let two = [
            Highlight(cfi: "epubcfi(/6/2!/4,/1:0,/1:4)", text: "one", chapterTitle: "1", fraction: 0.1, created: bundleDate(10)),
            Highlight(cfi: "epubcfi(/6/4!/4,/1:0,/1:4)", text: "two", chapterTitle: nil, fraction: 0.3, created: bundleDate(20)),
        ]
        let marker = Marker(cfi: "epubcfi(/6/6!/4/2/1:0)", fraction: 0.4, page: 9, chapterTitle: "2", created: bundleDate(30))
        let place = bundlePlace(0.5)
        let it = item(id: id, book: epub, highlights: two, marker: marker, position: place)
        try LibraryBundle.write([it], to: url, exportedAt: bundleDate(5000))

        let opened = try LibraryBundle.open(url)
        #expect(opened.manifest == BundleManifest(formatVersion: 1, exportedAt: bundleDate(5000), bookIDs: [id]))
        #expect(try opened.contents(of: id) == BundleContents(info: it.info, highlights: two, marker: marker, position: place))
        let out = folder.appendingPathComponent("book.epub")
        try opened.extractBook(of: id, to: out)
        #expect(try Data(contentsOf: out) == (try Data(contentsOf: epub)))
    }

    /// A PDF travels as `book.pdf`, in a version 2 bundle, which Readme 1.8 refuses as newer.
    @Test func aPDFMakesItVersion2() async throws {
        defer { clean() }
        let epub = try exportFixture("long.epub")
        let pdf = try exportFixture("pdf-text.pdf")
        let (epubID, pdfID) = (try await BookID.of(epub), try await BookID.of(pdf))
        try LibraryBundle.write([item(id: epubID, book: epub), item(id: pdfID, book: pdf)], to: url, exportedAt: bundleDate(1))
        let opened = try LibraryBundle.open(url)
        #expect(opened.manifest.formatVersion == 2)
        #expect(opened.format(of: pdfID)?.id == "pdf")
        #expect(opened.format(of: epubID)?.id == "epub")
        let archive = try #require(ZipArchive(url))
        #expect(archive.contains("books/\(pdfID)/book.pdf"))
        #expect(!archive.contains("books/\(pdfID)/book.epub"))
        let out = folder.appendingPathComponent("out.pdf")
        try opened.extractBook(of: pdfID, to: out)
        #expect(try Data(contentsOf: out) == (try Data(contentsOf: pdf)))
    }

    /// Review focus 6: an export of EPUBs alone stays version 1, so Readme 1.8 still imports it.
    @Test func epubsAloneStayVersion1() async throws {
        defer { clean() }
        let a = try exportFixture("long.epub")
        let b = try exportFixture("no-cover.epub")
        try LibraryBundle.write([item(id: try await BookID.of(a), book: a), item(id: try await BookID.of(b), book: b)],
                                to: url, exportedAt: bundleDate(1))
        #expect(try LibraryBundle.open(url).manifest.formatVersion == 1)
        #expect(BundleManifest.version(for: []) == 1)
    }

    @Test func aBookOfNoKnownFormatIsNotWritten() async throws {
        defer { clean() }
        let junk = folder.appendingPathComponent("junk.bin")
        try Data("junk".utf8).write(to: junk)
        #expect(throws: BundleError.unwritable) {
            try LibraryBundle.write([item(id: String(repeating: "a", count: 64), book: junk)], to: url, exportedAt: bundleDate(1))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func noMarkerOrPositionReadsAsNil() async throws {
        defer { clean() }
        let epub = try exportFixture("long.epub")
        let id = try await BookID.of(epub)
        try LibraryBundle.write([item(id: id, book: epub)], to: url, exportedAt: bundleDate(1))
        let contents = try LibraryBundle.open(url).contents(of: id)
        #expect(contents.marker == nil)
        #expect(contents.position == nil)
        #expect(contents.highlights.isEmpty)
    }

    @Test func refusesANewerVersion() throws {
        defer { clean() }
        try writeManifest(#"{"formatVersion":3,"exportedAt":"2026-01-01T00:00:00Z","bookIDs":[]}"#)
        #expect(throws: BundleError.newerVersion) { try LibraryBundle.open(url) }
    }

    @Test func anEPUBIsNotABundle() throws {
        #expect(throws: BundleError.notABundle) { try LibraryBundle.open(exportFixture("long.epub")) }
    }

    @Test func rejectsIDsThatArentHashes() throws {
        defer { clean() }
        try writeManifest(
            #"{"formatVersion":1,"exportedAt":"2026-01-01T00:00:00Z","bookIDs":["../../x"]}"#,
            extra: ["books/../../x/book.json": Data("{}".utf8), "books/../../x/book.epub": Data()])
        #expect(throws: BundleError.notABundle) { try LibraryBundle.open(url) }
    }

    @Test func aListedBookWithoutItsFileIsNotABundle() throws {
        defer { clean() }
        let id = String(repeating: "a", count: 64)
        try writeManifest(
            #"{"formatVersion":1,"exportedAt":"2026-01-01T00:00:00Z","bookIDs":["\#(id)"]}"#,
            extra: ["books/\(id)/book.json": Data(#"{"title":"T","addedAt":"2026-01-01T00:00:00Z"}"#.utf8)])
        #expect(throws: BundleError.notABundle) { try LibraryBundle.open(url) }
    }

    @Test func finishedAtKeyLeftOutWhenNone() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let none = BundledBook(title: "Long", author: nil, addedAt: bundleDate(1000), lastReadAt: nil)
        #expect(!String(decoding: try encoder.encode(none), as: UTF8.self).contains("finishedAt"))
        var finished = none
        finished.finishedAt = bundleDate(2000)
        let back = try OpenedBundle.decoder.decode(BundledBook.self, from: try encoder.encode(finished))
        #expect(back.finishedAt == bundleDate(2000))
        let old = #"{"title":"Long","addedAt":"1970-01-01T00:16:40Z"}"#
        #expect(try OpenedBundle.decoder.decode(BundledBook.self, from: Data(old.utf8)).finishedAt == nil)
    }

    @Test func collectionsKeyLeftOutWhenNone() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let none = BundledBook(title: "Long", author: nil, addedAt: bundleDate(1000), lastReadAt: nil)
        let json = String(decoding: try encoder.encode(none), as: UTF8.self)
        #expect(!json.contains("collections"))
        var some = none
        some.collections = ["Self-Help"]
        #expect(String(decoding: try encoder.encode(some), as: UTF8.self).contains(#""collections":["Self-Help"]"#))
        let old = #"{"title":"Long","addedAt":"1970-01-01T00:16:40Z"}"#
        #expect(try OpenedBundle.decoder.decode(BundledBook.self, from: Data(old.utf8)).collections == nil)
    }

    @Test func messages() {
        #expect(BundleError.notABundle.message == "This file isn't a Readme library.")
        #expect(BundleError.newerVersion.message == "This library was made by a newer Readme. Update Readme to import it.")
        #expect(BundleError.tooLarge.message == "That's more than 4 GB, too much for one file. Export fewer books at a time.")
        #expect(BundleError.unwritable.message == "The export couldn't be saved.")
    }
}
