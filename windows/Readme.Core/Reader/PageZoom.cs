using System.Globalization;

namespace Readme.Core.Reader;

/// <summary>
/// How a book of fixed pages is zoomed (PageZoom in BookWebView.swift): how many times the size that
/// fits the window its pages are drawn at, and whether that's bigger than the window, so the page pans
/// under the wheel and turns without the curl, whose pictures are of whole pages.
/// </summary>
public sealed record PageZoom(double Factor, bool Pans)
{
    public static PageZoom Fit { get; } = new(1, false);

    /// <summary>Bigger than fit page, so the book has the whole desk (<see cref="BookFrame"/> <c>fillsDesk</c>).</summary>
    public bool IsPastFit => Factor > 1.001;

    /// <summary>What <c>readmeBridge.setZoom</c> is asked for.</summary>
    public sealed record Request(string Argument)
    {
        public static Request ZoomIn { get; } = new("in");
        public static Request ZoomOut { get; } = new("out");
        public static Request FitPage { get; } = new("fit-page");
        public static Request FitWidth { get; } = new("fit-width");
        /// <summary>A multiple of fit page, such as the zoom already chosen, again after the book's resized.</summary>
        public static Request Factor(double factor) => new(factor.ToString(CultureInfo.InvariantCulture));
    }
}
