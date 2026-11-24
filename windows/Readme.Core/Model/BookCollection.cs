using Readme.Core.Layout;

namespace Readme.Core.Model;

/// <summary>
/// A group of books the reader made, such as Self-Help or Investing (BookCollection.swift). A book can
/// be in any number of them; which ones is kept on the book (<see cref="Book.CollectionIds"/>).
/// <c>collections.json</c> keeps them as <c>{ "id", "name", "createdAt" }</c>.
/// </summary>
public sealed record BookCollection
{
    public const int MaxNameLength = 40;

    /// <summary>Offered under the name field, in this order, leaving out any that exist already.</summary>
    public static readonly IReadOnlyList<string> SuggestedNames =
        ["Fiction", "Self-Help", "Business", "Investing", "Biography", "History", "Philosophy", "Spirituality", "Science"];

    public required Guid Id { get; init; }
    public required string Name { get; init; }
    public required DateTimeOffset CreatedAt { get; init; }

    /// <summary><paramref name="raw"/> without spaces at either end and cut to <see cref="MaxNameLength"/>, or null if nothing is left.</summary>
    public static string? CleanName(string raw)
    {
        var trimmed = raw.Trim();
        if (trimmed.Length == 0) return null;
        // Counted in characters as a person sees them, as Swift's prefix counts them.
        var text = new System.Globalization.StringInfo(trimmed);
        return (text.LengthInTextElements > MaxNameLength ? text.SubstringByTextElements(0, MaxNameLength) : trimmed).Trim();
    }

    /// <summary>The name as it's compared: names that differ only in case or accents are the same name.</summary>
    public static string Key(string name) => ShelfSearch.Fold(name.Trim());

    public static IReadOnlyList<string> Suggestions(IEnumerable<BookCollection> existing)
    {
        var taken = existing.Select(c => Key(c.Name)).ToHashSet();
        return SuggestedNames.Where(n => !taken.Contains(Key(n))).ToList();
    }
}
