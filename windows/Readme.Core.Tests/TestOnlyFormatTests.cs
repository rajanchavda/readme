using System.Text;
using Readme.Core.Formats;
using Readme.Core.Library;
using Readme.Core.Storage;
using Readme.Core.Zip;

namespace Readme.Core.Tests;

/// <summary>
/// Ported from TestOnlyFormatTests.swift: a format that exists only here imports with nothing outside this
/// file and its manifest entry changed. Opening it is the web adapter's, which the Mac test opens; the
/// reader page is the same file on both.
/// </summary>
[TestClass]
public sealed class TestOnlyFormatTests
{
    sealed class TestFormat : IBookFormat
    {
        public string Id => "rdtest";
        public string Name => "Readme test book";
        public IReadOnlyList<string> Extensions { get; } = ["rdtest"];
        public IReadOnlyList<string> MimeTypes { get; } = ["application/x-readme-test"];
        public string UtType => "com.rajanchavda.readme.test-book";
        public HandlerRank HandlerRank => HandlerRank.Alternate;
        public IReadOnlyList<Magic> Magic { get; } = [new(0, Encoding.ASCII.GetBytes("RDTEST1"))];
        public string StoredExtension => "rdtest";
        public string BundleEntry => "book.rdtest";
        public BookLayout Layout => BookLayout.Reflowable;

        public void Inspect(string path)
        {
            if (!((IBookFormat)this).Sniff(File.ReadAllBytes(path))) throw new ImportException(ImportError.NotAnEpub);
        }
    }

    static readonly BookFormats Formats = new([new EpubFormat(), new TestFormat()]);

    static string Book(TempFolder folder)
    {
        var path = folder["test-only.rdtest"];
        File.WriteAllText(path, "RDTEST1\nA Test-Only Book\nParagraph one.\nParagraph two.\n");
        return path;
    }

    [TestMethod]
    public async Task ItImports()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(Path.Combine(folder.Path, "library"));
        var opened = new List<string>();
        var importer = new BookImporter(store, path =>
        {
            opened.Add(path);
            return Task.FromResult(new BookDetails("A Test-Only Book", "Test Author", null));
        }, Formats);
        var book = await importer.ImportAsync(Book(folder));
        Assert.AreEqual("A Test-Only Book", book.Title);
        Assert.AreEqual("Test Author", book.Author);
        Assert.AreEqual(book.Id + ".rdtest", book.FileName);
        Assert.AreEqual("rdtest", Formats.FormatOf(book.FileName)?.Id);
        Assert.AreEqual(1, opened.Count);
        Assert.IsTrue(File.Exists(store.FilePath(book)));
    }

    /// <summary>The app's own registry doesn't know it, so it's refused as before.</summary>
    [TestMethod]
    public async Task TheAppAloneRefusesIt()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(Path.Combine(folder.Path, "library"));
        var importer = new BookImporter(store, _ => throw new InvalidOperationException("never opened"));
        var error = await Assert.ThrowsExactlyAsync<ImportException>(() => importer.ImportAsync(Book(folder)));
        Assert.AreEqual(ImportError.NotAnEpub, error.Error);
    }
}
