using System.Text;
using Readme.Core.Formats;
using Readme.Core.Zip;

namespace Readme.Core.Tests;

/// <summary>Ported from PDFFormatTests.swift.</summary>
[TestClass]
public sealed class PdfFormatTests
{
    static byte[] Ascii(string text) => Encoding.ASCII.GetBytes(text);

    static string Write(TempFolder folder, string name, params byte[][] parts)
    {
        var path = folder[name];
        File.WriteAllBytes(path, parts.SelectMany(p => p).ToArray());
        return path;
    }

    static ImportError? Verdict(string path)
    {
        try
        {
            new PdfFormat().Inspect(path);
            return null;
        }
        catch (ImportException error)
        {
            return error.Error;
        }
    }

    /// <summary>A user password is the web adapter's to find: the standard handler is all that's checked here.
    /// So is a damaged file, which PDF.js mends or refuses.</summary>
    [TestMethod]
    [DataRow("pdf-text.pdf")]
    [DataRow("pdf-late-header.pdf")]
    [DataRow("pdf-no-title.pdf")]
    [DataRow("pdf-owner-only.pdf")]
    [DataRow("pdf-password.pdf")]
    [DataRow("pdf-password-aes.pdf")]
    [DataRow("pdf-forms.pdf")]
    [DataRow("pdf-rotated.pdf")]
    [DataRow("pdf-mixed-sizes.pdf")]
    [DataRow("pdf-lost-page.pdf")]
    [DataRow("pdf-truncated.pdf")]
    [DataRow("pdf-garbage.pdf")]
    public void TheseImport(string name) => Assert.IsNull(Verdict(Fixtures.Of(name)));

    [TestMethod]
    public void AdobeAdeptIsCopyProtected() => Assert.AreEqual(ImportError.CopyProtected, Verdict(Fixtures.Of("pdf-adept.pdf")));

    [TestMethod]
    public void TextNamedLikeAPdfIsNotABook() => Assert.AreEqual(ImportError.NotABook, Verdict(Fixtures.Of("pdf-renamed-text.pdf")));

    [TestMethod]
    public void AMissingFileIsUnreadable() => Assert.AreEqual(ImportError.Unreadable, Verdict(Fixtures.Of("no-such-file.pdf")));

    [TestMethod]
    public void AnInlineEncryptionDictionaryIsRead()
    {
        using var folder = new TempFolder();
        var other = Write(folder, "other.pdf", Ascii("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << /Root 1 0 R /Encrypt << /Filter /FOPN_foweb /V 1 >> >>\n%%EOF\n"));
        Assert.AreEqual(ImportError.CopyProtected, Verdict(other));
        var standard = Write(folder, "standard.pdf", Ascii("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << /Root 1 0 R /Encrypt << /CF << /StdCF << /CFM /AESV2 >> >> /Filter /Standard /V 4 >> >>\n%%EOF\n"));
        Assert.IsNull(Verdict(standard));
    }

    /// <summary>
    /// The standard handler's <c>/O</c> and <c>/U</c> are often raw bytes in literal strings, which can hold
    /// <c>&gt;&gt;</c>, <c>&lt;&lt;</c> and escaped brackets; they're skipped, so <c>/Filter</c> after them is still read.
    /// </summary>
    [TestMethod]
    public void StringsInTheEncryptionDictionaryAreSkipped()
    {
        using var folder = new TempFolder();
        var path = Write(folder, "strings.pdf",
            Ascii("%PDF-1.4\n1 0 obj << >> endobj\n9 0 obj << /O (a>>b\\)c<<d) /U <3e3e> /P -4 /Filter /Standard /V 2 >> endobj\n"),
            Ascii("trailer << /Root 1 0 R /Encrypt 9 0 R >>\n%%EOF\n"));
        Assert.IsNull(Verdict(path));
        var inline = Write(folder, "inline.pdf",
            Ascii("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << /Root 1 0 R /Encrypt << /O (x<<y) /Filter /EBX_HANDLER >> >>\n%%EOF\n"));
        Assert.AreEqual(ImportError.CopyProtected, Verdict(inline));
    }

