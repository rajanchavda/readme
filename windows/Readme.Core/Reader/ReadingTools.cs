using System.Globalization;
using System.Text.RegularExpressions;
using Readme.Core.Model;

namespace Readme.Core.Reader;

/// <summary>
/// Whether the reader has moved the mouse lately, which is when the toolbar shows (IdleTimer.swift).
/// Times are in seconds, from any one clock.
/// </summary>
public sealed class IdleTimer
{
    public double Delay { get; init; } = 1.6;
    double? _lastActivity;

    public void Activity(double time) => _lastActivity = time;

    /// <summary>Asleep at once, as when the mouse leaves the window.</summary>
    public void Sleep() => _lastActivity = null;

    /// <summary>Not <c>time - last</c>, which can fall a rounding error short of the delay when it's up.</summary>
    public bool IsAwake(double time) => _lastActivity is { } last && time < last + Delay;
}

/// <summary>How far the reader has got with one entry of the contents.</summary>
public enum TocState { Read, Current, Unread }

/// <summary>Which entries of the contents are read, being read, and ahead (TOCProgress.swift).</summary>
public static class TocProgress
{
    /// <summary>A spread that starts where a chapter does can be reported a hair before it.</summary>
    const double Tolerance = 1e-9;

    /// <summary>
    /// <paramref name="fraction"/> is where the visible spread starts. The current entry is the last
    /// one, in the contents' order, that starts there or before. Before the first entry nothing is
    /// current. An entry with no place in the book is never current.
    /// </summary>
    public static TocState[] States(IReadOnlyList<TocEntry> entries, double fraction)
    {
        var current = -1;
        for (var i = 0; i < entries.Count; i++)
            if (entries[i].Fraction is { } start && start <= fraction + Tolerance) current = i;
        if (current < 0) return entries.Select(_ => TocState.Unread).ToArray();
        return Enumerable.Range(0, entries.Count)
            .Select(i => i < current ? TocState.Read : i == current ? TocState.Current : TocState.Unread).ToArray();
    }
}

/// <summary>
/// One place the searched words were found (Search.swift): where, the words around it, and the page
/// and chapter it's in. <see cref="Page"/> is the match's own page.
/// </summary>
public sealed record SearchMatch
{
    public required string Cfi { get; init; }
    public required string Pre { get; init; }
    public required string Match { get; init; }
    public required string Post { get; init; }
    public required int Page { get; init; }
    public string? Chapter { get; init; }
    /// <summary>The page's printed number, such as "iii", when the book gives one that isn't just <see cref="Page"/>.</summary>
    public string? PageLabel { get; init; }
}

/// <summary>What a search found, in book order. <see cref="IsCapped"/>: it stopped at the limit with more to find.</summary>
public sealed record SearchOutcome(IReadOnlyList<SearchMatch> Matches, bool IsCapped);

/// <summary>What the search box says about a search.</summary>
public static class SearchResults
{
    /// <summary>Fewer characters than this search nothing, as one letter is on nearly every page.</summary>
    public const int MinimumLength = 2;
    /// <summary>The most matches listed. Past this, the reader types more to narrow it down.</summary>
    public const int Limit = 500;

    public static bool IsSearchable(string query) => query.Trim().Length >= MinimumLength;

    public static string CountText(SearchOutcome outcome, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        var count = outcome.Matches.Count;
        if (outcome.IsCapped) return $"{count.ToString("N0", culture)}+ matches, type more to narrow it down";
        return count switch
        {
            0 => "No matches",
            1 => "1 match",
            _ => $"{count.ToString("N0", culture)} matches",
        };
    }

    /// <summary>The page, by its printed number if it has one, and chapter, as a row shows them beside the match.</summary>
    public static string Detail(SearchMatch match)
    {
        var chapter = match.Chapter?.Trim();
        var page = match.PageLabel ?? match.Page.ToString(CultureInfo.InvariantCulture);
        return string.IsNullOrEmpty(chapter) ? page : $"{page} · {chapter}";
    }

