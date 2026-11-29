using System.Text.Json;
using Readme.Core.Formats;
using Readme.Core.Reader;

namespace Readme.Core.Tests;

/// <summary>Ported from BookCapabilitiesTests.swift.</summary>
[TestClass]
public sealed class BookCapabilitiesTests
{
    static readonly BookCapabilities None = new(false, false, false, false, false, false);

    [TestMethod]
    public void EveryCommandButZoomIsThereForAReflowableBook()
    {
        foreach (var command in Enum.GetValues<ReaderCommand>())
        {
            var isZoom = command is ReaderCommand.FitPage or ReaderCommand.FitWidth;
            Assert.AreEqual(!isZoom, BookCapabilities.Reflowable.Allows(command), command.ToString());
        }
    }

    /// <summary>A book of fixed pages zooms with the text size commands, and has fit page and fit width.</summary>
    [TestMethod]
    public void ZoomTakesTheTextSizeCommandsAndFits()
    {
        var zoom = None with { Zoom = true };
        foreach (var command in new[] { ReaderCommand.BiggerText, ReaderCommand.SmallerText, ReaderCommand.FitPage, ReaderCommand.FitWidth })
        {
            Assert.IsTrue(zoom.Allows(command), command.ToString());
            Assert.IsFalse(None.Allows(command), command.ToString());
        }
        Assert.IsTrue(zoom.ZoomsInsteadOfText);
        Assert.IsFalse(BookCapabilities.Reflowable.ZoomsInsteadOfText);
        Assert.AreEqual("Zoom In", ReaderCommand.BiggerText.Title(zoom));
        Assert.AreEqual("Zoom Out", ReaderCommand.SmallerText.Title(zoom));
        Assert.AreEqual("Bigger Text", ReaderCommand.BiggerText.Title(BookCapabilities.Reflowable));
        Assert.AreEqual("Fit Page", ReaderCommand.FitPage.Title(zoom));
    }

    [TestMethod]
    public void FormatCommandsFollowTheirCapability()
    {
        Assert.IsFalse(None.Allows(ReaderCommand.BiggerText));
        Assert.IsFalse(None.Allows(ReaderCommand.SmallerText));
        Assert.IsFalse(None.Allows(ReaderCommand.Find));
        Assert.IsFalse(None.Allows(ReaderCommand.ToggleHighlights));
        var text = None with { TextSettings = true };
        Assert.IsTrue(text.Allows(ReaderCommand.BiggerText) && text.Allows(ReaderCommand.SmallerText));
    }

    [TestMethod]
    public void CommandsEveryBookHasStayWhateverTheFormat()
    {
        foreach (var command in new[] { ReaderCommand.ToggleToc, ReaderCommand.ToggleMarker, ReaderCommand.GoToPage,
                     ReaderCommand.GoToStart, ReaderCommand.GoToEnd, ReaderCommand.GoToMarker, ReaderCommand.ShowLibrary,
                     ReaderCommand.ToggleFullscreen, ReaderCommand.ShowShortcuts })
            Assert.IsTrue(None.Allows(command), command.ToString());
    }

    [TestMethod]
    public void TheBridgeSaysWhatAnEpubOffers()
    {
        using var json = JsonDocument.Parse("""{"search":true,"highlights":true,"textSettings":true,"zoom":false,"timeLeft":true,"spreads":true}""");
        Assert.AreEqual(BookCapabilities.Reflowable, BookCapabilities.From(json.RootElement));
    }

    [TestMethod]
    public void AnythingElseIsNotCapabilities()
    {
        using var partial = JsonDocument.Parse("""{"search":true}""");
        using var empty = JsonDocument.Parse("null");
        Assert.IsNull(BookCapabilities.From(partial.RootElement));
        Assert.IsNull(BookCapabilities.From(empty.RootElement));
    }
}
