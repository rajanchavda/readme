using System.Globalization;
using Readme.Core.Layout;
using Readme.Core.Library;
using Readme.Core.Model;
using Readme.Core.Reader;
using Readme.Core.Storage;

namespace Readme.Core.Tests;

static class Shelves
{
    public static Book Book(string id, params Guid[] collections) => Samples.Book(id, 1) with { CollectionIds = collections };

    public static Book Reading(string id, double? progress, double? finished = null) =>
        Samples.Book(id, 1) with { Progress = progress, FinishedAt = finished is { } f ? Samples.At(f) : null };

    public static ReaderLocation At(double fraction, bool start = false) => new()
    {
        Cfi = "epubcfi(/6/2!/4)", Fraction = fraction, ChapterMinutesLeft = 1, IsAtStart = start, IsAtEnd = false, Page = 1, PageCount = 10,
    };
}

/// <summary>Ported from ShelfCollectionsTests.swift.</summary>
[TestClass]
public sealed class ShelfCollectionsTests
{
    static string[] Ids(IEnumerable<Book> books) => books.Select(b => b.Id).ToArray();

    [TestMethod]
    public void ShownKeepsOrderAndFilters()
    {
        Guid x = Guid.NewGuid(), y = Guid.NewGuid();
        var books = new[] { Shelves.Book("a", x), Shelves.Book("b"), Shelves.Book("c", x, y) };
        CollectionAssert.AreEqual(new[] { "a", "c" }, Ids(ShelfCollections.Shown(books, x)));
        CollectionAssert.AreEqual(new[] { "c" }, Ids(ShelfCollections.Shown(books, y)));
        CollectionAssert.AreEqual(new[] { "a", "b", "c" }, Ids(ShelfCollections.Shown(books, (Guid?)null)));
    }

