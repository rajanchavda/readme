using System.Text.Json;
using System.Text.Json.Nodes;
using Readme.Core.Library;
using Readme.Core.Model;
using Readme.Core.Storage;

namespace Readme.Core.Tests;

/// <summary>
/// The formats both apps share, in <c>ReadmeTests/Fixtures/Golden</c>, which GoldenFilesTests.swift
/// reads too. Each file is read and checked value by value, then written back and compared with the
/// golden JSON, so what Windows writes is what the Mac writes.
/// </summary>
[TestClass]
public sealed class GoldenFilesTests
{
    static DateTimeOffset Reference(double seconds) => ReferenceDateConverter.FromSeconds(seconds);

    static DateTimeOffset Iso(string text) => DateTimeOffset.Parse(text, System.Globalization.CultureInfo.InvariantCulture);

    /// <summary>The same JSON, whatever the key order or the escaping of "/".</summary>
    static void AssertSameJson(string goldenFile, string written)
    {
        var expected = JsonNode.Parse(File.ReadAllText(Fixtures.Golden(goldenFile)));
        var actual = JsonNode.Parse(written);
        Assert.IsTrue(JsonNode.DeepEquals(expected, actual), $"{goldenFile}\nexpected {expected!.ToJsonString()}\nwrote    {actual!.ToJsonString()}");
    }

    [TestMethod]
    public void LibraryFileLoads()
    {
        using var folder = new TempFolder();
        File.Copy(Fixtures.Golden("library.json"), folder["library.json"]);
        // With its collections, or the store would let go of a collection it doesn't know.
        File.Copy(Fixtures.Golden("collections.json"), folder["collections.json"]);
        var books = new LibraryStore(folder.Path).Books;
        Assert.AreEqual(2, books.Count);
        var longBook = books[0];
        Assert.AreEqual("94d86ef4fdd170a2f2714779a4ad0ae759f882d0edba9ded1579cc64691b10cb", longBook.Id);
        Assert.AreEqual("Long Book", longBook.Title);
        Assert.AreEqual("A. Writer", longBook.Author);
        Assert.IsTrue(longBook.HasCover);
        Assert.AreEqual(Reference(784_000_000), longBook.AddedAt);
        Assert.AreEqual(Reference(784_500_000.5), longBook.LastReadAt);
        Assert.AreEqual(new DateTimeOffset(2025, 11, 10, 20, 40, 0, 500, TimeSpan.Zero), longBook.LastReadAt);
        Assert.AreEqual("Chapter 3", longBook.ChapterTitle);
        Assert.AreEqual(7.25, longBook.ChapterMinutesLeft);
        Assert.IsNull(longBook.PinnedAt);
        CollectionAssert.AreEqual(new[] { Guid.Parse("4F2B6C1E-8C1A-4D2B-9E57-0C7A1B3D5E9F") }, longBook.CollectionIds.ToArray());
        Assert.AreEqual(0.42, longBook.Progress);
        Assert.AreEqual(Reference(784_700_000), longBook.FinishedAt);
        var pinned = books[1];
        Assert.AreEqual("Les Misérables", pinned.Title);
        Assert.IsNull(pinned.Author);
        Assert.IsNull(pinned.LastReadAt);
        Assert.AreEqual(Reference(784_600_000), pinned.PinnedAt);
        Assert.AreEqual(0, pinned.CollectionIds.Count);
        Assert.IsNull(pinned.Progress);
    }

    [TestMethod]
    public void CollectionsFileLoads()
    {
        using var folder = new TempFolder();
        File.Copy(Fixtures.Golden("library.json"), folder["library.json"]);
        File.Copy(Fixtures.Golden("collections.json"), folder["collections.json"]);
        var store = new LibraryStore(folder.Path);
        CollectionAssert.AreEqual(new[] { "Self-Help" }, store.Collections.Select(c => c.Name).ToArray());
        Assert.AreEqual(Reference(784_050_000), store.Collections[0].CreatedAt);
        // The long book's collection is known, so it isn't dropped.
        CollectionAssert.AreEqual(store.Collections.Select(c => c.Id).ToArray(), store.Books[0].CollectionIds.ToArray());
    }

