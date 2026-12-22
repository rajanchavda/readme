using Readme.Core.Model;
using Readme.Core.Reader;

namespace Readme.Core.Tests;

/// <summary>Ported from HighlightsSidebarTests in HighlightWindowTests.swift: what the filter lists.</summary>
[TestClass]
public sealed class HighlightFilterTests
{
    static Highlight[] Marks(params HighlightColor[] colors) => colors
        .Select((color, place) => Highlight.Create($"epubcfi(/6/{place * 2 + 2}!/4,/1:0,/1:4)", $"words {place}", place / 10.0, color: color))
        .ToArray();

    const HighlightColor Yellow = HighlightColor.Yellow, Green = HighlightColor.Green, Pink = HighlightColor.Pink;

    [TestMethod]
    public void TheFilterOffersOnlyColoursInUse()
    {
        CollectionAssert.AreEqual(new[] { Yellow, Pink }, HighlightFilter.Used(Marks(Pink, Yellow, Pink)).ToArray());
        Assert.IsTrue(HighlightFilter.IsUseful(Marks(Pink, Yellow)));
        Assert.IsFalse(HighlightFilter.IsUseful(Marks(Yellow, Yellow)));
        Assert.IsFalse(HighlightFilter.IsUseful([]));
    }

    [TestMethod]
    public void AColourShowsOnlyItsRows()
    {
        var all = Marks(Yellow, Pink, Green, Pink);
        CollectionAssert.AreEqual(new[] { all[1], all[3] }, new HighlightFilter(Pink).Shown(all).ToArray());
        CollectionAssert.AreEqual(all, new HighlightFilter(null).Shown(all).ToArray());
    }

    [TestMethod]
    public void LosingTheLastOfAColourShowsAll()
    {
        Assert.AreEqual(new HighlightFilter(null), new HighlightFilter(Pink).Updated(Marks(Yellow, Green)));
        Assert.AreEqual(new HighlightFilter(null), new HighlightFilter(Pink).Updated([]));
    }

    [TestMethod]
    public void TheFilterStaysWhenTheListChanges()
    {
        Assert.AreEqual(new HighlightFilter(Pink), new HighlightFilter(Pink).Updated(Marks(Yellow, Pink, Pink)));
        // Only pink is left: there's nothing to filter, and nothing hidden.
        Assert.AreEqual(new HighlightFilter(null), new HighlightFilter(Pink).Updated(Marks(Pink)));
    }
}
