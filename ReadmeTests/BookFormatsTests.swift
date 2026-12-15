import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// A format the app doesn't have, to show the registry choosing between two.
private struct StubFormat: BookFormat {
    let id = "stub"
    let name = "Stub book"
    let extensions = ["stub"]
    let mimeTypes = ["application/x-stub"]
    let utType = "com.example.stub"
    let handlerRank = HandlerRank.alternate
    var magic = [Magic(offset: 0, bytes: Array("%STUB".utf8))]
    let storedExtension = "stub"
    let bundleEntry = "book.stub"
    let layout = BookLayout.fixed
    func inspect(_ url: URL) throws {}
}

@Suite struct BookFormatsTests {
    private func file(named name: String, bytes: [UInt8]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookFormatsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private var both: BookFormats { BookFormats([EPUBFormat(), StubFormat()]) }

    @Test func anEPUBIsFoundByItsBytesWhateverItsCalled() throws {
        let renamed = try file(named: "book.bin", bytes: Array(try Data(contentsOf: fixture("long.epub"))))
        #expect(BookFormats.standard.detect(try fixture("long.epub"))?.id == "epub")
        #expect(BookFormats.standard.detect(renamed)?.id == "epub")
    }

    @Test func theExtensionCountsWhenTheBytesDontSay() throws {
        let text = try file(named: "notes.epub", bytes: Array("just some words".utf8))
        #expect(BookFormats.standard.detect(text)?.id == "epub")
    }

    @Test func magicBeatsTheExtension() throws {
        let stubNamedEPUB = try file(named: "odd.epub", bytes: Array("%STUB-1 rest".utf8))
        #expect(both.detect(stubNamedEPUB)?.id == "stub")
        let epubNamedStub = try file(named: "odd.stub", bytes: [0x50, 0x4b, 0x03, 0x04, 0, 0])
        #expect(both.detect(epubNamedStub)?.id == "epub")
    }

    @Test func anUnknownFileIsNoFormat() throws {
        #expect(BookFormats.standard.detect(try file(named: "notes.txt", bytes: Array("words".utf8))) == nil)
        #expect(BookFormats.standard.detect(try file(named: "empty", bytes: [])) == nil)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        #expect(BookFormats.standard.detect(missing) == nil)
    }

    @Test func magicCanSitAnywhereInItsWindow() throws {
        var stub = StubFormat()
        stub.magic = [Magic(offset: 0, within: 1024, bytes: Array("%STUB".utf8))]
        let formats = BookFormats([stub])
        let late = Array(repeating: UInt8(0x20), count: 1000) + Array("%STUB".utf8)
        let tooLate = Array(repeating: UInt8(0x20), count: 1025) + Array("%STUB".utf8)
        #expect(formats.detect(try file(named: "a", bytes: late))?.id == "stub")
        #expect(formats.detect(try file(named: "b", bytes: tooLate)) == nil)
        #expect(!StubFormat().sniff(header: Data(late)))
    }

    @Test func aStoredBookKnowsItsFormat() {
        #expect(BookFormats.standard.format(of: "abc.epub")?.id == "epub")
        #expect(BookFormats.standard.format(of: "abc.EPUB")?.id == "epub")
        #expect(BookFormats.standard.format(of: "abc.mobi") == nil)
        #expect(both.format(of: "abc.stub")?.id == "stub")
        let book = Book(id: "abc", title: "T", author: nil, fileName: "abc.epub", hasCover: false, addedAt: Date())
        #expect(book.format?.id == "epub")
    }

    @Test func formatsAreFoundByID() {
        #expect(BookFormats.standard.format(id: "epub")?.storedExtension == "epub")
        #expect(BookFormats.standard.format(id: "mobi") == nil)
    }

    @Test func theEPUBTitleIsTheBooksOwnOrTheFileName() {
        let epub = EPUBFormat()
        #expect(epub.cleanTitle("Moby-Dick", fileName: "moby") == "Moby-Dick")
        #expect(epub.cleanTitle(nil, fileName: "moby") == "moby")
    }
}
