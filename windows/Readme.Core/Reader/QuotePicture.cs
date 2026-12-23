using System.Text;
using Readme.Core.Layout;
using Readme.Core.Library;
using Readme.Core.Model;

namespace Readme.Core.Reader;

/// <summary>A passage to make a picture of, and the book it's from. <c>Color</c> is null for words that aren't highlighted.</summary>
public sealed record Quote(string Text, string Title, string? Author, HighlightColor? Color)
{
    public static Quote Create(string passage, string title, string? author, HighlightColor? color) =>
        new(Tidy(passage), Tidy(title), Tidy(author ?? "") is { Length: > 0 } name ? name : null, color);

    /// <summary>Line breaks and runs of spaces become one space.</summary>
    static string Tidy(string text) => string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
}

public enum QuoteShape { Square, Tall, Wide }

public static class QuoteShapes
{
    public static (int Width, int Height) Pixels(QuoteShape shape) => shape switch
    {
        QuoteShape.Tall => (1080, 1350),
        QuoteShape.Wide => (1920, 1080),
        _ => (1080, 1080),
    };

    /// <summary>One unit in pixels: the width by the picture's in the mockup, which every other measure goes by.</summary>
    public static double Unit(QuoteShape shape) => Pixels(shape).Width / (shape switch
    {
        QuoteShape.Tall => 384.0,
        QuoteShape.Wide => 512.0,
        _ => 440.0,
    });

    public static string SizeLine(QuoteShape shape) => $"{Pixels(shape).Width} × {Pixels(shape).Height} pixels";
}

/// <summary>The choices in the Quote Picture dialog. <c>Size</c> is the passage's in units, or null for as large as fits.</summary>
public sealed record QuoteLook(Theme Theme, QuoteShape Shape, bool ShowsColor, BookFont Font, double? Size = null);

/// <summary>Where everything goes on a picture of a passage. The same rules as on Mac (QuotePicture.swift).</summary>
public static class QuotePicture
{
    /// <summary>In pixels, from the picture's top left. <c>IsCut</c>: the passage was too long, and ends in "…".</summary>
    public sealed record Layout(
        GeneratedCover.Lines Passage, double PassageTop, string Title, double TitleTop, string? Author, double AuthorTop, bool IsCut);

    // In units.
    public const double Margin = 38;
    public const double TitleSize = 17, TitleLineHeight = 1.25;
    public const double AuthorSize = 15, AuthorLineHeight = 1.3;
    const double Gap = 16;

    /// <summary>As large as a passage is set by itself.</summary>
    const double Automatic = 36;

    /// <summary>The ends of the size slider.</summary>
    public const double Smallest = 14, Most = 72;

    /// <summary>The passage's, as a share of its size.</summary>
    public const double LineHeight = 1.42;

    /// <summary>More than any shape holds at the smallest size, in characters as a reader sees them.</summary>
    const int Characters = 3_000;

    /// <summary>
    /// The passage is set at <paramref name="size"/>, in units, or as near under it as fits. With none
    /// it's as large as fits, within reason.
    /// </summary>
    public static Layout LayoutFor(
        Quote quote, QuoteShape shape, GeneratedCover.Measure passageFont, GeneratedCover.Measure titleFont,
        GeneratedCover.Measure authorFont, double? size = null)
    {
        var unit = QuoteShapes.Unit(shape);
        var (width, height) = QuoteShapes.Pixels(shape);
        var inner = width - 2 * Margin * unit;
        var top = Margin * unit;
        var authorTop = height - Margin * unit - (quote.Author == null ? 0 : AuthorSize * AuthorLineHeight * unit);
        var titleTop = authorTop - TitleSize * TitleLineHeight * unit;
        var room = titleTop - Gap * unit - top;

        var passage = GeneratedCover.Fit(
            First(quote.Text, Characters), inner, room, Math.Clamp(size ?? Automatic, Smallest, Most) * unit, Smallest * unit, passageFont, LineHeight, isProse: true);
        var isCut = Letters(string.Concat(passage.Text)) != Letters(quote.Text);
        if (isCut && !passage.Text[^1].EndsWith('…'))
            passage = passage with { Text = [.. passage.Text.SkipLast(1), passage.Text[^1] + "…"] };
        var used = passage.Text.Count * passage.Size * LineHeight;
        return new Layout(
            passage, top + (room - used) / 2,
            Line(quote.Title, inner, TitleSize * unit, titleFont), titleTop,
            quote.Author == null ? null : Line(quote.Author, inner, AuthorSize * unit, authorFont), authorTop, isCut);
    }

    /// <summary>The largest size, in units, that the whole passage fits at.</summary>
    public static double Largest(Quote quote, QuoteShape shape, GeneratedCover.Measure passageFont) =>
        LayoutFor(quote, shape, passageFont, (_, _) => 0, (_, _) => 0, Most).Passage.Size / QuoteShapes.Unit(shape);

    /// <summary>The text on one line, ending in an ellipsis if it's too wide.</summary>
    static string Line(string text, double width, double size, GeneratedCover.Measure font) =>
        GeneratedCover.Fit(text, width, size, size, size, font, lineHeight: 1, isProse: true).Text[0];

    static string First(string text, int count)
    {
        if (text.Length <= count) return text;
        var elements = System.Globalization.StringInfo.GetTextElementEnumerator(text);
        for (var i = 0; i <= count; i++)
            if (!elements.MoveNext()) return text;
        return text[..elements.ElementIndex];
    }

    static string Letters(string text) => text.Replace(" ", "");

    /// <summary>By the first letter, as a browser decides it. Hebrew, Arabic and the scripts beside them.</summary>
    public static bool IsRightToLeft(string text)
    {
        foreach (var rune in text.EnumerateRunes())
            if (Rune.IsLetter(rune))
                return rune.Value is >= 0x0590 and <= 0x08FF or >= 0xFB1D and <= 0xFDFF or >= 0xFE70 and <= 0xFEFF;
        return false;
    }

    /// <summary>"&lt;title&gt; quote.png", without what a file name can't have on either platform.</summary>
    public static string FileName(string title)
    {
        // Path.GetInvalidFileNameChars would do on Windows only.
        var spaced = new string(title.Select(c => char.IsControl(c) || "/\\:*?\"<>|".Contains(c) ? ' ' : c).ToArray());
        var name = string.Join(' ', spaced.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).TrimStart('.', ' ');
        // Well short of the 260 characters the share menu takes for a whole path.
        while (Encoding.UTF8.GetByteCount(name) > 120)
            name = name[..System.Globalization.StringInfo.ParseCombiningCharacters(name)[^1]];
        name = name.Trim();
        return name.Length == 0 ? "Quote.png" : $"{name} quote.png";
    }
}
