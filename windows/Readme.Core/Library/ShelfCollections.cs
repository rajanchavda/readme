using Readme.Core.Layout;
using Readme.Core.Model;
using Readme.Core.Storage;

namespace Readme.Core.Library;

/// <summary>A dialog for naming a collection: a new one with these books in it (none, from the chip row's +), or one being renamed.</summary>
public abstract record CollectionSheet
{
    public sealed record Create(IReadOnlyList<string> BookIds) : CollectionSheet;
    public sealed record Rename(Guid Id) : CollectionSheet;
}

/// <summary>
/// Which chip the shelf is showing, and what's being asked about a collection (ShelfCollections.swift).
/// Kept for as long as the app runs, never saved, so the app always opens on All.
/// </summary>
public sealed class ShelfCollections
{
    ShelfFilter _filter = ShelfFilter.All;
    CollectionSheet? _sheet;
    Guid? _confirmingDelete;

    /// <summary>Raised when the chip that's on, the sheet or the delete question changes.</summary>
    public event Action? Changed;

    /// <summary>The chip that's on.</summary>
    public ShelfFilter Filter
    {
        get => _filter;
        set
        {
            if (_filter == value) return;
            _filter = value;
            Changed?.Invoke();
        }
    }

    /// <summary>The collection whose chip is on, or null for any other chip. Setting null goes back to All.</summary>
    public Guid? ActiveId
    {
        get => _filter is ShelfFilter.Collection c ? c.Id : null;
        set => Filter = value is { } id ? new ShelfFilter.Collection(id) : ShelfFilter.All;
    }

    public CollectionSheet? Sheet
    {
        get => _sheet;
        set
        {
            if (_sheet == value) return;
            _sheet = value;
            Changed?.Invoke();
        }
    }

    /// <summary>A collection with books in it that's waiting on "Delete &lt;Name&gt;?".</summary>
    public Guid? ConfirmingDelete
    {
        get => _confirmingDelete;
        set
        {
            if (_confirmingDelete == value) return;
            _confirmingDelete = value;
            Changed?.Invoke();
        }
    }

    /// <summary>The collection showing, or null for All, as it is when the one that was showing has gone.</summary>
    public BookCollection? Active(LibraryStore library) => ActiveId is { } id ? library.Collection(id) : null;

    /// <summary>
    /// What the shelf shows: the chip that's on, or All when its collection has gone or its built-in
    /// chip has no books left and is hidden.
    /// </summary>
    public ShelfFilter FilterIn(LibraryStore library) => _filter switch
    {
        ShelfFilter.Collection c => library.Collection(c.Id) == null ? ShelfFilter.All : _filter,
        _ when _filter == ShelfFilter.All => ShelfFilter.All,
        _ => BuiltInChips(library.Books).Contains(_filter) ? _filter : ShelfFilter.All,
    };

    public void ShowAll() => Filter = ShelfFilter.All;

    /// <summary>
    /// Lets go of a chip that's gone, as deleting a collection does, so an emptied Reading or Finished
    /// doesn't come back on by itself when it has books again.
    /// </summary>
    public void Settle(LibraryStore library)
    {
        if (FilterIn(library) != _filter) Filter = ShelfFilter.All;
    }

    /// <summary>Deletes the collection, and goes back to All if it was the one showing.</summary>
    public void Delete(Guid id, LibraryStore library)
    {
        if (ActiveId == id) ActiveId = null;
        if (ConfirmingDelete == id) ConfirmingDelete = null;
        library.DeleteCollection(id);
    }

    /// <summary>Books added while a collection shows go into it, or they'd vanish as they were added.</summary>
    public void AddImported(IEnumerable<string> ids, LibraryStore library)
    {
        if (Active(library) is not { } active) return;
        library.SetCollection(active.Id, true, ids);
    }

    /// <summary>
    /// The books as the shelf shows them, the current one first, for picking out a run with
    /// Shift-click: only those <paramref name="filter"/> shows.
    /// </summary>
    public static IReadOnlyList<string> ShelfOrder(LibraryStore library, ShelfFilter filter)
    {
        var current = new[] { library.Current }.OfType<Book>();
        return Shown(current, filter).Concat(Shown(library.Others, filter)).Select(b => b.Id).ToList();
    }

    /// <summary>The books in <paramref name="collection"/>, in the order they came; all of them for null.</summary>
    public static IReadOnlyList<Book> Shown(IEnumerable<Book> books, Guid? collection) =>
        Shown(books, collection is { } id ? new ShelfFilter.Collection(id) : ShelfFilter.All);

    /// <summary>The books <paramref name="filter"/> shows, in the order they came, except finished ones, newest finished first.</summary>
    public static IReadOnlyList<Book> Shown(IEnumerable<Book> books, ShelfFilter filter)
    {
        if (filter is ShelfFilter.Collection c) return books.Where(b => b.CollectionIds.Contains(c.Id)).ToList();
        if (filter == ShelfFilter.Reading) return books.Where(b => b.IsStarted && !b.IsFinished).ToList();
        if (filter == ShelfFilter.Finished) return books.Where(b => b.IsFinished).OrderByDescending(b => b.FinishedAt).ToList();
        return books.ToList();
    }

    /// <summary>Reading and Finished, each only when it has books.</summary>
    public static IReadOnlyList<ShelfFilter> BuiltInChips(IEnumerable<Book> books)
    {
        var all = books.ToList();
        return new[] { ShelfFilter.Reading, ShelfFilter.Finished }.Where(f => Shown(all, f).Count > 0).ToList();
    }

    /// <summary>The chip row shows once there's a collection, or once a book has been opened.</summary>
    public static bool ShowsChipRow(LibraryStore library) => library.Collections.Count > 0 || library.Books.Any(b => b.IsStarted);

    /// <summary>Esc over the shelf: it clears an open search, then the selection, then goes back to All.</summary>
    public static void Escape(ShelfSearch search, ShelfSelection selection, ShelfCollections collections) =>
        ShelfSearch.Escape(search, () =>
        {
            if (selection.Ids.Count == 0) collections.ShowAll();
            else selection.Clear();
        });

    public static string EmptyLine(string name) => $"No books in {name} yet. Right-click a book and choose Add to Collection.";

    public static (string Title, string Message) DeleteText(string name, int count) =>
        ($"Delete {name}?", count == 1 ? "The 1 book in it stays in your library." : $"The {count} books in it stay in your library.");
}
