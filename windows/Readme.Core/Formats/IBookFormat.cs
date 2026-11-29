namespace Readme.Core.Formats;

/// <summary>
/// How a format's files are told by their first bytes (BookFormat.swift's <c>Magic</c>):
/// <paramref name="Bytes"/> starting at <paramref name="Offset"/>, or anywhere up to
/// <paramref name="Within"/> bytes after it. See <c>docs/formats.md</c>.
/// </summary>
public sealed record Magic(int Offset, byte[] Bytes, int Within = 0)
{
    /// <summary>How much of the file has to be read to tell.</summary>
    public int Span => Offset + Within + Bytes.Length;

    public bool Matches(ReadOnlySpan<byte> header)
    {
        if (Bytes.Length == 0) return false;
        for (var start = Offset; start <= Offset + Within; start++)
        {
            if (start + Bytes.Length > header.Length) return false;
            if (header.Slice(start, Bytes.Length).SequenceEqual(Bytes)) return true;
        }
        return false;
    }
}

/// <summary>Whether Readme offers to open a type by default, or is only listed in Open With.</summary>
public enum HandlerRank { Default, Alternate }

/// <summary>Text that flows into pages, or pages of a set size.</summary>
public enum BookLayout { Reflowable, Fixed }

/// <summary>
/// One kind of book file, as the native side knows it (BookFormat.swift): how to recognise it, what to
/// refuse before a web view sees it, and how it's kept. Each value matches its entry in
/// <c>Readme/Formats/formats.json</c>, which <c>FormatManifestTests</c> checks. Opening and reading are
/// the web adapter's (<c>Readme/Web/formats/&lt;id&gt;.js</c>).
/// </summary>
public interface IBookFormat
{
    string Id { get; }
    string Name { get; }
    IReadOnlyList<string> Extensions { get; }
    IReadOnlyList<string> MimeTypes { get; }
    string UtType { get; }
    HandlerRank HandlerRank { get; }
    IReadOnlyList<Magic> Magic { get; }
    /// <summary>The library keeps the book as <c>&lt;id&gt;.&lt;StoredExtension&gt;</c>.</summary>
    string StoredExtension { get; }
    /// <summary>The book's name in its folder in a <c>.readmelibrary</c> file.</summary>
    string BundleEntry { get; }
    BookLayout Layout { get; }

    /// <summary>Whether the file's first bytes are this format's.</summary>
    bool Sniff(ReadOnlySpan<byte> header)
    {
        foreach (var magic in Magic)
            if (magic.Matches(header)) return true;
        return false;
    }

    /// <summary>Throws an <c>ImportException</c> for a file of this format that can't be imported: junk, copy-protected or unreadable.</summary>
    void Inspect(string path);

    /// <summary>The title to list the book by, from what the book says and its file name.</summary>
    string CleanTitle(string? title, string fileName) =>
        string.IsNullOrWhiteSpace(title) ? fileName : title.Trim();
}
