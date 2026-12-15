using System.Text.Json;
using Readme.Core.Reader;

namespace Readme.Core.Formats;

/// <summary>
/// What the reader offers for the open book's format, as its web adapter says (BookCapabilities.swift;
/// <c>bookInfo()</c> <c>capabilities</c>, matching <c>formats.json</c>). Controls go by these, never by the
/// format's name.
/// </summary>
public sealed record BookCapabilities(bool Search, bool Highlights, bool TextSettings, bool Zoom, bool TimeLeft, bool Spreads)
{
    /// <summary>
    /// A book of flowing text, such as an EPUB: everything Readme has always offered. Also what's assumed
    /// before a book has said.
    /// </summary>
    public static BookCapabilities Reflowable { get; } = new(true, true, true, false, true, true);

    /// <summary>Whether the text size commands zoom the pages instead, as for a PDF, whose text has no size of its own to change.</summary>
    public bool ZoomsInsteadOfText => Zoom && !TextSettings;

    /// <summary>Whether <paramref name="command"/> makes sense for the book. Commands about the book as a whole always do.</summary>
    public bool Allows(ReaderCommand command) => command switch
    {
        ReaderCommand.BiggerText or ReaderCommand.SmallerText => TextSettings || Zoom,
        ReaderCommand.FitPage or ReaderCommand.FitWidth => Zoom,
        ReaderCommand.Find => Search,
        ReaderCommand.ToggleHighlights => Highlights,
        _ => true,
    };

    /// <summary>Read from <c>bookInfo()</c>'s <c>capabilities</c>, or null if that isn't an object of six true-or-false fields.</summary>
    public static BookCapabilities? From(JsonElement element)
    {
        if (element.ValueKind != JsonValueKind.Object) return null;
        bool? Flag(string name) =>
            element.TryGetProperty(name, out var value) && value.ValueKind is JsonValueKind.True or JsonValueKind.False
                ? value.GetBoolean() : null;
        return Flag("search") is { } search && Flag("highlights") is { } highlights && Flag("textSettings") is { } text
            && Flag("zoom") is { } zoom && Flag("timeLeft") is { } timeLeft && Flag("spreads") is { } spreads
            ? new BookCapabilities(search, highlights, text, zoom, timeLeft, spreads)
            : null;
    }
}