    [TestMethod]
    public void DeletingTheActiveGoesBackToAll()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        var x = library.CreateCollection("X")!;
        var y = library.CreateCollection("Y")!;
        var collections = new ShelfCollections { ActiveId = x.Id };
        collections.Delete(y.Id, library);
        Assert.AreEqual(x.Id, collections.ActiveId);
        Assert.AreEqual(x, collections.Active(library));
        collections.Delete(x.Id, library);
        Assert.IsNull(collections.ActiveId);
        Assert.AreEqual(0, library.Collections.Count);
    }

    [TestMethod]
    public void ActiveThatIsGoneIsAll()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        var x = library.CreateCollection("X")!;
        var collections = new ShelfCollections { ActiveId = x.Id };
        library.DeleteCollection(x.Id);
        Assert.IsNull(collections.Active(library));
    }

    [TestMethod]
    public void ImportedJoinTheActive()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        library.Add(Shelves.Book("a"));
        library.Add(Shelves.Book("b"));
        var x = library.CreateCollection("X")!;
        var collections = new ShelfCollections();
        collections.AddImported(["a"], library);
        Assert.AreEqual(0, library.Book("a")!.CollectionIds.Count);
        collections.ActiveId = x.Id;
        collections.AddImported(["a", "not-here"], library);
        CollectionAssert.AreEqual(new[] { x.Id }, library.Book("a")!.CollectionIds.ToArray());
        Assert.AreEqual(0, library.Book("b")!.CollectionIds.Count);
    }

    /// <summary>Shift-click picks the run of books the shelf shows, so it can't take in books a collection hides.</summary>
    [TestMethod]
    public void ShelfOrderIsWhatShows()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        var x = library.CreateCollection("X")!;
        foreach (var (id, read) in new[] { ("current", 50.0), ("in1", 40), ("out", 30), ("in2", 20) })
            library.Add((id.StartsWith("in") ? Shelves.Book(id, x.Id) : Shelves.Book(id)) with { LastReadAt = Samples.At(read) });
        CollectionAssert.AreEqual(new[] { "current", "in1", "out", "in2" }, ShelfCollections.ShelfOrder(library, ShelfFilter.All).ToArray());
        CollectionAssert.AreEqual(new[] { "in1", "in2" }, ShelfCollections.ShelfOrder(library, new ShelfFilter.Collection(x.Id)).ToArray());
    }

    [TestMethod]
    public void EscapeOrder()
    {
        var search = new ShelfSearch();
        var selection = new ShelfSelection();
        var collections = new ShelfCollections { ActiveId = Guid.NewGuid() };
        search.Open();
        search.Query = "moby";
        selection.Click("a", Modifiers.Ctrl, ["a"]);

        ShelfCollections.Escape(search, selection, collections);
        Assert.IsTrue(!search.IsOpen && search.Query.Length == 0);
        CollectionAssert.AreEqual(new[] { "a" }, selection.Ids.ToArray());
        Assert.IsNotNull(collections.ActiveId);

        ShelfCollections.Escape(search, selection, collections);
        Assert.AreEqual(0, selection.Ids.Count);
        Assert.IsNotNull(collections.ActiveId);

        ShelfCollections.Escape(search, selection, collections);
        Assert.IsNull(collections.ActiveId);
    }

    [TestMethod]
    public void ReadingAndFinishedContents()
    {
        var books = new[] { Shelves.Reading("new", null), Shelves.Reading("half", 0.4), Shelves.Reading("done", 1, finished: 10) };
        CollectionAssert.AreEqual(new[] { "half" }, Ids(ShelfCollections.Shown(books, ShelfFilter.Reading)));
        CollectionAssert.AreEqual(new[] { "done" }, Ids(ShelfCollections.Shown(books, ShelfFilter.Finished)));
        CollectionAssert.AreEqual(new[] { "new", "half", "done" }, Ids(ShelfCollections.Shown(books, ShelfFilter.All)));
    }

    [TestMethod]
    public void FinishedIsNewestFirst()
    {
        var books = new[] { Shelves.Reading("t1", 1, finished: 1), Shelves.Reading("t3", 1, finished: 3), Shelves.Reading("t2", 1, finished: 2) };
        CollectionAssert.AreEqual(new[] { "t3", "t2", "t1" }, Ids(ShelfCollections.Shown(books, ShelfFilter.Finished)));
    }

    [TestMethod]
    public void BuiltInChipsHideWhenEmpty()
    {
        Assert.AreEqual(0, ShelfCollections.BuiltInChips([Shelves.Reading("new", null)]).Count);
        CollectionAssert.AreEqual(new[] { ShelfFilter.Reading }, ShelfCollections.BuiltInChips([Shelves.Reading("half", 0.4)]).ToArray());
        CollectionAssert.AreEqual(new[] { ShelfFilter.Finished }, ShelfCollections.BuiltInChips([Shelves.Reading("done", 1, finished: 1)]).ToArray());
        CollectionAssert.AreEqual(new[] { ShelfFilter.Reading, ShelfFilter.Finished },
            ShelfCollections.BuiltInChips([Shelves.Reading("done", 1, finished: 1), Shelves.Reading("half", 0.4)]).ToArray());
    }

    [TestMethod]
    public void ABuiltInChipThatEmptiesGoesBackToAll()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        library.Add(Shelves.Reading("half", 0.4));
        var collections = new ShelfCollections { Filter = ShelfFilter.Reading };
        Assert.AreEqual(ShelfFilter.Reading, collections.FilterIn(library));
        library.SetFinished(["half"], true);
        Assert.AreEqual(ShelfFilter.All, collections.FilterIn(library));
        collections.Filter = ShelfFilter.Finished;
        Assert.AreEqual(ShelfFilter.Finished, collections.FilterIn(library));
        library.SetFinished(["half"], false);
        Assert.AreEqual(ShelfFilter.All, collections.FilterIn(library));
    }

    /// <summary>Once its chip has gone, a built-in filter is let go of, so it doesn't come back on by itself when the chip does.</summary>
    [TestMethod]
    public void AnEmptiedBuiltInIsLetGo()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        library.Add(Shelves.Reading("half", 0.4));
        library.Add(Shelves.Reading("new", null));
        var collections = new ShelfCollections { Filter = ShelfFilter.Reading };
        library.SetFinished(["half"], true);
        collections.Settle(library);
        Assert.AreEqual(ShelfFilter.All, collections.Filter);
        library.MarkRead("new", Shelves.At(0.1));
        Assert.AreEqual(ShelfFilter.All, collections.FilterIn(library));
    }

    [TestMethod]
    public void ActiveIdFollowsTheFilter()
    {
        var collections = new ShelfCollections();
        var x = Guid.NewGuid();
        collections.ActiveId = x;
        Assert.AreEqual(new ShelfFilter.Collection(x), collections.Filter);
        collections.Filter = ShelfFilter.Finished;
        Assert.IsNull(collections.ActiveId);
        collections.ActiveId = null;
        Assert.AreEqual(ShelfFilter.All, collections.Filter);
    }

    [TestMethod]
    public void ChangedIsRaisedWhenTheFilterChanges()
    {
        var collections = new ShelfCollections();
        var heard = 0;
        collections.Changed += () => heard++;
        collections.Filter = ShelfFilter.Reading;
        collections.Filter = ShelfFilter.Reading;
        collections.ShowAll();
        Assert.AreEqual(2, heard);
    }

    [TestMethod]
    public void ChipRowShowsOnceABookIsOpened()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        library.Add(Shelves.Reading("a", null));
        Assert.IsFalse(ShelfCollections.ShowsChipRow(library));
        library.MarkRead("a", Shelves.At(0, start: true));
        Assert.IsTrue(ShelfCollections.ShowsChipRow(library));
    }

    [TestMethod]
    public void ChipRowShowsOnceThereIsACollection()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        Assert.IsFalse(ShelfCollections.ShowsChipRow(library));
        library.CreateCollection("X");
        Assert.IsTrue(ShelfCollections.ShowsChipRow(library));
    }

    [TestMethod]
    public void ShelfOrderUnderFinished()
    {
        using var folder = new TempFolder();
        var library = new LibraryStore(folder.Path);
        foreach (var (id, read, finished) in new (string, double, double?)[] { ("current", 50, 1), ("old", 40, 2), ("open", 30, null), ("newest", 20, 3) })
            library.Add(Shelves.Reading(id, 1, finished) with { LastReadAt = Samples.At(read) });
        CollectionAssert.AreEqual(new[] { "current", "newest", "old" }, ShelfCollections.ShelfOrder(library, ShelfFilter.Finished).ToArray());
    }

    [TestMethod]
    public void EscapeGoesBackToAllFromABuiltIn()
    {
        var collections = new ShelfCollections { Filter = ShelfFilter.Finished };
        ShelfCollections.Escape(new ShelfSearch(), new ShelfSelection(), collections);
        Assert.AreEqual(ShelfFilter.All, collections.Filter);
    }

    [TestMethod]
    public void Copy()
    {
        Assert.AreEqual("No books in Self-Help yet. Right-click a book and choose Add to Collection.", ShelfCollections.EmptyLine("Self-Help"));
        var many = ShelfCollections.DeleteText("Self-Help", 12);
        Assert.AreEqual("Delete Self-Help?", many.Title);
        Assert.AreEqual("The 12 books in it stay in your library.", many.Message);
        Assert.AreEqual("The 1 book in it stays in your library.", ShelfCollections.DeleteText("Self-Help", 1).Message);
    }
}