    /// <summary>The most of what comes before a match that a row shows, so the match stays in view.</summary>
    public const int PreLength = 32;

    /// <summary>What a row shows before the match: the end of it, from a word's start, after an ellipsis.</summary>
    public static string ShortPre(string pre)
    {
        if (pre.Length <= PreLength) return pre;
        var tail = pre[^PreLength..];
        var space = tail.IndexOf(' ');
        return "…" + (space < 0 ? "" : tail[space..]);
    }
}

/// <summary>What a page number typed into the go-to-page field means (GoToPage in GoToPageField.swift).</summary>
public static partial class GoToPage
{
    [GeneratedRegex("^-?[0-9]+$")]
    private static partial Regex WholeNumber();

    /// <summary>
    /// The typed page. A number outside the book means the nearest page in it; null if it isn't a whole
    /// number. A book whose pages have printed labels (a PDF's "iii", "12") goes by them first,
    /// ignoring case, so "7" is the page printed 7; other text is a page counted from the first.
    /// </summary>
    public static int? Page(string typed, int pageCount, IReadOnlyList<string>? labels = null)
    {
        var text = typed.Trim();
        if (pageCount > 0 && text.Length > 0 && labels != null)
        {
            for (var i = 0; i < labels.Count && i < pageCount; i++)
                if (string.Equals(labels[i], text, StringComparison.OrdinalIgnoreCase)) return i + 1;
        }
        if (pageCount <= 0 || !WholeNumber().IsMatch(text)) return null;
        // Too long for an int is still a number, past one end or the other.
        var number = int.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n)
            ? n : text.StartsWith('-') ? 1 : pageCount;
        return Math.Clamp(number, 1, pageCount);
    }

    /// <summary>Where the typed page begins, as a fraction of the book.</summary>
    public static double? Fraction(string typed, int pageCount) =>
        Page(typed, pageCount) is { } page ? (double)(page - 1) / pageCount : null;

    /// <summary>
    /// What the empty field shows, such as "214 of 1,240". A page with a printed number of its own,
    /// <paramref name="label"/>, has that first, as it's what the field takes: "7 (11 of 14)".
    /// </summary>
    public static string Placeholder(int page, int pageCount, CultureInfo? culture = null, string? label = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        var count = $"{page.ToString("N0", culture)} of {pageCount.ToString("N0", culture)}";
        return label != null ? $"{label} ({count})" : count;
    }
}

/// <summary>How much of the chapter is left, as the toolbar says it (TimeLeft in ReaderToolbar.swift).</summary>
public static class ChapterTimeLeft
{
    public static string Text(double minutes)
    {
        if (minutes < 1) return "Under a minute left in chapter";
        var whole = (int)Math.Round(minutes, MidpointRounding.AwayFromZero);
        if (whole < 60) return $"{whole} min left in chapter";
        var (hours, rest) = Math.DivRem(whole, 60);
        return rest == 0 ? $"{hours} hr left in chapter" : $"{hours} hr {rest} min left in chapter";
    }
}

/// <summary>
/// What the shortcuts panel lists (ShortcutsHelp.swift), with Windows' key names: every reader command
/// and the keys that aren't commands, in groups, each with its keys and a few words.
/// </summary>
public static class ShortcutsHelp
{
    public sealed record Row(string[] Keys, string Description)
    {
        public bool Equals(Row? other) => other is not null && Description == other.Description && Keys.SequenceEqual(other.Keys);
        public override int GetHashCode() => HashCode.Combine(Description, string.Join("|", Keys));
    }

    public sealed record Section(string Title, Row[] Rows);

