namespace Readme.Core.Layout;

/// <summary>Which chips are on the row and which are in its More menu, by their place in the row: All at 0, then the rest.</summary>
public sealed record ChipFit(IReadOnlyList<int> Visible, IReadOnlyList<int> Overflow);

/// <summary>
/// How the chip row shares the search's line (ChipRowLayout.swift): as many chips as fit, then a More
/// chip for the rest, and + always after them.
/// </summary>
public static class ChipRowLayout
{
    public const double Gap = 8;
    /// <summary>Where the row starts.</summary>
    public const double Leading = 88;
    /// <summary>Between the row's end and the search.</summary>
    public const double SearchGap = 16;

    /// <summary>
    /// The chips that fit in <paramref name="available"/>, given each one's width, with room kept for +
    /// (<paramref name="addWidth"/>) and, when some don't fit, the More chip (<paramref name="moreWidth"/>).
    /// All always stays, and the active chip is swapped in for the last one that fits when it doesn't
    /// fit itself.
    /// </summary>
    public static ChipFit Fit(IReadOnlyList<double> widths, int active, double available, double moreWidth, double addWidth)
    {
        var all = Enumerable.Range(0, widths.Count).ToList();
        var whole = widths.Sum(w => w + Gap) + addWidth;
        if (whole <= available) return new ChipFit(all, []);

        var budget = available - addWidth - moreWidth - 2 * Gap;
        var visible = new List<int>();
        double used = 0;
        foreach (var index in all)
        {
            var width = widths[index] + Gap;
            if (index > 0 && used + width > budget) break;
            visible.Add(index);
            used += width;
        }
        if (!visible.Contains(active) && visible.Count > 1) visible[^1] = active;
        return new ChipFit(visible, all.Where(i => !visible.Contains(i)).ToList());
    }
}
