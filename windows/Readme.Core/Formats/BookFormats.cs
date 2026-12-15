using Readme.Core.Model;

namespace Readme.Core.Formats;

/// <summary>The formats Readme reads (BookFormats.swift). <see cref="Standard"/> is the app's; tests make their own to add formats.</summary>
public sealed class BookFormats(IReadOnlyList<IBookFormat> all)
{
    public IReadOnlyList<IBookFormat> All { get; } = all;

    public static BookFormats Standard { get; } = new([new EpubFormat(), new PdfFormat()]);

    /// <summary>
    /// The format of the file at <paramref name="path"/>: by its first bytes, then by its extension. Null
    /// when neither says, or for a file that can't be read and has no known extension.
    /// </summary>
    public IBookFormat? Detect(string path)
    {
        var length = All.SelectMany(f => f.Magic).Select(m => m.Span).DefaultIfEmpty(0).Max();
        if (length > 0 && Header(path, length) is { Length: > 0 } header)
        {
            foreach (var format in All)
                if (format.Sniff(header)) return format;
        }
        return ByExtension(path);
    }

    /// <summary>The format whose extension <paramref name="path"/> has, or null.</summary>
    public IBookFormat? ByExtension(string path)
    {
        var extension = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        return extension.Length == 0 ? null : All.FirstOrDefault(f => f.Extensions.Contains(extension));
    }

    /// <summary>The format of a book kept in the library as <paramref name="fileName"/> (<c>&lt;id&gt;.&lt;StoredExtension&gt;</c>).</summary>
    public IBookFormat? FormatOf(string fileName)
    {
        var extension = Path.GetExtension(fileName).TrimStart('.').ToLowerInvariant();
        return All.FirstOrDefault(f => f.StoredExtension == extension);
    }

    public IBookFormat? WithId(string id) => All.FirstOrDefault(f => f.Id == id);

    /// <summary>Every extension any format has, with its dot, for pickers and launches.</summary>
    public IEnumerable<string> DottedExtensions => All.SelectMany(f => f.Extensions).Select(e => "." + e);

    static byte[]? Header(string path, int length)
    {
        try
        {
            using var stream = File.OpenRead(path);
            var buffer = new byte[length];
            var read = stream.ReadAtLeast(buffer, length, throwOnEndOfStream: false);
            return buffer[..read];
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            return null;
        }
    }
}

public static class BookFormatExtensions
{
    /// <summary>The book's format, from the name it's kept under.</summary>
    public static IBookFormat? Format(this Book book) => BookFormats.Standard.FormatOf(book.FileName);
}