/// <summary>Ported from ChipRowLayoutTests.swift.</summary>
[TestClass]
public sealed class ChipRowLayoutTests
{
    static ChipFit Fit(double[] widths, int active = 0, double available = 0) =>
        ChipRowLayout.Fit(widths, active, available, moreWidth: 80, addWidth: 30);

    static void Expect(int[] visible, int[] overflow, ChipFit fit)
    {
        CollectionAssert.AreEqual(visible, fit.Visible.ToArray(), "visible");
        CollectionAssert.AreEqual(overflow, fit.Overflow.ToArray(), "overflow");
    }

    [TestMethod] public void AllFit() => Expect([0, 1, 2], [], Fit([50, 80, 70], available: 400));
    [TestMethod] public void SomeGoToMore() => Expect([0, 1, 2], [3, 4], Fit([50, 90, 90, 90, 90], available: 460));
    [TestMethod] public void ActiveIsSwappedIn() => Expect([0, 1, 4], [2, 3], Fit([50, 90, 90, 90, 90], active: 4, available: 460));

    [TestMethod]
    public void TooNarrowKeepsAll()
    {
        Expect([0], [1], Fit([50, 90], available: 120));
        // Even with the other one active, All stays and the active one is a menu item away.
        Expect([0], [1], Fit([50, 90], active: 1, available: 120));
    }