    [TestMethod]
    public void CollectionsFileIsWrittenAsTheMacWritesIt()
    {
        var collections = JsonSerializer.Deserialize<List<BookCollection>>(File.ReadAllBytes(Fixtures.Golden("collections.json")), Json.Library);
        AssertSameJson("collections.json", JsonSerializer.Serialize(collections, Json.Library));
    }

    [TestMethod]
    public void LibraryFileIsWrittenAsTheMacWritesIt()
    {
        var books = JsonSerializer.Deserialize<List<Book>>(File.ReadAllBytes(Fixtures.Golden("library.json")), Json.Library);
        AssertSameJson("library.json", JsonSerializer.Serialize(books, Json.Library));
    }

    [TestMethod]
    public void HighlightsLoadAndWriteBack()
    {
        using var folder = new TempFolder();
        File.Copy(Fixtures.Golden("highlights.json"), folder["book.json"]);
        var highlights = new HighlightStore(folder.Path).Highlights("book");
        CollectionAssert.AreEqual(
            new[] { "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "0A1B2C3D-4E5F-4061-8273-94A5B6C7D8E9" },
            highlights.Select(h => h.Id.ToString().ToUpperInvariant()).ToArray());
        Assert.AreEqual("epubcfi(/6/4!/4/2,/1:0,/1:12)", highlights[0].Cfi);
        Assert.AreEqual(Iso("2026-11-13T09:30:00Z"), highlights[0].Created);
        Assert.AreEqual("Ünïcödé — and “quotes”", highlights[1].Text);
        Assert.IsNull(highlights[1].ChapterTitle);
        AssertSameJson("highlights.json", JsonSerializer.Serialize(highlights, Json.Iso));
    }

    [TestMethod]
    public void MarkerLoadsAndWritesBack()
    {
        using var folder = new TempFolder();
        File.Copy(Fixtures.Golden("marker.json"), folder["book.json"]);
        var marker = new MarkerStore(folder.Path).Marker("book");
        Assert.AreEqual(Marker.Create("epubcfi(/6/8!/4/2/1:0)", 0.4, 120, "Chapter 4", Iso("2026-11-13T10:00:00Z")), marker);
        AssertSameJson("marker.json", JsonSerializer.Serialize(marker, Json.Iso));
    }

    [TestMethod]
    public void PositionLoadsAndWritesBack()
    {
        using var folder = new TempFolder();
        File.Copy(Fixtures.Golden("position.json"), folder["book.json"]);
        var location = new PositionStore(folder.Path).Location("book");
        Assert.AreEqual(new ReaderLocation
        {
            Cfi = "epubcfi(/6/14!/4/2/10,/1:12,/3:40)", Fraction = 0.42, ChapterTitle = "Chapter 7",
            ChapterMinutesLeft = 6.5, IsAtStart = false, IsAtEnd = false, Page = 210, PageCount = 500, IsMarked = true,
        }, location);
        AssertSameJson("position.json", JsonSerializer.Serialize(location, Json.Library));
    }

    [TestMethod]
    public async Task BookIdsMatchTheMac()
    {
        var ids = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(Fixtures.Golden("ids.json")))!;
        Assert.AreEqual(3, ids.Count);
        foreach (var (name, id) in ids) Assert.AreEqual(id, await BookId.OfAsync(Fixtures.Of(name)), name);
    }

