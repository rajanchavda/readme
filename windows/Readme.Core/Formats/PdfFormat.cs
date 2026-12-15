using System.Text;
using Readme.Core.Zip;

namespace Readme.Core.Formats;

/// <summary>
/// PDF: pages of a set size, drawn by PDF.js (PDFFormat.swift). Before a web view sees one, this tells a
/// PDF from a file that only has the name, and refuses one locked by anything but the standard password
/// handler (Adobe ADEPT and the like). A user password is found when the web adapter opens it.
/// </summary>
public sealed class PdfFormat : IBookFormat
{
    public string Id => "pdf";
    public string Name => "PDF document";
    public IReadOnlyList<string> Extensions { get; } = ["pdf"];
    public IReadOnlyList<string> MimeTypes { get; } = ["application/pdf"];
    public string UtType => "com.adobe.pdf";
    public HandlerRank HandlerRank => HandlerRank.Alternate;
    /// <summary><c>%PDF-</c> anywhere in the first 1,024 bytes, as readers allow junk before it.</summary>
    public IReadOnlyList<Magic> Magic { get; } = [new(0, "%PDF-"u8.ToArray(), 1019)];
    public string StoredExtension => "pdf";
    public string BundleEntry => "book.pdf";
    public BookLayout Layout => BookLayout.Fixed;

    /// <summary>How much of each end of the file is searched for the trailer's <c>/Encrypt</c>.</summary>
    public const int Window = 1 << 20;
    /// <summary>How much of an object is read for its dictionary.</summary>
    const int ObjectLimit = 4096;

    public abstract record EncryptReference
    {
        public sealed record Inline(byte[] Dictionary) : EncryptReference;
        public sealed record Object(int Number, int Generation) : EncryptReference;
    }

