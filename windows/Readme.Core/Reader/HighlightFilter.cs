using Readme.Core.Model;

namespace Readme.Core.Reader;

/// <summary>
/// Which of a book's highlights are listed (HighlightFilter.swift): those in one colour, or all of
/// them with null.
/// </summary>
public readonly record struct HighlightFilter(HighlightColor? Color)
{
    /// <summary>The colours these are in, in the order colours are always shown.</summary>
    public static IReadOnlyList<HighlightColor> Used(IReadOnlyList<Highlight> highlights) =>
        [.. Enum.GetValues<HighlightColor>().Where(color => highlights.Any(h => h.Color == color))];

    /// <summary>Whether there's anything to tell apart: with one colour or none, there's nothing to choose.</summary>
    public static bool IsUseful(IReadOnlyList<Highlight> highlights) => Used(highlights).Count > 1;

    public IReadOnlyList<Highlight> Shown(IReadOnlyList<Highlight> highlights)
    {
        if (Color is not { } color) return highlights;
        return [.. highlights.Where(h => h.Color == color)];
    }

    /// <summary>
    /// The filter for a changed list: back to all when its colour isn't used any more, or is the only
    /// one, so the list never looks empty or short with no filter there to say why.
    /// </summary>
    public HighlightFilter Updated(IReadOnlyList<Highlight> highlights) =>
        Color is { } color && !(IsUseful(highlights) && Used(highlights).Contains(color)) ? new(null) : this;
}