    /// <summary>The encryption dictionary can be anywhere in the file, past the first and last megabyte.</summary>
    [TestMethod]
    public void AnEncryptionDictionaryInTheMiddleIsFound()
    {
        using var folder = new TempFolder();
        var padding = Enumerable.Repeat((byte)' ', 1_500_000).ToArray();
        var path = Write(folder, "middle.pdf", Ascii("%PDF-1.4\n"), padding,
            Ascii("\n19 0 obj << /Filter /Standard >> endobj\n9 0 obj << /Filter /EBX_HANDLER /V 2 >> endobj\n"), padding,
            Ascii("trailer << /Root 1 0 R /Encrypt 9 0 R >>\n%%EOF\n"));
        Assert.AreEqual(ImportError.CopyProtected, Verdict(path));
    }

    /// <summary><c>/EncryptMetadata</c> is a key of the encryption dictionary, not the dictionary.</summary>
    [TestMethod]
    public void EncryptMetadataAloneIsNotEncryption()
    {
        using var folder = new TempFolder();
        var path = Write(folder, "meta.pdf", Ascii("%PDF-1.4\n1 0 obj << /EncryptMetadata false >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n"));
        Assert.IsNull(Verdict(path));
    }

    [TestMethod]
    public void TheHeaderMayStartLateButNotTooLate()
    {
        IBookFormat pdf = new PdfFormat();
        Assert.IsTrue(pdf.Sniff(new byte[1019].Concat(Ascii("%PDF-")).ToArray()));
        Assert.IsFalse(pdf.Sniff(new byte[1020].Concat(Ascii("%PDF-")).ToArray()));
        Assert.IsFalse(pdf.Sniff(Ascii("%PDF")));
    }

    [TestMethod]
    public void DetectionGoesByTheBytes()
    {
        using var folder = new TempFolder();
        var renamed = Write(folder, "really-a-pdf.epub", File.ReadAllBytes(Fixtures.Of("pdf-text.pdf")));
        Assert.AreEqual("pdf", BookFormats.Standard.Detect(renamed)?.Id);
        Assert.AreEqual("pdf", BookFormats.Standard.Detect(Fixtures.Of("pdf-late-header.pdf"))?.Id);
        Assert.AreEqual("epub", BookFormats.Standard.Detect(Fixtures.Of("long.epub"))?.Id);
        // No PDF header, so only the name says PDF, and the inspector says no.
        Assert.AreEqual("pdf", BookFormats.Standard.Detect(Fixtures.Of("pdf-renamed-text.pdf"))?.Id);
    }

    [TestMethod]
    public void ItsKeptAsAPdf()
    {
        var pdf = new PdfFormat();
        Assert.AreEqual("book.pdf", pdf.BundleEntry);
        Assert.AreEqual(HandlerRank.Alternate, pdf.HandlerRank);
        Assert.AreEqual(BookLayout.Fixed, pdf.Layout);
        Assert.AreEqual("pdf", BookFormats.Standard.FormatOf("abc.pdf")?.Id);
    }

    [TestMethod]
    [DataRow(null, "Fallback")]
    [DataRow("", "Fallback")]
    [DataRow("   ", "Fallback")]
    [DataRow("Untitled", "Fallback")]
    [DataRow("untitled", "Fallback")]
    [DataRow("notes.pdf", "Fallback")]
    [DataRow("Thesis.DOC", "Fallback")]
    [DataRow("Microsoft Word - Report.docx", "Fallback")]
    [DataRow("Microsoft Word - The Calm Sea", "The Calm Sea")]
    [DataRow("  The Calm Sea  ", "The Calm Sea")]
    [DataRow("The Calm Sea", "The Calm Sea")]
    [DataRow("Untitled Symphonies", "Untitled Symphonies")]
    public void Titles(string? title, string expected)
    {
        Assert.AreEqual(expected, PdfTitle.Clean(title, "Fallback"));
        Assert.AreEqual(expected, ((IBookFormat)new PdfFormat()).CleanTitle(title, "Fallback"));
    }
}
