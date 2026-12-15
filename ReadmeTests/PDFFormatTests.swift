import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// A PDF written for one test, removed with its folder.
private struct MadePDF {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func write(_ parts: [Data], name: String = "made.pdf") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try parts.reduce(Data(), +).write(to: url)
        return url
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private func ascii(_ text: String) -> Data { Data(text.utf8) }

@Suite struct PDFFormatTests {
    @Test(arguments: ["pdf-text.pdf", "pdf-late-header.pdf", "pdf-no-title.pdf", "pdf-owner-only.pdf", "pdf-password.pdf",
                      "pdf-password-aes.pdf", "pdf-forms.pdf", "pdf-rotated.pdf", "pdf-mixed-sizes.pdf", "pdf-lost-page.pdf",
                      "pdf-truncated.pdf", "pdf-garbage.pdf"])
    func theseImport(name: String) throws {
        // A user password is the web adapter's to find: the standard handler is all that's checked here.
        // So is a damaged file, which PDF.js mends or refuses.
        try PDFFormat().inspect(fixture(name))
    }

    @Test func adobeADEPTIsCopyProtected() throws {
        #expect(throws: ImportError.copyProtected) { try PDFFormat().inspect(fixture("pdf-adept.pdf")) }
    }

    @Test func textNamedLikeAPDFIsNotABook() throws {
        #expect(throws: ImportError.notABook) { try PDFFormat().inspect(fixture("pdf-renamed-text.pdf")) }
    }

    @Test func aMissingFileIsUnreadable() throws {
        #expect(throws: ImportError.unreadable) { try PDFFormat().inspect(fixture("no-such-file.pdf")) }
    }

    @Test func anInlineEncryptionDictionaryIsRead() throws {
        let made = MadePDF()
        defer { made.remove() }
        let other = try made.write([ascii("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << /Root 1 0 R /Encrypt << /Filter /FOPN_foweb /V 1 >> >>\n%%EOF\n")])
        #expect(throws: ImportError.copyProtected) { try PDFFormat().inspect(other) }
        let standard = try made.write([ascii("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << /Root 1 0 R /Encrypt << /CF << /StdCF << /CFM /AESV2 >> >> /Filter /Standard /V 4 >> >>\n%%EOF\n")], name: "standard.pdf")
        try PDFFormat().inspect(standard)
    }

    /// The standard handler's `/O` and `/U` are often raw bytes in literal strings, which can hold
    /// `>>`, `<<` and escaped brackets; they're skipped, so `/Filter` after them is still read.
    @Test func stringsInTheEncryptionDictionaryAreSkipped() throws {
        let made = MadePDF()
        defer { made.remove() }
        let url = try made.write([
            ascii("%PDF-1.4\n1 0 obj << >> endobj\n9 0 obj << /O (a>>b\\)c<<d) /U <3e3e> /P -4 /Filter /Standard /V 2 >> endobj\n"),
            ascii("trailer << /Root 1 0 R /Encrypt 9 0 R >>\n%%EOF\n"),
        ])
        try PDFFormat().inspect(url)
        let inline = try made.write([
            ascii("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << /Root 1 0 R /Encrypt << /O (x<<y) /Filter /EBX_HANDLER >> >>\n%%EOF\n"),
        ], name: "inline.pdf")
        #expect(throws: ImportError.copyProtected) { try PDFFormat().inspect(inline) }
    }

    /// The encryption dictionary can be anywhere in the file, past the first and last megabyte.
    @Test func anEncryptionDictionaryInTheMiddleIsFound() throws {
        let made = MadePDF()
        defer { made.remove() }
        let padding = Data(repeating: 0x20, count: 1_500_000)
        let url = try made.write([
            ascii("%PDF-1.4\n"), padding,
            ascii("\n19 0 obj << /Filter /Standard >> endobj\n9 0 obj << /Filter /EBX_HANDLER /V 2 >> endobj\n"), padding,
            ascii("trailer << /Root 1 0 R /Encrypt 9 0 R >>\n%%EOF\n"),
        ])
        #expect(throws: ImportError.copyProtected) { try PDFFormat().inspect(url) }
    }

    /// `/EncryptMetadata` is a key of the encryption dictionary, not the dictionary.
    @Test func encryptMetadataAloneIsNotEncryption() throws {
        let made = MadePDF()
        defer { made.remove() }
        let url = try made.write([ascii("%PDF-1.4\n1 0 obj << /EncryptMetadata false >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n")])
        try PDFFormat().inspect(url)
    }

    @Test func theHeaderMayStartLateButNotTooLate() {
        let pdf = PDFFormat()
        #expect(pdf.sniff(header: Data(repeating: 0, count: 1019) + ascii("%PDF-")))
        #expect(!pdf.sniff(header: Data(repeating: 0, count: 1020) + ascii("%PDF-")))
        #expect(!pdf.sniff(header: ascii("%PDF")))
    }

    @Test func detectionGoesByTheBytes() throws {
        let made = MadePDF()
        defer { made.remove() }
        let renamed = try made.write([try Data(contentsOf: fixture("pdf-text.pdf"))], name: "really-a-pdf.epub")
        #expect(BookFormats.standard.detect(renamed)?.id == "pdf")
        #expect(BookFormats.standard.detect(try fixture("pdf-late-header.pdf"))?.id == "pdf")
        #expect(BookFormats.standard.detect(try fixture("long.epub"))?.id == "epub")
        // No PDF header, so only the name says PDF, and the inspector says no.
        #expect(BookFormats.standard.detect(try fixture("pdf-renamed-text.pdf"))?.id == "pdf")
    }

    @Test func itsKeptAsAPDF() {
        let pdf = PDFFormat()
        #expect(pdf.storedExtension == "pdf")
        #expect(pdf.bundleEntry == "book.pdf")
        #expect(pdf.handlerRank == .alternate)
        #expect(pdf.layout == .fixed)
        #expect(BookFormats.standard.format(of: "abc.pdf")?.id == "pdf")
    }
}

@Suite struct PDFTitleTests {
    @Test(arguments: [
        (nil, "Fallback"),
        ("", "Fallback"),
        ("   ", "Fallback"),
        ("Untitled", "Fallback"),
        ("untitled", "Fallback"),
        ("notes.pdf", "Fallback"),
        ("Thesis.DOC", "Fallback"),
        ("Microsoft Word - Report.docx", "Fallback"),
        ("Microsoft Word - The Calm Sea", "The Calm Sea"),
        ("  The Calm Sea  ", "The Calm Sea"),
        ("The Calm Sea", "The Calm Sea"),
        ("Untitled Symphonies", "Untitled Symphonies"),
    ] as [(String?, String)])
    func titles(title: String?, expected: String) {
        #expect(PDFTitle.clean(title, fileName: "Fallback") == expected)
        #expect(PDFFormat().cleanTitle(title, fileName: "Fallback") == expected)
    }
}
