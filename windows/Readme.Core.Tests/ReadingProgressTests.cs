using System.Text.Json;
using Readme.Core.Model;
using Readme.Core.Reader;
using Readme.Core.Storage;

namespace Readme.Core.Tests;

static class Progress
{
    public static Book Book(string id) => Samples.Book(id, 1);

    public static ReaderLocation Place(double fraction, bool end = false) => new()
    {
        Cfi = "epubcfi(/6/14!/4/2/10)",
        Fraction = fraction,
        ChapterTitle = "Chapter 7",
        ChapterMinutesLeft = 6,
        IsAtStart = false,
        IsAtEnd = end,
        Page = 10,
        PageCount = 100,
    };
}

/// <summary>A clock the test moves by hand.</summary>
sealed class Clock
{
    public DateTimeOffset Now = Samples.At(1000);
}

/// <summary>Ported from ReadingProgressStoreTests.swift.</summary>
[TestClass]
public sealed class ReadingProgressStoreTests
{
    [TestMethod]
    public void MarkReadCopiesProgress()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Progress.Book("a"));
        store.MarkRead("a", Progress.Place(0.42));
        Assert.AreEqual(0.42, store.Book("a")?.Progress);
        store.MarkRead("a", Progress.Place(0.97, end: true));
        Assert.AreEqual(1.0, store.Book("a")?.Progress);
        Assert.IsNull(store.Book("a")?.FinishedAt);
    }

    [TestMethod]
    public void FinishingSetsTheDateOnce()
    {
        using var folder = new TempFolder();
        var clock = new Clock();
        var store = new LibraryStore(folder.Path, now: () => clock.Now);
        store.Add(Progress.Book("a"));
        var first = clock.Now;
        store.MarkRead("a", Progress.Place(0.96), finishing: true);
        Assert.AreEqual(first, store.Book("a")?.FinishedAt);
        clock.Now = first.AddSeconds(60);
        store.MarkRead("a", Progress.Place(0.97), finishing: true);
        Assert.AreEqual(first, store.Book("a")?.FinishedAt);
    }

    [TestMethod]
    public void ReadingAgainNeverUnfinishes()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Progress.Book("a"));
        store.MarkRead("a", Progress.Place(0.96), finishing: true);
        var finished = store.Book("a")!.FinishedAt;
        Assert.IsNotNull(finished);
        store.MarkRead("a", Progress.Place(0.01));
        Assert.AreEqual(finished, store.Book("a")?.FinishedAt);
        Assert.AreEqual(0.01, store.Book("a")?.Progress);
    }

    [TestMethod]
    public void SetFinishedOnAMixedSelection()
    {
        using var folder = new TempFolder();
        var clock = new Clock();
        var store = new LibraryStore(folder.Path, now: () => clock.Now);
        store.Add(Progress.Book("a"));
        store.Add(Progress.Book("b"));
        store.MarkRead("a", Progress.Place(0.5));
        var t1 = clock.Now;
        store.SetFinished(["a"], true);
        clock.Now = t1.AddSeconds(60);
        store.SetFinished(["a", "b"], true);
        Assert.AreEqual(t1, store.Book("a")?.FinishedAt);
        Assert.AreEqual(clock.Now, store.Book("b")?.FinishedAt);
        store.SetFinished(["a", "b"], false);
        Assert.IsTrue(store.Books.All(b => b.FinishedAt == null));
        // Marking by hand never moves the place.
        Assert.AreEqual(0.5, store.Book("a")?.Progress);
        Assert.IsNull(store.Book("b")?.Progress);
    }

    [TestMethod]
    public void OldLibraryFileLoads()
    {
        using var folder = new TempFolder();
        File.WriteAllText(folder["library.json"], """[{"id":"a","title":"A","fileName":"a.epub","hasCover":false,"addedAt":0}]""");
        var store = new LibraryStore(folder.Path);
        Assert.IsNull(store.Book("a")?.Progress);
        Assert.IsNull(store.Book("a")?.FinishedAt);
    }

    [TestMethod]
    public void SavedAndReloaded()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Progress.Book("a"));
        store.MarkRead("a", Progress.Place(0.96), finishing: true);
        var again = new LibraryStore(folder.Path);
        Assert.AreEqual(0.96, again.Book("a")?.Progress);
        Assert.AreEqual(store.Book("a")?.FinishedAt, again.Book("a")?.FinishedAt);
    }

    [TestMethod]
    public void BackfillFillsOnlyMissingAndFinishesNothing()
    {
        using var folder = new TempFolder();
        var b = Progress.Book("b") with { Progress = 0.3 };
        File.WriteAllBytes(folder["library.json"], JsonSerializer.SerializeToUtf8Bytes(new List<Book> { Progress.Book("a"), b }, Json.Library));
        var positions = new PositionStore(folder["Positions"]);
        positions.Save(Progress.Place(0.98), "a");
        positions.Save(Progress.Place(0.98), "b");
        var store = new LibraryStore(folder.Path, positions);
        Assert.AreEqual(0.98, store.Book("a")?.Progress);
        Assert.AreEqual(0.3, store.Book("b")?.Progress);
        Assert.IsTrue(store.Books.All(x => x.FinishedAt == null));
        // And it's saved, so the bar shows after the next launch too.
        Assert.AreEqual(0.98, new LibraryStore(folder.Path, positions).Book("a")?.Progress);
    }

    [TestMethod]
    public void ApplyImportedSetsProgress()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Progress.Book("a"));
        store.ApplyImported("a", null, null, Progress.Place(0.6));
        Assert.AreEqual(0.6, store.Book("a")?.Progress);
    }

    [TestMethod]
    public void RestoreFinishedNeverMovesADate()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Progress.Book("a"));
        var first = Samples.At(500);
        store.RestoreFinished("a", first);
        Assert.AreEqual(first, store.Book("a")?.FinishedAt);
        store.RestoreFinished("a", Samples.At(900));
        Assert.AreEqual(first, store.Book("a")?.FinishedAt);
    }

    [TestMethod]
    public void ProgressOfAPlaceAndTheBooksState()
    {
        Assert.AreEqual(1.0, Model.Book.ProgressOf(Progress.Place(0.97, end: true)));
        Assert.AreEqual(0.0, Model.Book.ProgressOf(Progress.Place(-0.2)));
        Assert.AreEqual(1.0, Model.Book.ProgressOf(Progress.Place(1.4)));
        Assert.AreEqual(0.42, Model.Book.ProgressOf(Progress.Place(0.42)));
        var book = Progress.Book("a");
        Assert.IsFalse(book.IsStarted);
        Assert.IsFalse(book.IsFinished);
        Assert.IsTrue((book with { Progress = 0 }).IsStarted);
        Assert.IsTrue((book with { FinishedAt = Samples.At(1) }).IsFinished);
        StringAssert.DoesNotMatch(JsonSerializer.Serialize(book with { Progress = 0.5, FinishedAt = Samples.At(1) }, Json.Library),
            new System.Text.RegularExpressions.Regex("isStarted|isFinished"));
    }
}