    /// <summary>
    /// What <c>windows.readmelibrary</c> holds: no-cover.epub, pinned, with a highlight, a marker and a
    /// place. GoldenFilesTests.swift checks the Mac reads the same values from it.
    /// </summary>
    static BundleItem WindowsBundleItem(string id) => new(
        id,
        new BundledBook
        {
            Title = "No Cover, from Windows",
            Author = "Fixture Author",
            AddedAt = Iso("2026-11-13T08:00:00Z"),
            LastReadAt = Iso("2026-11-13T09:00:00Z"),
            PinnedAt = Iso("2026-11-13T08:30:00Z"),
        },
        Fixtures.Of("no-cover.epub"),
        [new Highlight
        {
            Id = Guid.Parse("5B2E8F14-7A3C-4D1E-9F60-2C8B4A7D3E91"),
            Cfi = "epubcfi(/6/4!/4/2,/1:0,/1:9)",
            Text = "Ünïcödé — “quoted”",
            ChapterTitle = "Chapter 1",
            Fraction = 0.25,
            Created = Iso("2026-11-13T09:15:00Z"),
        }],
        Marker.Create("epubcfi(/6/4!/4/2/1:0)", 0.25, 3, "Chapter 1", Iso("2026-11-13T09:20:00Z")),
        new ReaderLocation
        {
            Cfi = "epubcfi(/6/4!/4/2/1:0)",
            Fraction = 0.25,
            ChapterTitle = "Chapter 1",
            ChapterMinutesLeft = 2.5,
            IsAtStart = false,
            IsAtEnd = false,
            Page = 3,
            PageCount = 9,
            IsMarked = true,
        });

    /// <summary>
    /// Windows writes the golden bundle byte for byte, and reads it back. Set README_WRITE_GOLDEN to
    /// the Golden folder to write it afresh, after a deliberate change to the format.
    /// </summary>
    [TestMethod]
    public async Task WindowsBundleIsWrittenAndRead()
    {
        using var folder = new TempFolder();
        var id = await BookId.OfAsync(Fixtures.Of("no-cover.epub"));
        var written = folder["windows.readmelibrary"];
        LibraryBundle.Write([WindowsBundleItem(id)], written, Iso("2026-11-13T10:00:00Z"));
        if (Environment.GetEnvironmentVariable("README_WRITE_GOLDEN") is { Length: > 0 } target)
            File.Copy(written, Path.Combine(target, "windows.readmelibrary"), overwrite: true);
        CollectionAssert.AreEqual(File.ReadAllBytes(Fixtures.Golden("windows.readmelibrary")), File.ReadAllBytes(written));

        var opened = LibraryBundle.Open(Fixtures.Golden("windows.readmelibrary"));
        Assert.AreEqual(new BundleManifest { FormatVersion = 1, ExportedAt = Iso("2026-11-13T10:00:00Z"), BookIds = [id] }, opened.Manifest);
        var item = WindowsBundleItem(id);
        Assert.AreEqual(new BundleContents(item.Info, item.Highlights, item.Marker, item.Position), opened.Contents(id));
        opened.ExtractBook(id, folder["book.epub"]);
        Assert.AreEqual(id, await BookId.OfAsync(folder["book.epub"]));
    }

    /// <summary>
    /// A PDF in a bundle, as each app writes it: pdf-text.pdf read to its last spread (pages 2 and 3),
    /// with a highlight on page 2 and the marker there, in the locators the PDF adapter makes.
    /// GoldenFilesTests.swift writes and checks the Mac's with the same values.
    /// </summary>
    static BundleItem PdfBundleItem(string id, string from) => new(
        id,
        new BundledBook
        {
            Title = $"The Calm Sea, from {from}",
            Author = "Ada Mariner",
            AddedAt = Iso("2026-11-29T08:00:00Z"),
            LastReadAt = Iso("2026-11-29T09:00:00Z"),
        },
        Fixtures.Of("pdf-text.pdf"),
        [new Highlight
        {
            Id = Guid.Parse("8C1D2E3F-4A5B-4C6D-8E7F-9A0B1C2D3E4F"),
            Cfi = "epubcfi(/6/4!/4,/1:0,/1:7)",
            Text = "Page 2.",
            Fraction = 1.0 / 3.0,
            Created = Iso("2026-11-29T09:15:00Z"),
        }],
        Marker.Create("epubcfi(/6/4)", 1.0 / 3.0, 2, null, Iso("2026-11-29T09:20:00Z")),
        new ReaderLocation
        {
            Cfi = "epubcfi(/6/4)",
            Fraction = 1.0 / 3.0,
            ChapterMinutesLeft = 0,
            IsAtStart = false,
            IsAtEnd = true,
            Page = 2,
            PageCount = 3,
            IsMarked = true,
        });