    /// <summary>
    /// Throws <see cref="ImportError.NotABook"/> for a file with no <c>%PDF-</c> header, and
    /// <see cref="ImportError.CopyProtected"/> for one whose encryption dictionary names a handler other
    /// than <c>/Standard</c>, or none. A file that can't be read is <see cref="ImportError.Unreadable"/>.
    /// </summary>
    public void Inspect(string path)
    {
        byte[] head, tail;
        try
        {
            using var stream = File.OpenRead(path);
            head = ReadUpTo(stream, Window);
            tail = [];
            if (stream.Length > head.Length)
            {
                stream.Seek(Math.Max(head.Length, stream.Length - Window), SeekOrigin.Begin);
                tail = ReadUpTo(stream, Window);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new ImportException(ImportError.Unreadable);
        }
        if (!((IBookFormat)this).Sniff(head.AsSpan(0, Math.Min(head.Length, Magic[0].Span))))
            throw new ImportException(ImportError.NotABook);
        foreach (var reference in EncryptReferences(tail).Concat(EncryptReferences(head)))
        {
            var dictionary = reference switch
            {
                EncryptReference.Inline inline => inline.Dictionary,
                EncryptReference.Object o => FindObject(o.Number, o.Generation, [tail, head]) ?? FindObjectInFile(path, o.Number, o.Generation),
                _ => null,
            };
            // An encryption dictionary that can't be found is left to PDF.js, which refuses what it
            // can't decrypt.
            if (dictionary == null) continue;
            if (Filter(dictionary) != "Standard") throw new ImportException(ImportError.CopyProtected);
        }
    }

    public string CleanTitle(string? title, string fileName) => PdfTitle.Clean(title, fileName);

    static byte[] ReadUpTo(Stream stream, int count)
    {
        var buffer = new byte[(int)Math.Min(count, stream.Length - stream.Position)];
        stream.ReadExactly(buffer);
        return buffer;
    }

    /// <summary>Every <c>/Encrypt</c> key in <paramref name="data"/>, with what it points at.</summary>
    public static List<EncryptReference> EncryptReferences(byte[] data)
    {
        var found = new List<EncryptReference>();
        var key = "/Encrypt"u8.ToArray();
        var from = 0;
        while (from < data.Length)
        {
            var at = data.AsSpan(from).IndexOf(key);
            if (at < 0) break;
            var end = from + at + key.Length;
            from = end;
            var index = SkipSpace(data, end);
            if (index >= data.Length) break;
            // /EncryptMetadata and other longer names aren't the key.
            if (index == end && !IsDelimiter(data[index])) continue;
            if (data.AsSpan(index).StartsWith("<<"u8))
            {
                if (BalancedDictionary(data, index) is { } dictionary) found.Add(new EncryptReference.Inline(dictionary));
                continue;
            }
            if (Integer(data, index) is not { } first) continue;
            var (number, afterNumber) = first;
            index = SkipSpace(data, afterNumber);
            if (Integer(data, index) is not { } second) continue;
            var (generation, afterGeneration) = second;
            index = SkipSpace(data, afterGeneration);
            if (index >= data.Length || data[index] != (byte)'R') continue;
            found.Add(new EncryptReference.Object(number, generation));
        }
        return found;
    }

    /// <summary>The dictionary of object <c>number generation obj</c> in the first of <paramref name="sources"/> that has it.</summary>
    public static byte[]? FindObject(int number, int generation, IEnumerable<byte[]> sources)
    {
        var header = Encoding.ASCII.GetBytes($"{number} {generation} obj");
        foreach (var data in sources)
        {
            var from = 0;
            while (from < data.Length)
            {
                var at = data.AsSpan(from).IndexOf(header);
                if (at < 0) break;
                var start = from + at;
                from = start + header.Length;
                // 19 0 obj isn't 9 0 obj.
                if (start > 0 && IsDigit(data[start - 1])) continue;
                var body = SkipSpace(data, from);
                var slice = data[body..Math.Min(data.Length, body + ObjectLimit)];
                if (BalancedDictionary(slice, 0) is { } dictionary) return dictionary;
            }
        }
        return null;
    }

    static byte[]? FindObjectInFile(string path, int number, int generation)
    {
        // Rare: only when the object is in neither end. Read in chunks that overlap by more than an
        // object's header and dictionary, so one split between chunks is whole in the next.
        const int chunk = 8 << 20;
        const int overlap = ObjectLimit + 64;
        try
        {
            using var stream = File.OpenRead(path);
            for (long start = 0; start < stream.Length; start += chunk - overlap)
            {
                stream.Seek(start, SeekOrigin.Begin);
                if (FindObject(number, generation, [ReadUpTo(stream, chunk)]) is { } found) return found;
                if (start + chunk >= stream.Length) break;
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
        return null;
    }

    /// <summary>The name after <c>/Filter</c> at the dictionary's own level, or null if it has none.</summary>
    public static string? Filter(byte[] dictionary)
    {
        var depth = 0;
        var key = "/Filter"u8;
        for (var index = 0; index < dictionary.Length;)
        {
            if (AfterString(dictionary, index) is { } after) { index = after; continue; }
            var rest = dictionary.AsSpan(index);
            if (rest.StartsWith("<<"u8)) { depth++; index += 2; continue; }
            if (rest.StartsWith(">>"u8)) { depth--; index += 2; continue; }
            if (depth == 1 && rest.StartsWith(key))
            {
                var at = SkipSpace(dictionary, index + key.Length);
                if (at >= dictionary.Length || dictionary[at] != (byte)'/') return null;
                var start = ++at;
                while (at < dictionary.Length && !IsDelimiter(dictionary[at])) at++;
                return Encoding.ASCII.GetString(dictionary, start, at - start);
            }
            index++;
        }
        return null;
    }

    /// <summary>The <c>&lt;&lt; … &gt;&gt;</c> starting at <paramref name="offset"/>, nested dictionaries and all, or null if it doesn't close.</summary>
    static byte[]? BalancedDictionary(byte[] data, int offset)
    {
        if (!data.AsSpan(offset).StartsWith("<<"u8)) return null;
        var depth = 0;
        for (var index = offset; index + 1 < data.Length;)
        {
            if (AfterString(data, index) is { } after) { index = after; continue; }
            if (data[index] == '<' && data[index + 1] == '<') { depth++; index += 2; continue; }
            if (data[index] == '>' && data[index + 1] == '>')
            {
                depth--;
                index += 2;
                if (depth == 0) return data[offset..index];
                continue;
            }
            index++;
        }
        return null;
    }

    /// <summary>
    /// Where a string starting at <paramref name="index"/> ends: a literal <c>( … )</c>, its brackets nested
    /// and <c>\</c> escaping the next byte, or a hex <c>&lt; … &gt;</c> (one <c>&lt;</c>, not a dictionary's).
    /// Null when no string starts there. The standard handler's <c>/O</c> and <c>/U</c> are raw bytes in such
    /// strings, and can hold <c>&lt;&lt;</c> or <c>&gt;&gt;</c>. One that doesn't close runs to the end.
    /// </summary>
    static int? AfterString(byte[] data, int index)
    {
        if (data[index] == '(')
        {
            var depth = 0;
            for (var at = index; at < data.Length; at++)
            {
                if (data[at] == '\\') at++;
                else if (data[at] == '(') depth++;
                else if (data[at] == ')' && --depth == 0) return at + 1;
            }
            return data.Length;
        }
        if (data[index] == '<' && (index + 1 >= data.Length || data[index + 1] != '<'))
        {
            var at = index + 1;
            while (at < data.Length && data[at] != '>') at++;
            return Math.Min(data.Length, at + 1);
        }
        return null;
    }

    static int SkipSpace(byte[] data, int index)
    {
        while (index < data.Length && IsSpace(data[index])) index++;
        return index;
    }

    static (int, int)? Integer(byte[] data, int index)
    {
        var end = index;
        while (end < data.Length && IsDigit(data[end])) end++;
        if (end == index || !int.TryParse(Encoding.ASCII.GetString(data, index, end - index), out var value)) return null;
        return (value, end);
    }

    static bool IsDigit(byte b) => b is >= (byte)'0' and <= (byte)'9';
    static bool IsSpace(byte b) => b is 0 or 9 or 10 or 12 or 13 or 32;
    static bool IsDelimiter(byte b) => IsSpace(b) || "()<>[]{}/%"u8.Contains(b);
}
