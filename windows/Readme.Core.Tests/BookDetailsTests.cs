using Readme.Core.Library;
using Readme.Core.Storage;

namespace Readme.Core.Tests;

/// <summary>Ported from BookDetailsTests.swift.</summary>
[TestClass]
public sealed class BookDetailsTests
{
    [TestMethod]
    public void DetailsAreTrimmedAndNeedATitle()
    {
        Assert.AreEqual(new EditedDetails("Moby-Dick", "Herman Melville"), EditedDetails.Clean("  Moby-Dick ", " Herman Melville\n"));
        Assert.AreEqual(new EditedDetails("Moby-Dick", null), EditedDetails.Clean("Moby-Dick", "  "));
        Assert.IsNull(EditedDetails.Clean(" \n", "Herman Melville"));
    }

    [TestMethod]
    public void EditingChangesOnlyTheTitleAndAuthor()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Samples.Book("whale", 1));
        store.SetPinned(["whale"], true);
        store.SetFinished(["whale"], true);
        var before = store.Book("whale")!;
        Assert.IsTrue(store.EditDetails("whale", " Moby-Dick ", "Herman Melville"));
        var after = store.Book("whale")!;
        Assert.AreEqual("Moby-Dick", after.Title);
        Assert.AreEqual("Herman Melville", after.Author);
        Assert.AreEqual(before, after with { Title = before.Title, Author = before.Author });
        Assert.AreEqual("Moby-Dick", new LibraryStore(folder.Path).Book("whale")!.Title);
        Assert.IsTrue(store.EditDetails("whale", "Moby-Dick", " "));
        Assert.IsNull(store.Book("whale")!.Author);
    }

    [TestMethod]
    public void AnEmptyTitleOrAnUnknownBookChangesNothing()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Samples.Book("whale", 1));
        var before = store.Book("whale");
        Assert.IsFalse(store.EditDetails("whale", "  ", "Herman Melville"));
        Assert.IsFalse(store.EditDetails("gone", "Moby-Dick", ""));
        Assert.AreEqual(before, store.Book("whale"));
    }

    [TestMethod]
    public void SavingTheSameDetailsWritesNothing()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Samples.Book("whale", 1));
        var book = store.Book("whale")!;
        File.Delete(folder["library.json"]);
        var changes = 0;
        store.Changed += () => changes++;
        Assert.IsTrue(store.EditDetails("whale", book.Title + " ", book.Author ?? ""));
        Assert.IsFalse(File.Exists(folder["library.json"]));
        Assert.AreEqual(0, changes);
    }
}