    /// <summary>The panel's two columns, left then right.</summary>
    public static readonly Section[][] Columns =
    [
        [
            new("Reading", [
                new(["Right", "Space"], "Next page"),
                new(["Left"], "Previous page"),
                RowFor(ReaderCommand.BiggerText),
                RowFor(ReaderCommand.SmallerText),
                RowFor(ReaderCommand.FitPage),
                RowFor(ReaderCommand.FitWidth),
                // While the highlight bar shows, over selected words or a highlight.
                new(["1", "4"], "Pick a highlight colour, 1 to 4"),
            ]),
            new("Moving Around", [
                RowFor(ReaderCommand.GoToStart),
                RowFor(ReaderCommand.GoToEnd),
                RowFor(ReaderCommand.GoToPage),
                RowFor(ReaderCommand.Find),
                RowFor(ReaderCommand.ToggleMarker),
                RowFor(ReaderCommand.GoToMarker),
            ]),
        ],
        [
            new("Panels", [
                RowFor(ReaderCommand.ToggleToc),
                RowFor(ReaderCommand.ToggleHighlights),
                RowFor(ReaderCommand.ShowLibrary),
                new(["Ctrl+O"], "Open a book"),
            ]),
            new("Window", [
                RowFor(ReaderCommand.ToggleFullscreen),
                new(["Esc"], "Close a panel or leave full screen"),
                RowFor(ReaderCommand.ShowShortcuts),
            ]),
            // On the shelf, where the reader's commands are put away.
            new("Library", [
                new(["Ctrl+F"], "Search the library"),
                new(["Esc"], "Clear the search"),
            ]),
        ],
    ];

    public static IEnumerable<Section> Sections => Columns.SelectMany(c => c);

    /// <summary>A command's row: its shortcut, then any plain key that stands in for it.</summary>
    public static Row RowFor(ReaderCommand command) =>
        new([command.Shortcut().Label, .. PlainKeys(command)], Description(command));

    public static string Description(ReaderCommand command) => command switch
    {
        ReaderCommand.BiggerText => "Bigger text, or zoom in on a page",
        ReaderCommand.SmallerText => "Smaller text, or zoom out",
        ReaderCommand.FitPage => "Fit the page to the window",
        ReaderCommand.FitWidth => "Fit the page to the window's width",
        ReaderCommand.ToggleToc => "Show or hide the contents",
        ReaderCommand.ToggleHighlights => "Show or hide your highlights",
        ReaderCommand.ToggleMarker => "Mark or unmark this page",
        ReaderCommand.ToggleFullscreen => "Full screen",
        ReaderCommand.ShowLibrary => "Show the library",
        ReaderCommand.GoToStart => "Go to the start",
        ReaderCommand.GoToEnd => "Go to the end",
        ReaderCommand.GoToPage => "Go to a page number",
        ReaderCommand.GoToMarker => "Go to the marked page",
        ReaderCommand.Find => "Find in the book",
        ReaderCommand.ShowShortcuts => "Show these shortcuts",
        _ => throw new ArgumentOutOfRangeException(nameof(command)),
    };

    /// <summary>The keys without modifiers that <see cref="ReaderCommands.FromKey"/> takes for the command.</summary>
    public static string[] PlainKeys(ReaderCommand command) => command switch
    {
        ReaderCommand.GoToStart => ["Home"],
        ReaderCommand.GoToEnd => ["End"],
        ReaderCommand.ToggleFullscreen => ["F"],
        ReaderCommand.ShowShortcuts => ["?"],
        _ => [],
    };
}

/// <summary>The keys that pick a colour while the highlight bar shows: 1 to 4, in the dots' order
/// (HighlightBar.color). Shift is let through, as an AZERTY keyboard needs it for a digit.</summary>
public static class HighlightKeys
{
    public static HighlightColor? ColorOf(string key, Modifiers modifiers) =>
        (modifiers & ~Modifiers.Shift) != Modifiers.None ? null : key switch
        {
            "1" => HighlightColor.Yellow,
            "2" => HighlightColor.Green,
            "3" => HighlightColor.Blue,
            "4" => HighlightColor.Pink,
            _ => null,
        };
}

