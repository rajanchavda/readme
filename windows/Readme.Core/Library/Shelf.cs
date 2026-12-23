using System.Globalization;
using Readme.Core.Model;
using Readme.Core.Reader;
using Readme.Core.Zip;

namespace Readme.Core.Library;

/// <summary>
/// Which books on the shelf are picked out (ShelfSelection.swift). A plain click opens a book and
/// clears the selection; Ctrl-click picks one in or out, and Shift-click picks the run from the last
/// one picked, as in File Explorer.
/// </summary>
public sealed class ShelfSelection
{
    public enum Outcome { Open, Changed }

    readonly HashSet<string> _ids = [];
    string? _anchor;

    public IReadOnlySet<string> Ids => _ids;
    public event Action? Changed;

    /// <summary><paramref name="order"/> is the books as the shelf shows them, the current one first.</summary>
    public Outcome Click(string id, Modifiers modifiers, IReadOnlyList<string> order)
    {
        if (modifiers.HasFlag(Modifiers.Ctrl))
        {
            if (!_ids.Remove(id)) _ids.Add(id);
            _anchor = id;
            Changed?.Invoke();
            return Outcome.Changed;
        }
        if (modifiers.HasFlag(Modifiers.Shift))
        {
            var from = _anchor == null ? -1 : IndexOf(order, _anchor);
            var to = IndexOf(order, id);
            _ids.Clear();
            if (from < 0 || to < 0)
            {
                _ids.Add(id);
                _anchor = id;
            }
            else
            {
                for (var i = Math.Min(from, to); i <= Math.Max(from, to); i++) _ids.Add(order[i]);
            }
            Changed?.Invoke();
            return Outcome.Changed;
        }
        Clear();
        return Outcome.Open;
    }

    static int IndexOf(IReadOnlyList<string> order, string id)
    {
        for (var i = 0; i < order.Count; i++) if (order[i] == id) return i;
        return -1;
    }

    public void Clear()
    {
        var had = _ids.Count > 0;
        _ids.Clear();
        _anchor = null;
        if (had) Changed?.Invoke();
    }

    /// <summary>The books a right-click on <paramref name="id"/> acts on: the selection, in shelf order, if it's in it, else just it.</summary>
    public IReadOnlyList<string> Targets(string id, IReadOnlyList<string> order) =>
        _ids.Contains(id) ? order.Where(_ids.Contains).ToList() : [id];

    public string ExportTitle(string id) => _ids.Contains(id) && _ids.Count > 1 ? $"Export {_ids.Count} Books…" : "Export…";

    /// <summary>The pin item for <paramref name="count"/> books: it unpins when every one is pinned, and pins otherwise.</summary>
    public static string PinMenuTitle(int count, bool allPinned) => (allPinned, count > 1) switch
    {
        (true, true) => $"Unpin {count} Books",
        (true, false) => "Unpin",
        (false, true) => $"Pin {count} Books to Front",
        (false, false) => "Pin to Front",
    };

    /// <summary>The finish item for <paramref name="count"/> books: it unfinishes when every one is finished, and finishes otherwise.</summary>
    public static string FinishMenuTitle(int count, bool allFinished) => (allFinished, count > 1) switch
    {
        (true, true) => $"Mark {count} Books as Not Finished",
        (true, false) => "Mark as Not Finished",
        (false, true) => $"Mark {count} Books as Finished",
        (false, false) => "Mark as Finished",
    };

    /// <summary>Whether every one of <paramref name="books"/> is in the collection, so the menu offers to take them out.</summary>
    public static bool IsEveryBook(IEnumerable<Book> books, Guid collection)
    {
        var all = books.ToList();
        return all.Count > 0 && all.All(b => b.CollectionIds.Contains(collection));
    }

    public static string RemoveFromTitle(string name) => $"Remove from {name}";

    /// <summary>What the New Collection dialog says it'll do with the books it was opened on (CollectionNameSheet.swift).</summary>
    public static string? AddsLine(int count) => count switch
    {
        0 => null,
        1 => "Adds this book.",
        _ => $"Adds the {count} selected books.",
    };