/// <summary>Ported from FinishRuleTests.swift.</summary>
[TestClass]
public sealed class FinishRuleTests
{
    static ReaderLocation At(double fraction, bool end = false) => Progress.Place(fraction, end) with { ChapterTitle = null, ChapterMinutesLeft = 1, Page = 1 };

    [TestMethod]
    public void TurningAcrossTheLineFinishes() => Assert.IsTrue(FinishRule.Finishes(At(0.94), At(0.96), byTurning: true));

    [TestMethod]
    public void JumpingAcrossDoesNot()
    {
        Assert.IsFalse(FinishRule.Finishes(At(0.94), At(0.96), byTurning: false));
        Assert.IsFalse(FinishRule.Finishes(At(0.5), At(0.99), byTurning: false));
        Assert.IsFalse(FinishRule.Finishes(At(0.5), At(0.98, end: true), byTurning: false));
    }

    [TestMethod]
    public void TurningAboveTheLineDoesNot() =>
        // As after Mark as Not Finished, reading on from 96%.
        Assert.IsFalse(FinishRule.Finishes(At(0.96), At(0.97), byTurning: true));

    [TestMethod]
    public void TurningOntoTheLastSpreadFinishes()
    {
        Assert.IsTrue(FinishRule.Finishes(At(0.97), At(0.98, end: true), byTurning: true));
        Assert.IsFalse(FinishRule.Finishes(At(0.98, end: true), At(0.98, end: true), byTurning: true));
    }

    [TestMethod]
    public void NoPlaceBeforeDoesNot() => Assert.IsFalse(FinishRule.Finishes(null, At(0.96), byTurning: true));
}