    [TestMethod]
    public void LessRoomWithSearchOpen()
    {
        double[] widths = [50, 96, 88, 76, 80, 92, 104, 82, 92, 110, 74];
        var closed = Fit(widths, active: 8, available: 848);
        var open = Fit(widths, active: 8, available: 636);
        Assert.IsTrue(open.Visible.Count <= closed.Visible.Count);
        CollectionAssert.Contains(closed.Visible.ToArray(), 8);
        CollectionAssert.Contains(open.Visible.ToArray(), 8);
        Assert.AreEqual(widths.Length, open.Visible.Count + open.Overflow.Count);
    }

    [TestMethod]
    public void Constants()
    {
        Assert.AreEqual(88, ChipRowLayout.Leading);
        Assert.AreEqual(16, ChipRowLayout.SearchGap);
        Assert.AreEqual(8, ChipRowLayout.Gap);
    }
}

/// <summary>Ported from ReadingMarksTests.swift.</summary>
[TestClass]
public sealed class ReadingMarksTests
{
    static readonly CultureInfo Gb = new("en-GB");

    static Book Book(string title = "The Psychology of Money", string? author = "Morgan Housel", double? progress = null,
        string? chapter = null, double? minutes = null, DateTimeOffset? finished = null, bool pinned = false) =>
        Samples.Book("a", 1, title: title, author: author) with
        {
            ChapterTitle = chapter, ChapterMinutesLeft = minutes, Progress = progress, FinishedAt = finished,
            PinnedAt = pinned ? Samples.At(2) : null,
        };

    /// <summary>Noon UTC on that day, so the day is the same in any time zone the tests run in.</summary>
    static DateTimeOffset Day(int year, int month, int day) => new(year, month, day, 12, 0, 0, TimeSpan.Zero);

    [TestMethod]
    public void PercentRoundsDown()
    {
        Assert.AreEqual(99, ReadingMarks.Percent(0.999));
        Assert.AreEqual(100, ReadingMarks.Percent(1));
        Assert.AreEqual(42, ReadingMarks.Percent(0.42));
        Assert.AreEqual(0, ReadingMarks.Percent(-0.1));
    }

    [TestMethod]
    public void TooltipForAStartedBook()
    {
        var now = Day(2026, 11, 23);
        Assert.AreEqual("The Psychology of Money — Morgan Housel\n64% · Chapter 12", ReadingMarks.Tooltip(Book(progress: 0.64, chapter: "Chapter 12"), now, Gb));
        Assert.AreEqual("The Psychology of Money — Morgan Housel\n64%", ReadingMarks.Tooltip(Book(progress: 0.64), now, Gb));
    }

    [TestMethod]
    public void TooltipForAFinishedBook()
    {
        var now = Day(2026, 11, 23);
        Assert.AreEqual("The Psychology of Money — Morgan Housel\nFinished 18 Nov",
            ReadingMarks.Tooltip(Book(progress: 1, chapter: "Notes", finished: Day(2026, 11, 18)), now, Gb));
        Assert.AreEqual("The Psychology of Money — Morgan Housel\nFinished 18 Nov 2025",
            ReadingMarks.Tooltip(Book(progress: 1, finished: Day(2025, 11, 18)), now, Gb));
    }

    [TestMethod]
    public void FinishedDateFollowsTheLocalesOrder()
    {
        var us = new CultureInfo("en-US");
        Assert.AreEqual("Nov 18", ReadingMarks.FinishedDate(Day(2026, 11, 18), Day(2026, 11, 23), us));
        Assert.AreEqual("Nov 18, 2025", ReadingMarks.FinishedDate(Day(2025, 11, 18), Day(2026, 11, 23), us));
    }