    /// <summary>Why a collection can't be renamed <paramref name="name"/>: another one has it, whatever its case and accents.</summary>
    public static string? RenameConflict(string name, Guid renaming, IEnumerable<BookCollection> collections)
    {
        var key = BookCollection.Key(name);
        var other = collections.FirstOrDefault(c => c.Id != renaming && BookCollection.Key(c.Name) == key);
        return other == null ? null : $"There’s already a collection called {other.Name}.";
    }
}

/// <summary>
/// What the shelf says about how far through a book the reader is (ReadingMarks.swift): the words for
/// its tooltip, its Narrator label and the ledge.
/// </summary>
public static class ReadingMarks
{
    /// <summary>How far through, in whole percent, rounded down so a book is never 100% until it's at the end.</summary>
    public static int Percent(double progress) => Math.Min(100, Math.Max(0, (int)Math.Floor(progress * 100)));

    /// <summary>
    /// The cover's tooltip: "Title — Author", then where the reader is, or when it was finished. A book
    /// never opened has the first line only.
    /// </summary>
    public static string Tooltip(Book book, DateTimeOffset now, CultureInfo culture)
    {
        var name = string.Join(" — ", new[] { book.Title, book.Author }.OfType<string>());
        string? place = null;
        if (book.FinishedAt is { } finishedAt) place = "Finished " + FinishedDate(finishedAt, now, culture);
        else if (book.Progress is { } progress)
            place = string.Join(" · ", new[] { $"{Percent(progress)}%", string.IsNullOrEmpty(book.ChapterTitle) ? null : book.ChapterTitle }.OfType<string>());
        return place == null ? name : name + "\n" + place;
    }

    /// <summary>
    /// "18 Nov", with the year when it isn't this one, in the order the culture puts a day and month
    /// ("Nov 18" in the US), as Swift's day-and-abbreviated-month format gives.
    /// </summary>
    public static string FinishedDate(DateTimeOffset date, DateTimeOffset now, CultureInfo culture)
    {
        var local = date.ToLocalTime();
        var dayFirst = culture.DateTimeFormat.MonthDayPattern.IndexOf('d') < culture.DateTimeFormat.MonthDayPattern.IndexOf('M');
        var withYear = local.Year != now.ToLocalTime().Year;
        var pattern = dayFirst ? withYear ? "d MMM yyyy" : "d MMM" : withYear ? "MMM d, yyyy" : "MMM d";
        return local.ToString(pattern, culture);
    }

    /// <summary>"Title, Author, pinned, 42% read", or ", finished", with whichever parts apply.</summary>
    public static string AccessibilityLabel(Book book)
    {
        var parts = new List<string> { book.Title };
        if (book.Author != null) parts.Add(book.Author);
        if (book.PinnedAt != null) parts.Add("pinned");
        if (book.IsFinished) parts.Add("finished");
        else if (book.Progress is { } progress) parts.Add($"{Percent(progress)}% read");
        return string.Join(", ", parts);
    }

    /// <summary>The ledge's line: "42% · Chapter 7 · 12 min left". A finished book leaves out the percentage, as its ticks say so.</summary>
    public static string? LedgeLine(Book book)
    {
        var percentage = book.IsFinished || book.Progress is not { } progress ? null : $"{Percent(progress)}%";
        var parts = new[] { percentage, ShelfText.ProgressLine(book) }.OfType<string>().ToList();
        return parts.Count == 0 ? null : string.Join(" · ", parts);
    }
}

