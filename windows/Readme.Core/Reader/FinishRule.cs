using Readme.Core.Model;

namespace Readme.Core.Reader;

/// <summary>
/// When reading finishes a book (FinishRule.swift): turning pages across 95%, or onto the last spread.
/// Most books end in notes and an index nobody reads, so the very last page would leave most of them
/// unfinished. Jumps never count, and nor does turning on from above the line, so a book marked as not
/// finished at 97% isn't finished again by the next page.
/// </summary>
public static class FinishRule
{
    public const double Threshold = 0.95;

    /// <summary>
    /// Whether moving from <paramref name="previous"/> to <paramref name="location"/> finishes the book.
    /// <paramref name="byTurning"/> is false for any jump: the contents, Go to Page, the End key, a
    /// link, the marker, a search result.
    /// </summary>
    public static bool Finishes(ReaderLocation? previous, ReaderLocation location, bool byTurning)
    {
        if (!byTurning || previous == null) return false;
        var crossesLine = previous.Fraction < Threshold && !previous.IsAtEnd
            && (location.Fraction >= Threshold || location.IsAtEnd);
        var reachesEnd = !previous.IsAtEnd && location.IsAtEnd;
        return crossesLine || reachesEnd;
    }
}
