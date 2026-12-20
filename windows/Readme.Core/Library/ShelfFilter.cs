namespace Readme.Core.Library;

/// <summary>
/// What the shelf shows (ShelfFilter.swift): every book, the ones being read, the ones finished, or one
/// collection. Records, so two filters are equal when they show the same thing.
/// </summary>
public abstract record ShelfFilter
{
    public static readonly ShelfFilter All = new AllBooks();
    /// <summary>Opened and not finished.</summary>
    public static readonly ShelfFilter Reading = new ReadingBooks();
    public static readonly ShelfFilter Finished = new FinishedBooks();

    public sealed record Collection(Guid Id) : ShelfFilter;

    sealed record AllBooks : ShelfFilter;
    sealed record ReadingBooks : ShelfFilter;
    sealed record FinishedBooks : ShelfFilter;
}