    /// <summary>Windows writes its PDF bundle byte for byte. Set README_WRITE_GOLDEN to write it afresh.</summary>
    [TestMethod]
    public async Task WindowsPdfBundleIsWrittenAndRead()
    {
        using var folder = new TempFolder();
        var id = await BookId.OfAsync(Fixtures.Of("pdf-text.pdf"));
        var written = folder["windows-pdf.readmelibrary"];
        LibraryBundle.Write([PdfBundleItem(id, "Windows")], written, Iso("2026-11-29T10:00:00Z"));
        if (Environment.GetEnvironmentVariable("README_WRITE_GOLDEN") is { Length: > 0 } target)
            File.Copy(written, Path.Combine(target, "windows-pdf.readmelibrary"), overwrite: true);
        CollectionAssert.AreEqual(File.ReadAllBytes(Fixtures.Golden("windows-pdf.readmelibrary")), File.ReadAllBytes(written));
    }

    /// <summary>Both apps' PDF bundles open here: version 2, the PDF as <c>book.pdf</c>, the same bytes out.</summary>
    [TestMethod]
    [DataRow("windows-pdf.readmelibrary", "Windows")]
    [DataRow("mac-pdf.readmelibrary", "Mac")]
    public async Task PdfBundlesOpen(string name, string from)
    {
        using var folder = new TempFolder();
        var id = await BookId.OfAsync(Fixtures.Of("pdf-text.pdf"));
        var opened = LibraryBundle.Open(Fixtures.Golden(name));
        Assert.AreEqual(new BundleManifest { FormatVersion = 2, ExportedAt = Iso("2026-11-29T10:00:00Z"), BookIds = [id] }, opened.Manifest);
        var item = PdfBundleItem(id, from);
        Assert.AreEqual(new BundleContents(item.Info, item.Highlights, item.Marker, item.Position), opened.Contents(id));
        Assert.AreEqual("pdf", opened.FormatOf(id)?.Id);
        opened.ExtractBook(id, folder["book.pdf"]);
        Assert.AreEqual(id, await BookId.OfAsync(folder["book.pdf"]));
    }

    [TestMethod]
    public void LibraryDatesSurviveTheFileExactly()
    {
        var random = new Random(7);
        for (var i = 0; i < 100_000; i++)
        {
            var moment = ReferenceDateConverter.Normalize(
                new DateTimeOffset(2001, 1, 1, 0, 0, 0, TimeSpan.Zero).AddTicks(random.NextInt64(0, 100L * 365 * TimeSpan.TicksPerDay)));
            var json = JsonSerializer.Serialize(moment, Json.Library);
            Assert.AreEqual(moment, JsonSerializer.Deserialize<DateTimeOffset>(json, Json.Library), json);
        }
    }

    [TestMethod]
    public void IsoDatesHaveNoFractionalSeconds()
    {
        // The Mac's .iso8601 decoder rejects "…:00.123Z", so a highlight made a moment into a second
        // must still be written in whole seconds.
        var highlight = Highlight.Create("x", "t", 0, created: new DateTimeOffset(2026, 11, 13, 9, 30, 0, 123, TimeSpan.FromHours(5.5)));
        var json = JsonSerializer.Serialize(highlight, Json.Iso);
        StringAssert.Contains(json, "\"created\":\"2026-11-13T04:00:00Z\"");
        StringAssert.Contains(json, highlight.Id.ToString().ToUpperInvariant());
    }
}