/// <summary>What the shelf says, in the Mac app's words (CurrentBookShelf.swift, ShelfDrops.swift).</summary>
public static class ShelfText
{
    /// <summary>"Chapter 1, Loomings · 23 min left", with whichever parts the book has; null if neither.
    /// No minutes left is no reading speed to go by, as in a PDF, so there's no time to give.</summary>
    public static string? ProgressLine(Book book)
    {
        var parts = new[]
        {
            string.IsNullOrEmpty(book.ChapterTitle) ? null : book.ChapterTitle,
            book.ChapterMinutesLeft is > 0 and var minutes ? TimeLeft(minutes) : null,
        }.OfType<string>().ToList();
        return parts.Count == 0 ? null : string.Join(" · ", parts);
    }

    public static string TimeLeft(double minutes)
    {
        var total = Math.Max(1, (int)Math.Ceiling(minutes));
        if (total < 60) return $"{total} min left";
        var (hours, rest) = Math.DivRem(total, 60);
        return rest == 0 ? $"{hours} hr left" : $"{hours} hr {rest} min left";
    }

    public static string Message(ImportError error) => error switch
    {
        ImportError.CopyProtected => "This book is copy-protected, so it can't be opened here.",
        ImportError.NotABook => "This file isn't an EPUB or PDF book.",
        ImportError.PasswordProtected => "This PDF needs a password, so it can't be opened here.",
        _ => "This book couldn't be read.",
    };

    /// <summary>One line for each kind of failure, in the order they first happened.</summary>
    public static IReadOnlyList<string> Messages(IEnumerable<ImportError> errors) => errors.Distinct().Select(Message).ToList();

    public static string Adding(int count) => count == 1 ? "Adding a book…" : $"Adding {count} books…";

    public static string NoMatch(string query) => $"No books match “{query.Trim()}”";

    /// <summary>The Narrator label of a book on the shelf.</summary>
    public static string Label(Book book) =>
        string.Join(", ", new[] { book.Title, book.Author, book.PinnedAt != null ? "pinned" : null }.OfType<string>());
}

/// <summary>
/// The typographic cover a book gets when it has none (GeneratedCover.swift), from its title and author.
/// The colours come from the book's id, so a book always has the same ones. The layout is pure: the
/// app passes in how wide a run of text is set at a size, in its own fonts.
/// </summary>
public static class GeneratedCover
{
    public readonly record struct Palette(Rgba Background, Rgba Ink);

    /// <summary>The twelve pairs of the library mockup.</summary>
    public static readonly IReadOnlyList<Palette> Palettes = new (int, int)[]
    {
        (0x22404F, 0xEDE3CF), (0xE6D9C2, 0x5A2F2A), (0x2A2A2E, 0xC9B98F), (0xA8482F, 0xF4E7D2),
        (0x4F5D3F, 0xEFE8D4), (0x5B1A1F, 0xEADAC2), (0xD9CFA8, 0x39452C), (0x3B3550, 0xE5DCCB),
        (0xC49A4A, 0x2C2316), (0x7A2E3A, 0xF1E4D3), (0x1F4A4A, 0xE6E0C8), (0xC7B5A8, 0x3E2C2A),
    }.Select(p => new Palette(Rgba.Hex(p.Item1), Rgba.Hex(p.Item2))).ToList();

    /// <summary>FNV-1a over the id's UTF-8, the same on every launch and on both platforms.</summary>
    public static Palette PaletteFor(string id)
    {
        var hash = 0xcbf29ce484222325UL;
        foreach (var b in System.Text.Encoding.UTF8.GetBytes(id)) hash = unchecked((hash ^ b) * 0x100000001b3UL);
        return Palettes[(int)(hash % (ulong)Palettes.Count)];
    }

    // Proportions of the cover's width, from the mockup.
    public const double Padding = 0.09;
    public const double TitleSize = 0.135;
    public const double AuthorSize = 0.095;
    public const double LineHeight = 1.08;
    const double SmallestTitle = 0.07;
    const double SmallestAuthor = 0.06;
    const double Gap = 0.05;

    public sealed record Lines(double Size, IReadOnlyList<string> Text)
    {
        public bool Equals(Lines? other) => other != null && Size == other.Size && Text.SequenceEqual(other.Text);
        public override int GetHashCode() => HashCode.Combine(Size, Text.Count);
    }