/// <summary>The reading tools' colours (from ReaderWindowController.swift and ReaderToolbar.swift).</summary>
public static class ToolColors
{
    /// <summary>A highlight colour's shade on the theme's page, drawn there at 30% strength (HighlightColor.swift).</summary>
    public static string Highlight(HighlightColor color, Theme theme) => (color, theme) switch
    {
        (HighlightColor.Green, Theme.Sepia) => "#3f9e58",
        (HighlightColor.Green, Theme.Night) => "#4fae6a",
        (HighlightColor.Green, _) => "#4fb36a",
        (HighlightColor.Blue, Theme.Sepia) => "#3a86c8",
        (HighlightColor.Blue, Theme.Night) => "#4a9be0",
        (HighlightColor.Blue, _) => "#3d8fd1",
        (HighlightColor.Pink, Theme.Sepia) => "#d9487a",
        (HighlightColor.Pink, Theme.Night) => "#e0668f",
        (HighlightColor.Pink, _) => "#e8618c",
        (_, Theme.Sepia) => "#e39a00",
        (_, Theme.Night) => "#d9a63a",
        _ => "#f2c744",
    };

    /// <summary>A picked search match's glow: a purple, which no highlight can have, so it's never taken for one.</summary>
    public static string Glow(Theme theme) => theme switch
    {
        Theme.Sepia => "#7a3fc4",
        Theme.Night => "#a87bf0",
        _ => "#8a4fd0",
    };

    static byte Channel(double share) => (byte)Math.Round(share * 255);

    /// <summary>The reading marker's ribbon: a muted red, softer on the night page.</summary>
    public static Rgba Ribbon(Theme theme) => theme switch
    {
        Theme.Sepia => new(Channel(0.62), Channel(0.24), Channel(0.18)),
        Theme.Night => new(Channel(0.62), Channel(0.34), Channel(0.32)),
        _ => new(Channel(0.69), Channel(0.23), Channel(0.20)),
    };

    /// <summary>The toolbar's ground, and the fields' and panels' that share its look.</summary>
    public static Rgba Chrome(Theme theme) => theme == Theme.Night ? new(70, 70, 74, 0.72) : new(40, 34, 28, 0.72);

    public static Rgba ChromeInk(Theme theme) => theme == Theme.Night ? Rgba.Hex(0xE6E3DB) : Rgba.Hex(0xF5EFE2);
}

/// <summary>Where the floating pieces go (HighlightBar.frame and MarkerRibbon.frame), from the top left.</summary>
public static class ToolPlacement
{
    /// <summary>The bar's width over selected words, and over a highlight, which adds Remove.</summary>
    public const double AddBarWidth = 258, EditBarWidth = 330;
    public const double BarHeight = 30, BarGap = 8;
    public const double RibbonWidth = 14, RibbonHeight = 36, RibbonInset = 34, RibbonNotch = 6;

    /// <summary>The highlight bar for words at <paramref name="target"/>: centred above them, or below if there's no room, kept inside.</summary>
    public static Box HighlightBar(Box target, Box bounds, bool isEditing)
    {
        const double inset = 8;
        var width = isEditing ? EditBarWidth : AddBarWidth;
        var x = target.X + target.Width / 2 - width / 2;
        x = Math.Min(Math.Max(x, bounds.X + inset), bounds.Right - width - inset);
        var y = target.Y - BarGap - BarHeight;
        if (y < bounds.Y + inset) y = target.Bottom + BarGap;
        y = Math.Min(Math.Max(y, bounds.Y + inset), bounds.Bottom - BarHeight - inset);
        return new Box(x, y, width, BarHeight);
    }

    /// <summary>The ribbon hangs from the top of the right-hand page, or the one page, <see cref="RibbonInset"/> in from its outer edge.</summary>
    public static Box Ribbon(Box book) =>
        new(Math.Round(book.Right - RibbonInset - RibbonWidth), Math.Round(book.Y), RibbonWidth, RibbonHeight);
}
