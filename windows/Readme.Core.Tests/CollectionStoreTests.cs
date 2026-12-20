using System.Text;
using System.Text.Json;
using Readme.Core.Model;
using Readme.Core.Storage;

namespace Readme.Core.Tests;

/// <summary>Ported from CollectionStoreTests.swift.</summary>
[TestClass]
public sealed class CollectionStoreTests
{
    static Book Book(string id) => Samples.Book(id, 1);

    /// <summary>A store over a folder holding <c>library.json</c> with <paramref name="books"/> and, if given, <paramref name="collections"/> written as is.</summary>
    static LibraryStore Reloaded(TempFolder folder, IEnumerable<Book> books, byte[]? collections)
    {
        File.WriteAllBytes(folder["library.json"], JsonSerializer.SerializeToUtf8Bytes(books.ToList(), Json.Library));
        if (collections != null) File.WriteAllBytes(folder["collections.json"], collections);
        return new LibraryStore(folder.Path);
    }

    [TestMethod]
    public void CreateTrimsAndCaps()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        Assert.AreEqual("Self-Help", store.CreateCollection("  Self-Help ")?.Name);
        Assert.IsNull(store.CreateCollection("   "));
        var longName = string.Concat(Enumerable.Repeat("abcde", 10));
        Assert.AreEqual(longName[..40], store.CreateCollection(longName)?.Name);
        Assert.AreEqual(2, store.Collections.Count);
    }

    [TestMethod]
    public void DuplicateNameReturnsTheExisting()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        var first = store.CreateCollection("Self-Help")!;
        Assert.AreEqual(first.Id, store.CreateCollection("self-help")?.Id);
        Assert.AreEqual(first.Id, store.CreateCollection("Sélf-help")?.Id);
        Assert.AreEqual(1, store.Collections.Count);
    }

    [TestMethod]
    public void CollectionsAreAlphabetical()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.CreateCollection("Investing");
        store.CreateCollection("business");
        store.CreateCollection("Fiction");
        CollectionAssert.AreEqual(new[] { "business", "Fiction", "Investing" }, store.Collections.Select(c => c.Name).ToArray());
    }

    [TestMethod]
    public void RenameRefusesAnotherCollectionsName()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        var fiction = store.CreateCollection("Fiction")!;
        var history = store.CreateCollection("History")!;
        Assert.IsFalse(store.RenameCollection(history.Id, "fiction"));
        CollectionAssert.AreEqual(new[] { "Fiction", "History" }, store.Collections.Select(c => c.Name).ToArray());
        Assert.IsFalse(store.RenameCollection(history.Id, "  "));
        Assert.IsTrue(store.RenameCollection(fiction.Id, "FICTION"));
        Assert.AreEqual("FICTION", store.Collection(fiction.Id)?.Name);
    }

    [TestMethod]
    public void DeleteStripsMemberships()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Book("a"));
        store.Add(Book("b"));
        var x = store.CreateCollection("X")!;
        store.SetCollection(x.Id, true, ["a", "b"]);
        store.DeleteCollection(x.Id);
        Assert.AreEqual(0, store.Collections.Count);
        Assert.IsTrue(store.Books.All(b => b.CollectionIds.Count == 0));
    }

    [TestMethod]
    public void MembershipOnASelection()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Book("a"));
        store.Add(Book("b"));
        store.Add(Book("c"));
        var x = store.CreateCollection("X")!;
        store.SetCollection(x.Id, true, ["a", "b", "nope"]);
        store.SetCollection(x.Id, true, ["a", "b"]);
        CollectionAssert.AreEqual(new[] { x.Id }, store.Book("a")!.CollectionIds.ToArray());
        CollectionAssert.AreEqual(new[] { x.Id }, store.Book("b")!.CollectionIds.ToArray());
        Assert.AreEqual(0, store.Book("c")!.CollectionIds.Count);
        store.SetCollection(x.Id, false, ["a", "b"]);
        Assert.IsTrue(store.Books.All(b => b.CollectionIds.Count == 0));
    }

    [TestMethod]
    public void SavedAndReloaded()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Book("a"));
        var x = store.CreateCollection("X")!;
        store.SetCollection(x.Id, true, ["a"]);
        var again = new LibraryStore(folder.Path);
        CollectionAssert.AreEqual(store.Collections.ToArray(), again.Collections.ToArray());
        CollectionAssert.AreEqual(new[] { x.Id }, again.Book("a")!.CollectionIds.ToArray());
        // Written always, even empty, as Swift writes a non-optional array.
        StringAssert.Contains(File.ReadAllText(folder["library.json"]), "\"collectionIDs\":[");
    }

    [TestMethod]
    public void OldLibraryFileLoads()
    {
        using var folder = new TempFolder();
        File.WriteAllText(folder["library.json"], """[{"id":"a","title":"A","fileName":"a.epub","hasCover":false,"addedAt":0}]""");
        var store = new LibraryStore(folder.Path);
        CollectionAssert.AreEqual(new[] { "a" }, store.Books.Select(b => b.Id).ToArray());
        Assert.AreEqual(0, store.Book("a")!.CollectionIds.Count);
    }

    [TestMethod]
    public void UnknownIdsAreDropped()
    {
        using var folder = new TempFolder();
        var kept = new BookCollection { Id = Guid.NewGuid(), Name = "Kept", CreatedAt = Samples.At(1) };
        var a = Book("a") with { CollectionIds = [Guid.NewGuid(), kept.Id] };
        var store = Reloaded(folder, [a], JsonSerializer.SerializeToUtf8Bytes(new List<BookCollection> { kept }, Json.Library));
        CollectionAssert.AreEqual(new[] { kept.Id }, store.Book("a")!.CollectionIds.ToArray());
    }

    [TestMethod]
    public void CorruptCollectionsFileKeepsIds()
    {
        using var folder = new TempFolder();
        var id = Guid.NewGuid();
        var a = Book("a") with { CollectionIds = [id] };
        var store = Reloaded(folder, [a], Encoding.UTF8.GetBytes("not json"));
        Assert.AreEqual(0, store.Collections.Count);
        CollectionAssert.AreEqual(new[] { id }, store.Book("a")!.CollectionIds.ToArray());
    }

    [TestMethod]
    public void CorruptCollectionsFileIsSetAsideBeforeSaving()
    {
        using var folder = new TempFolder();
        var id = Guid.NewGuid();
        var a = Book("a") with { CollectionIds = [id] };
        var store = Reloaded(folder, [a], Encoding.UTF8.GetBytes("not json"));
        // Opening the library moves nothing: the file may only have been busy.
        Assert.IsFalse(File.Exists(folder["collections.json.bad"]));
        store.CreateCollection("New");
        store.CreateCollection("Newer");
        Assert.AreEqual("not json", File.ReadAllText(folder["collections.json.bad"]));

        // The new file is fine, but the book keeps its old collection while the damaged one is there
        // to be put right, even once the library is saved again.
        var again = new LibraryStore(folder.Path);
        CollectionAssert.AreEqual(new[] { "New", "Newer" }, again.Collections.Select(c => c.Name).ToArray());
        again.Add(Book("b"));
        CollectionAssert.AreEqual(new[] { id }, new LibraryStore(folder.Path).Book("a")!.CollectionIds.ToArray());
    }

    [TestMethod]
    public void SecondCorruptCollectionsFileKeepsTheFirst()
    {
        using var folder = new TempFolder();
        foreach (var text in new[] { "first", "second" })
            Reloaded(folder, [], Encoding.UTF8.GetBytes(text)).CreateCollection("New");
        Assert.AreEqual("first", File.ReadAllText(folder["collections.json.bad"]));
        Assert.AreEqual("second", File.ReadAllText(folder["collections.json.bad2"]));
    }

    [TestMethod]
    public void JoinCollectionsByName()
    {
        using var folder = new TempFolder();
        var store = new LibraryStore(folder.Path);
        store.Add(Book("a"));
        var investing = store.CreateCollection("Investing")!;
        store.JoinCollections(["INVESTING", "Travel"], "a");
        var travel = store.Collection("travel")!;
        Assert.AreEqual(2, store.Collections.Count);
        CollectionAssert.AreEquivalent(new[] { investing.Id, travel.Id }, store.Book("a")!.CollectionIds.ToArray());
        // Joining again changes nothing, and never takes a book out.
        store.JoinCollections(["Travel"], "a");
        Assert.AreEqual(2, store.Book("a")!.CollectionIds.Count);
    }

    [TestMethod]
    public void SuggestionsLeaveOutExisting()
    {
        var existing = new[] { "fiction", "Science" }.Select(n => new BookCollection { Id = Guid.NewGuid(), Name = n, CreatedAt = DateTimeOffset.UtcNow });
        CollectionAssert.AreEqual(
            new[] { "Self-Help", "Business", "Investing", "Biography", "History", "Philosophy", "Spirituality" },
            BookCollection.Suggestions(existing).ToArray());
    }

    [TestMethod]
    public void ABookReadBackEqualsTheOneSaved()
    {
        // Record equality compares the collections by their contents, not by which list holds them.
        var id = Guid.NewGuid();
        Assert.AreEqual(Book("a") with { CollectionIds = [id] }, Book("a") with { CollectionIds = new List<Guid> { id } });
        Assert.AreNotEqual(Book("a") with { CollectionIds = [id] }, Book("a"));
    }
}