    public sealed record Layout(Lines Title, Lines? Author);

    /// <summary>Measures <c>text</c> set at <c>size</c>: its width.</summary>
    public delegate double Measure(string text, double size);

    /// <summary>The author is placed first, in at most two lines' worth of room, and the title takes what's left.</summary>
    public static Layout LayoutFor(string title, string? author, double width, Measure titleFont, Measure authorFont)
    {
        var inner = width * (1 - 2 * Padding);
        var height = width * 1.5 - 2 * width * Padding;
        author = string.IsNullOrWhiteSpace(author) ? null : author.Trim();
        var authorLines = author == null ? null
            : Fit(author, inner, width * 0.2, width * AuthorSize, width * SmallestAuthor, authorFont);
        var taken = authorLines == null ? 0 : authorLines.Text.Count * authorLines.Size * LineHeight + width * Gap;
        var name = string.IsNullOrWhiteSpace(title) ? "Untitled" : title.Trim();
        return new Layout(Fit(name, inner, height - taken, width * TitleSize, width * SmallestTitle, titleFont), authorLines);
    }

    /// <summary>
    /// Sets text as large as it will go, down to <paramref name="smallest"/>, wrapped at words. A word
    /// wider than the line makes that size fail. Only at the smallest size is a word broken, and only if
    /// it must; text that still won't fit ends in an ellipsis. Prose, unlike a title, is cut after a whole
    /// word, and Chinese and Japanese in it can break between characters even where there are spaces too.
    /// </summary>
    public static Lines Fit(
        string text, double width, double height, double start, double smallest, Measure font,
        double lineHeight = LineHeight, bool isProse = false)
    {
        bool Fits(List<string> lines, double size) => lines.Count * size * lineHeight <= height;
        var size = start;
        while (size > smallest)
        {
            var s = size;
            // One line over is enough to know it doesn't fit.
            var limit = (int)(height / (size * lineHeight)) + 1;
            if (Wrap(text, width, false, isProse, limit, t => font(t, s)) is { } lines && Fits(lines, size))
                return new Lines(size, Balanced(lines, text, width, isProse, t => font(t, s)));
            size *= 0.95;
        }
        size = smallest;
        var room = Math.Max(1, (int)(height / (size * lineHeight)));
        var final = Wrap(text, width, true, isProse, room + 1, t => font(t, smallest)) ?? [text];
        if (final.Count > room)
        {
            final = final.Take(room).ToList();
            var last = final[room - 1];
            while (last.Length > 0 && font(last + "…", size) > width)
            {
                var words = isProse ? ProseWords(last) : [];
                last = words.Count > 1
                    ? string.Concat(words.SkipLast(1).Select((w, i) => i == 0 ? w.Word : w.Joiner + w.Word))
                    : last[..^ElementLength(last)];
            }
            if (isProse) last = last.TrimEnd(' ', '.', ',', ';', ':', '、', '。', '，', '；', '：', '…');
            final[room - 1] = last.TrimEnd() + "…";
        }
        return new Lines(size, final);
    }

    /// <summary>The length of the last text element (a character as a reader sees it), so a surrogate pair is never split.</summary>
    static int ElementLength(string text)
    {
        var starts = StringInfo.ParseCombiningCharacters(text);
        return text.Length - starts[^1];
    }

    /// <summary>The same number of lines, as even as can be: the narrowest width that still wraps to that many.</summary>
    static List<string> Balanced(List<string> lines, string text, double width, bool isProse, Func<string, double> measure)
    {
        if (lines.Count <= 1) return lines;
        var (low, high) = (width / 2, width);
        var best = lines;
        for (var i = 0; i < 12; i++)
        {
            var middle = (low + high) / 2;
            if (Wrap(text, middle, false, isProse, lines.Count + 1, measure) is { } narrower && narrower.Count == lines.Count)
            {
                best = narrower;
                high = middle;
            }
            else low = middle;
        }
        return best;
    }

