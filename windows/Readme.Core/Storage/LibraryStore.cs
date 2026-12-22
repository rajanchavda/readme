using System.Globalization;
using System.Text.Json;
using Readme.Core.Library;
using Readme.Core.Model;

namespace Readme.Core.Storage;

/// <summary>
/// The books in the library (LibraryStore.swift), kept in <see cref="Directory"/>: <c>library.json</c>,
/// the collections in <c>collections.json</c>, the copies in <c>Books</c> and the covers in
/// <c>Covers</c>, with places, highlights and markers in
/// folders beside them. Every change is written at once, replacing the file whole. A library file that
/// can't be read is as good as none. Safe to use from several threads.
/// </summary>
public sealed class LibraryStore
{
    readonly Lock _lock = new();
    readonly Func<DateTimeOffset> _now;
    List<Book> _books;
    List<BookCollection> _collections;
    /// <summary>Whether <c>collections.json</c> couldn't be read, and is to be kept beside the new one, not written over.</summary>
    bool _setsAsideCollections;

    /// <summary>The app's own library: <c>Documents\Readme</c>, so it survives an uninstall.</summary>
    public static string DefaultDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Readme");

    public string Directory { get; }
    public PositionStore Positions { get; }
    public HighlightStore Highlights { get; }
    public MarkerStore Markers { get; }

    /// <summary>Raised after any change to <see cref="Books"/> or <see cref="Collections"/>, on the thread that made it.</summary>
    public event Action? Changed;

    /// <summary>
    /// Hears a book being taken out, after it's off the list and before its files go: the place for
    /// the app to drop anything else it keeps for the book, such as its last spread.
    /// </summary>
    public event Action<string>? Removing;

    public LibraryStore(string directory, PositionStore? positions = null, HighlightStore? highlights = null,
        MarkerStore? markers = null, Func<DateTimeOffset>? now = null)
    {
        Directory = directory;
        Positions = positions ?? new PositionStore(Path.Combine(directory, "Positions"));
        Highlights = highlights ?? new HighlightStore(Path.Combine(directory, "Highlights"));
        Markers = markers ?? new MarkerStore(Path.Combine(directory, "Markers"));
        var clock = now ?? (() => DateTimeOffset.UtcNow);
        // Every date the store sets is one the file can hold exactly, so the books in memory are
        // the books a restart reads back.
        _now = () => ReferenceDateConverter.Normalize(clock());
        _books = Files.ReadJson<List<Book>>(LibraryFile, Json.Library) ?? [];
        var (collections, readable) = LoadCollections(CollectionsFile);
        _collections = collections.OrderBy(c => c.Name, ByName).ToList();
        // A book pointing at a collection that's gone lets go of it, and the next save drops it. Not
        // when the collections couldn't be read, though, or one bad file would empty every collection;
        // nor while one that couldn't be is kept beside the new one, or mending it would bring the
        // collections back empty.
        _setsAsideCollections = !readable;
        if (readable && !File.Exists(AsideFile(1)))
        {
            var known = _collections.Select(c => c.Id).ToHashSet();
            _books = _books.Select(b => b.CollectionIds.All(known.Contains) ? b
                : b with { CollectionIds = b.CollectionIds.Where(known.Contains).ToList() }).ToList();
        }
        FillProgress();
    }

