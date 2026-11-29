using System.Text;
using Readme.Core.Formats;
using Readme.Core.Model;

namespace Readme.Core.Tests;

/// <summary>Ported from BookFormatsTests.swift.</summary>
[TestClass]
public sealed class BookFormatsTests
{
    /// <summary>A format the app doesn't have, to show the registry choosing between two.</summary>
    sealed class StubFormat(int within = 0) : IBookFormat
    {
        public string Id => "stub";
        public string Name => "Stub book";
        public IReadOnlyList<string> Extensions { get; } = ["stub"];
        public IReadOnlyList<string> MimeTypes { get; } = ["application/x-stub"];
        public string UtType => "com.example.stub";
        public HandlerRank HandlerRank => HandlerRank.Alternate;
        public IReadOnlyList<Magic> Magic { get; } = [new(0, Encoding.ASCII.GetBytes("%STUB"), within)];
        public string StoredExtension => "stub";
        public string BundleEntry => "book.stub";
        public BookLayout Layout => BookLayout.Fixed;
        public void Inspect(string path) { }
    }

    static readonly BookFormats Both = new([new EpubFormat(), new StubFormat()]);

    static string FileNamed(string name, byte[] bytes)
    {
        var folder = Path.Combine(Path.GetTempPath(), "BookFormatsTests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, name);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    [TestMethod]
    public void AnEpubIsFoundByItsBytesWhateverItsCalled()
    {
        Assert.AreEqual("epub", BookFormats.Standard.Detect(Fixtures.Of("long.epub"))?.Id);
        Assert.AreEqual("epub", BookFormats.Standard.Detect(FileNamed("book.bin", File.ReadAllBytes(Fixtures.Of("long.epub"))))?.Id);
    }

    [TestMethod]
    public void TheExtensionCountsWhenTheBytesDontSay() =>
        Assert.AreEqual("epub", BookFormats.Standard.Detect(FileNamed("notes.epub", "just some words"u8.ToArray()))?.Id);

    [TestMethod]
    public void MagicBeatsTheExtension()
    {
        Assert.AreEqual("stub", Both.Detect(FileNamed("odd.epub", "%STUB-1 rest"u8.ToArray()))?.Id);
        Assert.AreEqual("epub", Both.Detect(FileNamed("odd.stub", [0x50, 0x4b, 0x03, 0x04, 0, 0]))?.Id);
    }

    [TestMethod]
    public void AnUnknownFileIsNoFormat()
    {
        Assert.IsNull(BookFormats.Standard.Detect(FileNamed("notes.txt", "words"u8.ToArray())));
        Assert.IsNull(BookFormats.Standard.Detect(FileNamed("empty", [])));
        Assert.IsNull(BookFormats.Standard.Detect(Path.Combine(Path.GetTempPath(), "missing-" + Guid.NewGuid().ToString("N"))));
    }

    [TestMethod]
    public void MagicCanSitAnywhereInItsWindow()
    {
        var formats = new BookFormats([new StubFormat(within: 1024)]);
        var late = Enumerable.Repeat((byte)0x20, 1000).Concat("%STUB"u8.ToArray()).ToArray();
        var tooLate = Enumerable.Repeat((byte)0x20, 1025).Concat("%STUB"u8.ToArray()).ToArray();
        Assert.AreEqual("stub", formats.Detect(FileNamed("a", late))?.Id);
        Assert.IsNull(formats.Detect(FileNamed("b", tooLate)));
        Assert.IsFalse(((IBookFormat)new StubFormat()).Sniff(late));
    }

    [TestMethod]
    public void AStoredBookKnowsItsFormat()
    {
        Assert.AreEqual("epub", BookFormats.Standard.FormatOf("abc.epub")?.Id);
        Assert.AreEqual("epub", BookFormats.Standard.FormatOf("abc.EPUB")?.Id);
        Assert.IsNull(BookFormats.Standard.FormatOf("abc.mobi"));
        Assert.AreEqual("stub", Both.FormatOf("abc.stub")?.Id);
        var book = new Book { Id = "abc", Title = "T", FileName = "abc.epub", HasCover = false, AddedAt = DateTimeOffset.UnixEpoch };
        Assert.AreEqual("epub", book.Format()?.Id);
    }

    [TestMethod]
    public void FormatsAreFoundById()
    {
        Assert.AreEqual("epub", BookFormats.Standard.WithId("epub")?.StoredExtension);
        Assert.IsNull(BookFormats.Standard.WithId("mobi"));
    }

    [TestMethod]
    public void TheEpubTitleIsTheBooksOwnOrTheFileName()
    {
        IBookFormat epub = new EpubFormat();
        Assert.AreEqual("Moby-Dick", epub.CleanTitle("  Moby-Dick ", "moby"));
        Assert.AreEqual("moby", epub.CleanTitle(null, "moby"));
        Assert.AreEqual("moby", epub.CleanTitle("  ", "moby"));
    }
}