    [TestMethod]
    public void TooltipForABookNeverOpened()
    {
        Assert.AreEqual("The Psychology of Money — Morgan Housel", ReadingMarks.Tooltip(Book(), DateTimeOffset.Now, Gb));
        Assert.AreEqual("The Psychology of Money", ReadingMarks.Tooltip(Book(author: null), DateTimeOffset.Now, Gb));
    }

    [TestMethod]
    public void AccessibilityLabels()
    {
        Assert.AreEqual("The Psychology of Money, Morgan Housel, 42% read", ReadingMarks.AccessibilityLabel(Book(progress: 0.42)));
        Assert.AreEqual("The Psychology of Money, Morgan Housel, pinned, finished",
            ReadingMarks.AccessibilityLabel(Book(progress: 1, finished: Day(2026, 1, 1), pinned: true)));
        Assert.AreEqual("The Psychology of Money, Morgan Housel", ReadingMarks.AccessibilityLabel(Book()));
    }

    [TestMethod]
    public void LedgeLine()
    {
        Assert.AreEqual("42% · Chapter 7 · 12 min left", ReadingMarks.LedgeLine(Book(progress: 0.42, chapter: "Chapter 7", minutes: 12)));
        // The ticks on the cover already say it's done.
        Assert.AreEqual("Chapter 7 · 12 min left", ReadingMarks.LedgeLine(Book(progress: 1, chapter: "Chapter 7", minutes: 12, finished: Day(2026, 1, 1))));
        Assert.AreEqual("Chapter 7 · 12 min left", ReadingMarks.LedgeLine(Book(chapter: "Chapter 7", minutes: 12)));
        Assert.AreEqual("42%", ReadingMarks.LedgeLine(Book(progress: 0.42)));
        Assert.IsNull(ReadingMarks.LedgeLine(Book()));
    }
}

/// <summary>Ported from CollectionNameSheetTests.swift and the new titles in ShelfSelectionTests.swift.</summary>
[TestClass]
public sealed class CollectionTitlesTests
{
    [TestMethod]
    public void AddsLine()
    {
        Assert.IsNull(ShelfSelection.AddsLine(0));
        Assert.AreEqual("Adds this book.", ShelfSelection.AddsLine(1));
        Assert.AreEqual("Adds the 2 selected books.", ShelfSelection.AddsLine(2));
    }

    [TestMethod]
    public void RenameConflict()
    {
        var fiction = new BookCollection { Id = Guid.NewGuid(), Name = "Fiction", CreatedAt = DateTimeOffset.UtcNow };
        var history = new BookCollection { Id = Guid.NewGuid(), Name = "History", CreatedAt = DateTimeOffset.UtcNow };
        BookCollection[] all = [fiction, history];
        Assert.AreEqual("There’s already a collection called Fiction.", ShelfSelection.RenameConflict("fiction", history.Id, all));
        Assert.IsNull(ShelfSelection.RenameConflict("FICTION", fiction.Id, all));
        Assert.IsNull(ShelfSelection.RenameConflict("Travel", history.Id, all));
    }

    [TestMethod]
    public void FinishMenuTitles()
    {
        Assert.AreEqual("Mark as Finished", ShelfSelection.FinishMenuTitle(1, false));
        Assert.AreEqual("Mark 3 Books as Finished", ShelfSelection.FinishMenuTitle(3, false));
        Assert.AreEqual("Mark as Not Finished", ShelfSelection.FinishMenuTitle(1, true));
        Assert.AreEqual("Mark 3 Books as Not Finished", ShelfSelection.FinishMenuTitle(3, true));
    }

    [TestMethod]
    public void EveryBookAndRemoveFrom()
    {
        var x = Guid.NewGuid();
        Assert.IsTrue(ShelfSelection.IsEveryBook([Shelves.Book("a", x)], x));
        Assert.IsTrue(ShelfSelection.IsEveryBook([Shelves.Book("a", x), Shelves.Book("b", Guid.NewGuid(), x)], x));
        Assert.IsFalse(ShelfSelection.IsEveryBook([Shelves.Book("a", x), Shelves.Book("b")], x));
        Assert.IsFalse(ShelfSelection.IsEveryBook([], x));
        Assert.AreEqual("Remove from Self-Help", ShelfSelection.RemoveFromTitle("Self-Help"));
    }
}
