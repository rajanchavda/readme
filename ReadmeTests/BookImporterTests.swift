import AppKit
import Foundation
import ImageIO
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// A PNG of the given size, drawn by hand so the test needs no file.
private func pngData(width: Int, height: Int) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

private func pixelSize(of data: Data) throws -> (Int, Int) {
    let bitmap = try #require(NSBitmapImageRep(data: data))
    return (bitmap.pixelsWide, bitmap.pixelsHigh)
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct BookImporterTests {
    let folder: URL
    let store: LibraryStore
    let importer: BookImporter

    init() throws {
        folder = try libraryFolder()
        store = LibraryStore(directory: folder)
        importer = BookImporter(store: store)
    }

    private func clean() { try? FileManager.default.removeItem(at: folder) }

    @Test func importsAndCopies() async throws {
        defer { clean() }
        let original = try fixture("long.epub")
        let before = try Data(contentsOf: original)
        let book = try await importer.importBook(from: original)
        #expect(store.books == [book])
        #expect(book.id == (try await BookID.of(original)))
        #expect(try Data(contentsOf: store.fileURL(for: book)) == before)
        #expect(store.fileURL(for: book).path.hasPrefix(folder.path))
        #expect(try Data(contentsOf: original) == before)
        #expect(book.hasCover)
        let cover = try Data(contentsOf: store.coverURL(for: book))
        #expect(NSBitmapImageRep(data: cover) != nil)
    }

    @Test func readsMetadata() async throws {
        defer { clean() }
        let book = try await importer.importBook(from: fixture("long.epub"))
        #expect(book.title == "Long Fixture Book")
        #expect(book.author == "Fixture Author")
    }

    @Test func sameBookTwiceIsOneBook() async throws {
        defer { clean() }
        let first = try await importer.importBook(from: fixture("long.epub"))
        let second = try await importer.importBook(from: fixture("long.epub"))
        #expect(first == second)
        #expect(store.books.count == 1)
        let files = try FileManager.default.contentsOfDirectory(
            at: store.fileURL(for: first).deletingLastPathComponent(), includingPropertiesForKeys: nil)
        #expect(files.count == 1)
    }

    @Test func aLeftoverCopyDoesNotBlockImport() async throws {
        defer { clean() }
        let original = try fixture("long.epub")
        let id = try await BookID.of(original)
        let books = store.booksDirectory
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("left behind by a crash".utf8).write(to: books.appendingPathComponent(id + ".epub"))
        let book = try await importer.importBook(from: original)
        #expect(try Data(contentsOf: store.fileURL(for: book)) == Data(contentsOf: original))
        #expect(store.books == [book])
    }

    @Test func importsOfTheSameBookAtOnceShareOneResult() async throws {
        defer { clean() }
        let original = try fixture("long.epub")
        async let first = importer.importBook(from: original)
        async let second = importer.importBook(from: original)
        let (one, two) = try await (first, second)
        #expect(one == two)
        #expect(store.books == [one])
        let files = try FileManager.default.contentsOfDirectory(at: store.booksDirectory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
    }

    @Test func rejectsDRM() async throws {
        defer { clean() }
        await #expect(throws: ImportError.copyProtected) {
            try await importer.importBook(from: fixture("drm.epub"))
        }
        #expect(store.books.isEmpty)
        #expect(try leftovers().isEmpty)
    }

    @Test func fontObfuscationAloneIsNotDRM() async throws {
        defer { clean() }
        let book = try await importer.importBook(from: fixture("obfuscated.epub"))
        #expect(book.title == "Obfuscated Fonts Book")
    }

    @Test func rejectsJunk() async throws {
        defer { clean() }
        await #expect(throws: ImportError.notABook) {
            try await importer.importBook(from: fixture("not-an-epub.epub"))
        }
        #expect(store.books.isEmpty)
        #expect(try leftovers().isEmpty)
    }

    @Test func aZipThatIsNotAnEPUBIsJunk() async throws {
        defer { clean() }
        await #expect(throws: ImportError.notABook) {
            try await importer.importBook(from: fixture("plain-zip.epub"))
        }
        #expect(store.books.isEmpty)
    }

    /// A text PDF gets its title, author and a cover of page 1 at the size covers are kept.
    @Test func aPDFImportsWithItsDetails() async throws {
        defer { clean() }
        let book = try await importer.importBook(from: fixture("pdf-text.pdf"))
        #expect(book.title == "The Calm Sea")
        #expect(book.author == "Ada Mariner")
        #expect(book.fileName == book.id + ".pdf")
        #expect(book.format?.id == "pdf")
        #expect(book.hasCover)
        let source = try #require(CGImageSourceCreateWithURL(store.coverURL(for: book) as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(image.width, image.height) == CoverImage.maxSide)
        // The same PDF again is the same book.
        #expect(try await importer.importBook(from: fixture("pdf-text.pdf")) == book)
        #expect(store.books.count == 1)
    }

    @Test func pdfTitlesFallBackToTheFileName() async throws {
        defer { clean() }
        #expect(try await importer.importBook(from: fixture("pdf-no-title.pdf")).title == "pdf-no-title")
        #expect(try await importer.importBook(from: fixture("pdf-owner-only.pdf")).title == "Open To All")
    }

    /// Each kind of PDF Readme can't take has its own message.
    @Test(arguments: [
        ("pdf-password.pdf", ImportError.passwordProtected),
        ("pdf-adept.pdf", ImportError.copyProtected),
        ("pdf-renamed-text.pdf", ImportError.notABook),
        ("pdf-password-aes.pdf", ImportError.passwordProtected),
        ("pdf-garbage.pdf", ImportError.unreadable),
        // Cut off halfway, it has no cross-reference table or trailer, which PDF.js won't mend.
        ("pdf-truncated.pdf", ImportError.unreadable),
    ])
    func refusedPDFs(name: String, error: ImportError) async throws {
        defer { clean() }
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: error) { try await importer.importBook(from: fixture(name)) }
        // Refused in moments, never by the 60-second open timeout running out.
        #expect(clock.now - start < .seconds(10))
        #expect(store.books.isEmpty)
        #expect(try leftovers().isEmpty)
    }

    /// A PDF with a page that can't be read is still a book: its other pages are fine.
    @Test func aPDFWithALostPageImports() async throws {
        defer { clean() }
        let book = try await importer.importBook(from: fixture("pdf-lost-page.pdf"))
        #expect(book.title == "Lost Page")
        #expect(book.hasCover)
    }

    /// A page turned by /Rotate is upright on its cover, so a landscape page makes a landscape cover.
    @Test func aRotatedPDFsCoverIsUpright() async throws {
        defer { clean() }
        let book = try await importer.importBook(from: fixture("pdf-rotated.pdf"))
        #expect(book.title == "Turned Pages")
        let source = try #require(CGImageSourceCreateWithURL(store.coverURL(for: book) as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == CoverImage.maxSide)
        #expect(abs(Double(image.height) / Double(image.width) - 612.0 / 792.0) < 0.01)
    }

    @Test func aPDFWithAFormImports() async throws {
        defer { clean() }
        #expect(try await importer.importBook(from: fixture("pdf-forms.pdf")).title == "Harbour Form")
    }

    @Test func missingFileIsUnreadable() async throws {
        defer { clean() }
        await #expect(throws: ImportError.unreadable) {
            try await importer.importBook(from: folder.appendingPathComponent("nothing.epub"))
        }
    }

    @Test func brokenButOpenableImports() async throws {
        defer { clean() }
        let broken = try await importer.importBook(from: fixture("broken-chapter.epub"))
        let bare = try await importer.importBook(from: fixture("no-cover.epub"))
        #expect(store.books.count == 2)
        #expect(bare.hasCover == false)
        #expect(!FileManager.default.fileExists(atPath: store.coverURL(for: bare).path))
        #expect(broken.title == "Broken Chapter Book")
        #expect(bare.title == "No Cover Book")
    }

    @Test func dropOfManyKeepsGoing() async throws {
        defer { clean() }
        let results = await importer.importAll([
            try fixture("long.epub"), try fixture("not-an-epub.epub"), try fixture("no-cover.epub"),
        ])
        #expect(results.count == 3)
        #expect(results.compactMap { try? $0.get() }.count == 2)
        #expect(results[1] == .failure(.notABook))
        #expect(store.books.count == 2)
    }

    @Test func aHugeCoverIsScaledDown() throws {
        let big = try pngData(width: 3000, height: 2000)
        let scaled = try #require(CoverImage.png(from: big))
        let (width, height) = try pixelSize(of: scaled)
        #expect(max(width, height) == CoverImage.maxSide)
        #expect(width > height)
        let small = try pngData(width: 300, height: 400)
        let (smallWidth, smallHeight) = try pixelSize(of: try #require(CoverImage.png(from: small)))
        #expect((smallWidth, smallHeight) == (300, 400))
        #expect(CoverImage.png(from: Data("not an image".utf8)) == nil)
    }

    /// Files the importer left in the library's folders, which a failed import mustn't.
    private func leftovers() throws -> [URL] {
        let fileManager = FileManager.default
        return ["Books", "Covers"].flatMap { name -> [URL] in
            let directory = folder.appendingPathComponent(name)
            return (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        }
    }
}