    /// <summary>
    /// Greedy line breaking at spaces; null when a word is wider than a line and may not be broken. Stops
    /// once there are <paramref name="limit"/> lines, so a long text costs no more than a short one.
    /// </summary>
    static List<string>? Wrap(string text, double width, bool breakingWords, bool isProse, int limit, Func<string, double> measure)
    {
        var lines = new List<string>();
        foreach (var paragraph in text.Split(['\n', '\r'], StringSplitOptions.RemoveEmptyEntries))
        {
            var current = "";
            foreach (var (joiner, word) in isProse ? ProseWords(paragraph) : Words(paragraph))
            {
                if (lines.Count >= limit) return lines;
                var candidate = current.Length == 0 ? word : current + joiner + word;
                if (measure(candidate) <= width)
                {
                    current = candidate;
                    continue;
                }
                if (current.Length > 0)
                {
                    lines.Add(current);
                    current = "";
                }
                if (measure(word) <= width) current = word;
                else if (breakingWords)
                {
                    var elements = StringInfo.GetTextElementEnumerator(word);
                    while (elements.MoveNext())
                    {
                        var character = (string)elements.Current;
                        var next = current + character;
                        if (measure(next) > width && current.Length > 0)
                        {
                            lines.Add(current);
                            current = character;
                        }
                        else current = next;
                    }
                }
                else return null;
            }
            if (current.Length > 0) lines.Add(current);
        }
        return lines.Count == 0 ? [""] : lines;
    }

    /// <summary>Words split at spaces; text with no spaces and some CJK in it splits between characters.</summary>
    static List<(string Joiner, string Word)> Words(string paragraph)
    {
        var spaced = paragraph.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return spaced.Length != 1 || !spaced[0].EnumerateRunes().Any(IsCjk)
            ? spaced.Select(w => (" ", w)).ToList()
            : Elements(spaced[0]).Select(c => ("", c)).ToList();
    }

    static IEnumerable<string> Elements(string text)
    {
        var elements = StringInfo.GetTextElementEnumerator(text);
        while (elements.MoveNext()) yield return (string)elements.Current;
    }

    /// <summary>
    /// Words split at spaces, and at every Chinese or Japanese character inside them. A closing mark stays
    /// with what it follows, and an opening one with what comes next.
    /// </summary>
    static List<(string Joiner, string Word)> ProseWords(string paragraph)
    {
        var words = new List<(string Joiner, string Word)>();
        foreach (var spaced in paragraph.Split(' ', StringSplitOptions.RemoveEmptyEntries))
        {
            var word = new System.Text.StringBuilder();
            var joiner = " ";
            bool isOpen = false, wasCjk = false;
            foreach (var character in Elements(spaced))
            {
                var isCjk = character.EnumerateRunes().Any(IsCjk);
                var isClosing = Closing.Contains(character);
                if (word.Length > 0 && !isOpen && !isClosing && (isCjk || wasCjk))
                {
                    words.Add((joiner, word.ToString()));
                    word.Clear();
                    joiner = "";
                }
                word.Append(character);
                isOpen = Opening.Contains(character);
                wasCjk = isCjk || (isClosing && wasCjk);
            }
            words.Add((joiner, word.ToString()));
        }
        return words;
    }

    static readonly HashSet<string> Closing =
    [
        "、", "。", "，", "．", "！", "？", "：", "；", "」", "』", "）", "】", "》", "〉", "”", "’", "…", "ー",
        ",", ".", "!", "?", ":", ";", ")",
    ];

    static readonly HashSet<string> Opening = ["「", "『", "（", "【", "《", "〈", "“", "‘", "("];

    static bool IsCjk(System.Text.Rune rune) => rune.Value is
        >= 0x3040 and <= 0x30FF or >= 0x3400 and <= 0x4DBF or >= 0x4E00 and <= 0x9FFF
        or >= 0xAC00 and <= 0xD7AF or >= 0xF900 and <= 0xFAFF;
}
