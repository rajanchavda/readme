namespace Readme.Core.Reader;

/// <summary>
/// What the reader says about a book with no text to search or highlight, such as a PDF of scanned
/// pages (ScanNotice.swift on the Mac): once for each book while the app runs, as it opens.
/// </summary>
public sealed class ScanNotice
{
    public const string Text = "This PDF is scanned pages, so it has no text to search or highlight.";

    /// <summary>The one the app keeps while it runs.</summary>
    public static ScanNotice Shared { get; } = new();

    readonly HashSet<string> _said = [];
    readonly Lock _lock = new();

    /// <summary>
    /// Whether to say it now, for the book known by <paramref name="key"/>, as it opens: only for a
    /// book that says it has no text, and only the first time.
    /// </summary>
    public bool ShouldSay(bool? hasText, string key)
    {
        if (hasText != false) return false;
        lock (_lock) return _said.Add(key);
    }
}