    /// <summary>
    /// Books from before reading progress take it from their saved places, so their bars show at once.
    /// Nothing is finished by it: a book left at 98% long ago may not have been.
    /// </summary>
    void FillProgress()
    {
        var changed = false;
        for (var i = 0; i < _books.Count; i++)
        {
            if (_books[i].Progress != null || Positions.Location(_books[i].Id) is not { } place) continue;
            _books[i] = _books[i] with { Progress = Model.Book.ProgressOf(place) };
            changed = true;
        }
        if (!changed) return;
        try { Files.WriteJson(LibraryFile, _books, Json.Library); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { LastSaveError = error; }
    }

    public string LibraryFile => Path.Combine(Directory, "library.json");
    public string CollectionsFile => Path.Combine(Directory, "collections.json");
    public string BooksDirectory => Path.Combine(Directory, "Books");
    public string CoversDirectory => Path.Combine(Directory, "Covers");

    public IReadOnlyList<Book> Books
    {
        get { lock (_lock) return _books.ToList(); }
    }

    /// <summary>The book last read, or if none has been, the one added last.</summary>
    public Book? Current
    {
        get { lock (_lock) return CurrentOf(_books); }
    }

    static Book? CurrentOf(List<Book> books) =>
        books.Where(b => b.LastReadAt != null).MaxBy(b => b.LastReadAt) ?? books.MaxBy(b => b.AddedAt);

    /// <summary>
    /// The rest of the shelf: the pinned ones first, the latest pin first, then the others latest
    /// first. The current book is on the ledge above, pinned or not, and isn't repeated here.
    /// </summary>
    public IReadOnlyList<Book> Others
    {
        get
        {
            lock (_lock)
            {
                var current = CurrentOf(_books);
                var rest = _books.Where(b => b.Id != current?.Id).ToList();
                return rest.Where(b => b.PinnedAt != null).OrderByDescending(b => b.PinnedAt)
                    .Concat(rest.Where(b => b.PinnedAt == null).OrderByDescending(b => b.Recency))
                    .ToList();
            }
        }
    }

    public Book? Book(string id)
    {
        lock (_lock) return _books.FirstOrDefault(b => b.Id == id);
    }

    /// <summary>A book already in the library stays as it is.</summary>
    public void Add(Book book) => Change(books =>
    {
        if (books.Any(b => b.Id == book.Id)) return false;
        books.Add(book with
        {
            AddedAt = ReferenceDateConverter.Normalize(book.AddedAt),
            LastReadAt = book.LastReadAt is { } read ? ReferenceDateConverter.Normalize(read) : null,
            PinnedAt = book.PinnedAt is { } pinned ? ReferenceDateConverter.Normalize(pinned) : null,
        });
        return true;
    });

    /// <summary>
    /// Pins the books to the front of the shelf, or unpins them. A book pinned already keeps its pin,
    /// and so its place among the pins. IDs not in the library are passed over.
    /// </summary>
    public void SetPinned(IEnumerable<string> ids, bool pinned)
    {
        var moment = _now();
        var wanted = ids.ToHashSet();
        Change(books =>
        {
            var changed = false;
            for (var i = 0; i < books.Count; i++)
            {
                if (!wanted.Contains(books[i].Id)) continue;
                DateTimeOffset? value = pinned ? books[i].PinnedAt ?? moment : null;
                if (books[i].PinnedAt == value) continue;
                books[i] = books[i] with { PinnedAt = value };
                changed = true;
            }
            return changed;
        });
    }

    /// <summary>Pins the book as it was pinned elsewhere, at <paramref name="date"/>, for an import.</summary>
    public void RestorePin(string id, DateTimeOffset date) =>
        Update(id, b => b with { PinnedAt = ReferenceDateConverter.Normalize(date) });

    /// <summary>
    /// The reader is at <paramref name="location"/> in the book now. With <paramref name="finishing"/>,
    /// it's finished, once: reading it again never takes that back.
    /// </summary>
    public void MarkRead(string id, ReaderLocation location, bool finishing = false)
    {
        var moment = _now();
        Update(id, b => b with
        {
            LastReadAt = moment,
            ChapterTitle = location.ChapterTitle,
            ChapterMinutesLeft = location.ChapterMinutesLeft,
            Progress = Model.Book.ProgressOf(location),
            FinishedAt = finishing && b.FinishedAt == null ? moment : b.FinishedAt,
        });
    }

    /// <summary>
    /// Marks the books finished now, leaving the dates of those finished already, or not finished.
    /// Their places stay where they are. IDs not in the library are passed over.
    /// </summary>
    public void SetFinished(IEnumerable<string> ids, bool finished)
    {
        var moment = _now();
        var wanted = ids.ToHashSet();
        Change(books =>
        {
            var changed = false;
            for (var i = 0; i < books.Count; i++)
            {
                if (!wanted.Contains(books[i].Id)) continue;
                DateTimeOffset? value = finished ? books[i].FinishedAt ?? moment : null;
                if (books[i].FinishedAt == value) continue;
                books[i] = books[i] with { FinishedAt = value };
                changed = true;
            }
            return changed;
        });
    }

    /// <summary>
    /// The date a bundle says the book was finished, if it isn't finished here. An import never
    /// unfinishes a book, or moves the date it has.
    /// </summary>
    public void RestoreFinished(string id, DateTimeOffset date) => Change(books =>
    {
        var index = books.FindIndex(b => b.Id == id);
        if (index < 0 || books[index].FinishedAt != null) return false;
        books[index] = books[index] with { FinishedAt = ReferenceDateConverter.Normalize(date) };
        return true;
    });

    /// <summary>
    /// What an imported bundle says about a book: when it was added, if given; the later of the two
    /// read dates; and, with <paramref name="location"/>, the chapter the shelf shows.
    /// </summary>
    public void ApplyImported(string id, DateTimeOffset? addedAt, DateTimeOffset? lastReadAt, ReaderLocation? location) =>
        Update(id, b =>
        {
            if (addedAt != null) b = b with { AddedAt = ReferenceDateConverter.Normalize(addedAt.Value) };
            if (lastReadAt != null && (b.LastReadAt == null || lastReadAt > b.LastReadAt))
                b = b with { LastReadAt = ReferenceDateConverter.Normalize(lastReadAt.Value) };
            if (location != null)
                b = b with { ChapterTitle = location.ChapterTitle, ChapterMinutesLeft = location.ChapterMinutesLeft, Progress = Model.Book.ProgressOf(location) };
            return b;
        });

    /// <summary>The title and author the shelf shows, as another machine's shelf showed them.</summary>
    public void SetDetails(string id, string title, string? author) =>
        Update(id, b => b with { Title = title, Author = author });

    /// <summary>The title and author the reader typed. False, changing nothing, for a title with nothing in it.</summary>
    public bool EditDetails(string id, string title, string author)
    {
        if (EditedDetails.Clean(title, author) is not { } details || Book(id) is not { } book) return false;
        if (details != EditedDetails.Clean(book.Title, book.Author ?? "")) SetDetails(id, details.Title, details.Author);
        return true;
    }

    /// <summary>Takes out, quietly, every book whose copy has gone, and returns them.</summary>
    public IReadOnlyList<Book> RemoveMissing(Func<string, bool> fileExists)
    {
        var missing = Books.Where(b => !fileExists(FilePath(b))).ToList();
        foreach (var book in missing) Remove(book.Id);
        return missing;
    }

    /// <summary>
    /// Takes the book out, and deletes its copy, its cover, its saved place, its highlights and its
    /// marker. <see cref="Removing"/> is raised first, for anything else the app keeps for it.
    /// </summary>
    public void Remove(string id)
    {
        Book? book = null;
        Change(books =>
        {
            book = books.FirstOrDefault(b => b.Id == id);
            return book != null && books.Remove(book);
        });
        if (book == null) return;
        Removing?.Invoke(id);
        Files.DeleteIfPresent(FilePath(book));
        Files.DeleteIfPresent(CoverPath(book));
        Positions.Remove(id);
        Highlights.Remove(id);
        Markers.Remove(id);
    }

    public string FilePath(Book book) => Path.Combine(BooksDirectory, book.FileName);

    public string CoverPath(Book book) => Path.Combine(CoversDirectory, book.Id + ".png");

    void Update(string id, Func<Book, Book> change) => Change(books =>
    {
        var index = books.FindIndex(b => b.Id == id);
        if (index < 0) return false;
        books[index] = change(books[index]);
        return true;
    });

    // MARK: Collections

    /// <summary>The reader's collections, by name.</summary>
    public IReadOnlyList<BookCollection> Collections
    {
        get { lock (_lock) return _collections.ToList(); }
    }

    public BookCollection? Collection(Guid id)
    {
        lock (_lock) return _collections.FirstOrDefault(c => c.Id == id);
    }

    /// <summary>The collection with this name, whatever its case and accents.</summary>
    public BookCollection? Collection(string name)
    {
        var key = BookCollection.Key(name);
        lock (_lock) return _collections.FirstOrDefault(c => BookCollection.Key(c.Name) == key);
    }

    /// <summary>
    /// Makes a collection, or, if one has this name already, whatever its case and accents, returns
    /// that one. Null for a name with nothing in it.
    /// </summary>
    public BookCollection? CreateCollection(string name)
    {
        if (BookCollection.CleanName(name) is not { } clean) return null;
        BookCollection? result = null;
        var moment = _now();
        var key = BookCollection.Key(clean);
        ChangeCollections(collections =>
        {
            result = collections.FirstOrDefault(c => BookCollection.Key(c.Name) == key);
            if (result != null) return false;
            result = new BookCollection { Id = Guid.NewGuid(), Name = clean, CreatedAt = moment };
            collections.Add(result);
            return true;
        });
        return result;
    }

    /// <summary>False, changing nothing, for a name with nothing in it or one another collection has.</summary>
    public bool RenameCollection(Guid id, string name)
    {
        if (BookCollection.CleanName(name) is not { } clean) return false;
        var key = BookCollection.Key(clean);
        var renamed = false;
        ChangeCollections(collections =>
        {
            var index = collections.FindIndex(c => c.Id == id);
            if (index < 0 || collections.Any(c => c.Id != id && BookCollection.Key(c.Name) == key)) return false;
            collections[index] = collections[index] with { Name = clean };
            renamed = true;
            return true;
        });
        return renamed;
    }

    /// <summary>Takes the collection away, and every book out of it. The books stay in the library.</summary>
    public void DeleteCollection(Guid id)
    {
        var deleted = false;
        ChangeCollections(collections => deleted = collections.RemoveAll(c => c.Id == id) > 0);
        if (!deleted) return;
        Change(books =>
        {
            var changed = false;
            for (var i = 0; i < books.Count; i++)
            {
                if (!books[i].CollectionIds.Contains(id)) continue;
                books[i] = books[i] with { CollectionIds = books[i].CollectionIds.Where(c => c != id).ToList() };
                changed = true;
            }
            return changed;
        });
    }

    /// <summary>Puts the books in the collection, or takes them out. IDs not in the library are passed over.</summary>
    public void SetCollection(Guid id, bool member, IEnumerable<string> ids)
    {
        if (Collection(id) == null) return;
        var wanted = ids.ToHashSet();
        Change(books =>
        {
            var changed = false;
            for (var i = 0; i < books.Count; i++)
            {
                if (!wanted.Contains(books[i].Id)) continue;
                var has = books[i].CollectionIds.Contains(id);
                if (member && !has) books[i] = books[i] with { CollectionIds = books[i].CollectionIds.Append(id).ToList() };
                else if (!member && has) books[i] = books[i] with { CollectionIds = books[i].CollectionIds.Where(c => c != id).ToList() };
                else continue;
                changed = true;
            }
            return changed;
        });
    }

    /// <summary>
    /// Puts the book in the collections with these names, making any there are none of. It's never
    /// taken out of one, for an import.
    /// </summary>
    public void JoinCollections(IEnumerable<string> names, string id)
    {
        foreach (var name in names)
            if (CreateCollection(name) is { } collection) SetCollection(collection.Id, true, [id]);
    }

    /// <summary>
    /// Finder's order, as Swift's localizedStandardCompare: case ignored, and numbers by their value,
    /// so "Book 2" comes before "Book 10".
    /// </summary>
    public static readonly IComparer<string> ByName = Comparer<string>.Create((a, b) =>
        CultureInfo.CurrentCulture.CompareInfo.Compare(a, b, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering));

    /// <summary>The collections, and whether the file could be read: a missing one can, as there are none yet.</summary>
    static (List<BookCollection> Collections, bool Readable) LoadCollections(string file)
    {
        if (!File.Exists(file)) return ([], true);
        try { return (JsonSerializer.Deserialize<List<BookCollection>>(File.ReadAllBytes(file), Json.Library) ?? [], true); }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException or NotSupportedException)
        {
            return ([], false);
        }
    }

