using System.Globalization;

namespace Readme.Core.Reader;

public enum BookReadKind
{
    /// <summary>No query: the whole file.</summary>
    Whole,
    /// <summary><c>?length</c>: the file's size in bytes, as text.</summary>
    Length,
    /// <summary><c>?from=a&amp;to=b</c>: bytes <c>a</c> up to but not including <c>b</c>, like <c>Blob.slice</c>.</summary>
    Range,
    Invalid,
}

/// <summary>
/// What a request for the book asks for (BookScheme.swift's <c>BookRead</c>). PDF.js reads a PDF in
/// ranges, so it never has to hold the whole file; a query is used, not a <c>Range</c> header, as the
/// book is matched by path alone.
/// </summary>
public readonly record struct BookRead(BookReadKind Kind, long From = 0, long To = 0)
{
    /// <summary>Reads a URL's query, with or without its leading <c>?</c>.</summary>
    public static BookRead Parse(string? query)
    {
        var text = (query ?? "").TrimStart('?');
        if (text.Length == 0) return new(BookReadKind.Whole);
        var items = text.Split('&').Select(item =>
        {
            var equals = item.IndexOf('=');
            return equals < 0 ? (Name: item, Value: (string?)null) : (Name: item[..equals], Value: item[(equals + 1)..]);
        }).ToList();
        if (items.Count == 1 && items[0].Name == "length") return new(BookReadKind.Length);
        if (items.Count != 2 || !items.Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal).SequenceEqual(["from", "to"]))
            return new(BookReadKind.Invalid);
        if (!TryOffset(items.First(i => i.Name == "from").Value, out var from)
            || !TryOffset(items.First(i => i.Name == "to").Value, out var to)
            || from > to)
            return new(BookReadKind.Invalid);
        return new(BookReadKind.Range, from, to);
    }

    /// <summary>The range cut to the file, so asking past the end gets what's there.</summary>
    public (long From, long To) Clamp(long length) => (Math.Min(From, length), Math.Min(To, length));

    static bool TryOffset(string? value, out long offset) =>
        long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out offset);
}
