using Readme.Core.Reader;

namespace Readme.Core.Tests;

/// <summary>Ported from BookSchemeTests.swift.</summary>
[TestClass]
public sealed class BookReadTests
{
    [TestMethod]
    public void NoQueryReadsTheWholeBook()
    {
        Assert.AreEqual(BookReadKind.Whole, BookRead.Parse("").Kind);
        Assert.AreEqual(BookReadKind.Whole, BookRead.Parse("?").Kind);
        Assert.AreEqual(BookReadKind.Whole, BookRead.Parse(null).Kind);
    }

    [TestMethod]
    public void LengthAsksForTheSize() =>
        Assert.AreEqual(BookReadKind.Length, BookRead.Parse("?length").Kind);

    [TestMethod]
    public void RangeIsHalfOpenLikeBlobSlice()
    {
        Assert.AreEqual(new BookRead(BookReadKind.Range, 2, 7), BookRead.Parse("?from=2&to=7"));
        Assert.AreEqual(new BookRead(BookReadKind.Range, 2, 7), BookRead.Parse("?to=7&from=2"));
        Assert.AreEqual(new BookRead(BookReadKind.Range, 0, 0), BookRead.Parse("?from=0&to=0"));
    }

    [TestMethod]
    public void BadRangesAreRefused()
    {
        foreach (var query in new[] { "?from=7&to=2", "?from=2", "?to=2", "?from=-1&to=2", "?from=a&to=2", "?from=1.5&to=2", "?nonsense=1" })
            Assert.AreEqual(BookReadKind.Invalid, BookRead.Parse(query).Kind, query);
    }

    [TestMethod]
    public void RangeIsClampedToTheFile()
    {
        Assert.AreEqual((2L, 7L), new BookRead(BookReadKind.Range, 2, 7).Clamp(100));
        Assert.AreEqual((90L, 100L), new BookRead(BookReadKind.Range, 90, 200).Clamp(100));
        Assert.AreEqual((100L, 100L), new BookRead(BookReadKind.Range, 150, 200).Clamp(100));
    }
}