    /// <summary>Where a collections file that couldn't be read is kept: <c>collections.json.bad</c>, then <c>.bad2</c> and so on.</summary>
    string AsideFile(int number) => CollectionsFile + ".bad" + (number > 1 ? number.ToString(CultureInfo.InvariantCulture) : "");

    /// <summary>
    /// Done at the first save, not on opening, as the file may only have been busy. If it can't be
    /// moved nothing is written, and the next save tries again.
    /// </summary>
    void SetAsideCollections()
    {
        if (!_setsAsideCollections) return;
        if (File.Exists(CollectionsFile))
        {
            var number = 1;
            while (File.Exists(AsideFile(number))) number++;
            File.Move(CollectionsFile, AsideFile(number));
        }
        _setsAsideCollections = false;
    }

    /// <summary>Applies <paramref name="change"/> to the collections and, if it changed anything, keeps them in order and saves them.</summary>
    void ChangeCollections(Func<List<BookCollection>, bool> change)
    {
        lock (_lock)
        {
            if (!change(_collections)) return;
            _collections = _collections.OrderBy(c => c.Name, ByName).ToList();
            try
            {
                SetAsideCollections();
                Files.WriteJson(CollectionsFile, _collections, Json.Library);
                LastSaveError = null;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                LastSaveError = error;
            }
        }
        Changed?.Invoke();
    }

    /// <summary>Applies <paramref name="change"/> and, if it says it changed anything, saves.</summary>
    void Change(Func<List<Book>, bool> change)
    {
        lock (_lock)
        {
            if (!change(_books)) return;
            // As on Mac, a failed save keeps the change in memory; the next one tries again.
            try
            {
                Files.WriteJson(LibraryFile, _books, Json.Library);
                LastSaveError = null;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                LastSaveError = error;
            }
        }
        Changed?.Invoke();
    }

    /// <summary>Why the last save failed, or null if it worked.</summary>
    public Exception? LastSaveError { get; private set; }
}
