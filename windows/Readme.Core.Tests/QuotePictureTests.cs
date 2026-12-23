using System.Globalization;
using Readme.Core.Library;
using Readme.Core.Reader;

namespace Readme.Core.Tests;

/// <summary>What a quote picture says and where each part goes: QuotePictureTests.swift, with a fixed-width stand-in font.</summary>
[TestClass]
public sealed class QuotePictureTests
{
    static readonly GeneratedCover.Measure Mono = (text, size) => new StringInfo(text).LengthInTextElements * size * 0.45;
    static readonly double Unit = QuoteShapes.Unit(QuoteShape.Square);

    static Quote Of(string passage, string title = "Moby-Dick", string? author = "Herman Melville") =>
        Quote.Create(passage, title, author, null);

    static QuotePicture.Layout Lay(Quote quote, QuoteShape shape = QuoteShape.Square) =>
        QuotePicture.LayoutFor(quote, shape, Mono, Mono, Mono);

    static string Words(int count)
    {
        string[] some = ["Some", "years", "ago", "never", "mind", "how", "long", "precisely", "having", "little"];
        return string.Join(" ", Enumerable.Range(0, count).Select(i => some[i % some.Length]));
    }

    static string Repeat(string text, int count) => string.Concat(Enumerable.Repeat(text, count));

    [TestMethod]
    public void ShapesHaveTheirSizes()
    {
        CollectionAssert.AreEqual(new[] { (1080, 1080), (1080, 1350), (1920, 1080) },
            Enum.GetValues<QuoteShape>().Select(QuoteShapes.Pixels).ToArray());
        Assert.AreEqual(3.75, QuoteShapes.Unit(QuoteShape.Wide));
        Assert.AreEqual("1080 × 1080 pixels", QuoteShapes.SizeLine(QuoteShape.Square));
    }

    [TestMethod]
    public void TextIsTidied()
    {
        Assert.AreEqual("Call me Ishmael.", Of("  Call me\r\n\n  Ishmael. ").Text);
        Assert.AreEqual("a b", Of("a\u00a0 b").Text);
        Assert.IsNull(Of("a", author: " ").Author);
        Assert.AreEqual("Moby Dick", Of("a", title: " Moby\nDick ").Title);
    }

    [TestMethod]
    public void AShortPassageIsSetLarge()
    {
        var layout = Lay(Of("Call me Ishmael."));
        Assert.AreEqual(36 * Unit, layout.Passage.Size);
        CollectionAssert.AreEqual(new[] { "Call me Ishmael." }, layout.Passage.Text.ToArray());
        Assert.IsFalse(layout.IsCut);
    }

    [TestMethod]
    public void ALongerPassageIsSmaller()
    {
        var layout = Lay(Of(Words(90)));
        Assert.IsTrue(layout.Passage.Size > 14 * Unit && layout.Passage.Size < 36 * Unit);
        Assert.AreEqual(Words(90), string.Join(" ", layout.Passage.Text));
        Assert.IsFalse(layout.IsCut);
    }

    [TestMethod]
    public void APassageTooLongEndsAfterAWord()
    {
        var layout = Lay(Of(Repeat("whale ", 4_000)));
        Assert.AreEqual(14 * Unit, layout.Passage.Size);
        Assert.IsTrue(layout.IsCut);
        StringAssert.EndsWith(layout.Passage.Text[^1], "whale…");
    }

    [TestMethod]
    [DataRow("."), DataRow(","), DataRow(";"), DataRow("。")]
    public void ACutAfterAFullStopHasOnlyTheEllipsis(string mark)
    {
        var layout = Lay(Of(Repeat($"whale{mark} ", 1_000)));
        Assert.IsTrue(layout.IsCut);
        StringAssert.EndsWith(layout.Passage.Text[^1], "whale…");
    }

    /// <summary>A real font's measuring is slow, so what a long passage costs is how often it's measured.</summary>
    [TestMethod]
    public void ALongPassageIsMeasuredNoMoreThanItMustBe()
    {
        var measured = 0;
        double Counting(string text, double size) { measured++; return Mono(text, size); }
        QuotePicture.LayoutFor(Of(Repeat("whale ", 40_000)), QuoteShape.Square, Counting, Counting, Counting);
        Assert.IsTrue(measured < 5_000, $"measured {measured} times");
    }

    [TestMethod]
    public void AChosenSizeIsUsedIfItFits()
    {
        double Size(string text, double chosen) =>
            QuotePicture.LayoutFor(Of(text), QuoteShape.Square, Mono, Mono, Mono, chosen).Passage.Size / Unit;
        Assert.AreEqual(20, Size("Call me Ishmael.", 20), 1e-9);
        Assert.AreEqual(40, Size("Call me Ishmael.", 40), 1e-9);
        Assert.AreEqual(14, Size("Call me Ishmael.", 5), 1e-9);
        Assert.AreEqual(72, Size("Go.", 500), 1e-9);
        var both = QuotePicture.LayoutFor(Of(Words(90)), QuoteShape.Square, Mono, Mono, Mono, 60);
        Assert.IsTrue(!both.IsCut && both.Passage.Size < 60 * Unit);
    }

    [TestMethod]
    public void TheLargestSizeIsTheLargestThatFits()
    {
        Assert.AreEqual(72, QuotePicture.Largest(Of("Go."), QuoteShape.Square, Mono), 1e-9);
        Assert.AreEqual(14, QuotePicture.Largest(Of(Words(4_000)), QuoteShape.Square, Mono), 1e-9);
        var largest = QuotePicture.Largest(Of(Words(90)), QuoteShape.Square, Mono);
        Assert.IsTrue(largest is > 14 and < 36);
        for (var size = 14.0; size <= largest; size += 0.5)
            Assert.IsFalse(QuotePicture.LayoutFor(Of(Words(90)), QuoteShape.Square, Mono, Mono, Mono, size).IsCut);
    }

    [TestMethod]
    public void EverythingIsInsideTheMargins()
    {
        foreach (var shape in Enum.GetValues<QuoteShape>())
            foreach (var count in new[] { 3, 60, 4_000 })
            {
                var unit = QuoteShapes.Unit(shape);
                var (width, height) = QuoteShapes.Pixels(shape);
                var layout = Lay(Of(Words(count)), shape);
                foreach (var line in layout.Passage.Text)
                    Assert.IsTrue(Mono(line, layout.Passage.Size) <= width - 76 * unit + 0.01);
                var used = layout.Passage.Text.Count * layout.Passage.Size * QuotePicture.LineHeight;
                Assert.IsTrue(layout.PassageTop >= 38 * unit - 0.01);
                Assert.IsTrue(layout.PassageTop + used <= layout.TitleTop - 16 * unit + 0.01);
                Assert.AreEqual(height - 38 * unit, layout.AuthorTop + 15 * 1.3 * unit, 0.01);
            }
    }

    [TestMethod]
    public void ThePlacesMatchTheMac()
    {
        var layout = Lay(Of("Call me Ishmael."));
        Assert.AreEqual(886.70, layout.TitleTop, 0.01);
        Assert.AreEqual(938.86, layout.AuthorTop, 0.01);
        Assert.AreEqual(886.70 + 15 * 1.3 * Unit, Lay(Of("Call me Ishmael.", author: null)).TitleTop, 0.01);
    }

    [TestMethod]
    public void AWideTitleEndsInAnEllipsis()
    {
        foreach (var title in new[] { Words(60), new string('W', 300) })
        {
            var layout = Lay(Of("Call me Ishmael.", title: title));
            StringAssert.EndsWith(layout.Title, "…");
            Assert.IsTrue(Mono(layout.Title, 17 * Unit) <= 364 * Unit);
        }
    }

    [TestMethod]
    public void EmojiAndChineseAreNotSplit()
    {
        const string family = "👩‍👩‍👧";
        var emoji = Lay(Of(Repeat(family, 3_000)));
        Assert.IsTrue(emoji.IsCut);
        Assert.AreEqual("…", string.Concat(emoji.Passage.Text).Replace(family, ""));
        var chinese = Lay(Of(Repeat("鲸", 6_000)));
        Assert.IsTrue(chinese.IsCut);
        StringAssert.EndsWith(chinese.Passage.Text[^1], "鲸…");
    }

    [TestMethod]
    public void ACutChineseLineKeepsWhatFits()
    {
        // Wherever in the last line two paragraphs met.
        for (var first = 700; first < 900; first++)
        {
            var layout = Lay(Of(Repeat("鲸", first) + " " + Repeat("海", 2_000)));
            Assert.IsTrue(layout.IsCut);
            Assert.IsTrue(layout.Passage.Text[^1].Length >= layout.Passage.Text.Max(l => l.Length) - 3, $"{first}: {layout.Passage.Text[^1]}");
        }
    }

    [TestMethod]
    public void ChineseInParagraphsIsStillSetLarge()
    {
        var paragraph = Repeat("鲸", 17) + "，海。";
        var layout = Lay(Of(paragraph + "\n" + paragraph));
        Assert.IsTrue(layout.Passage.Size > 20 * Unit);
        Assert.IsFalse(layout.IsCut);
        Assert.IsFalse(layout.Passage.Text.Any(l => l[0] is '，' or '。'));
    }

    [TestMethod]
    public void TheFirstLetterSetsTheDirection()
    {
        Assert.IsTrue(QuotePicture.IsRightToLeft("“مرحبا” hello"));
        Assert.IsTrue(QuotePicture.IsRightToLeft("1. שלום"));
        Assert.IsFalse(QuotePicture.IsRightToLeft("Hello مرحبا"));
        Assert.IsFalse(QuotePicture.IsRightToLeft("123"));
    }

    [TestMethod]
    public void FileNames()
    {
        Assert.AreEqual("Moby-Dick quote.png", QuotePicture.FileName("Moby-Dick"));
        Assert.AreEqual("Who What Why quote.png", QuotePicture.FileName("Who/What: Why?"));
        Assert.AreEqual("Quote.png", QuotePicture.FileName("///"));
        Assert.AreEqual("hidden quote.png", QuotePicture.FileName(".hidden"));
        Assert.AreEqual("CON quote.png", QuotePicture.FileName("CON"));
        var chinese = QuotePicture.FileName(Repeat("鲸", 300));
        Assert.IsTrue(System.Text.Encoding.UTF8.GetByteCount(chinese) <= 130);
        StringAssert.EndsWith(chinese, "鲸 quote.png");
        // Never half a character.
        Assert.IsFalse(QuotePicture.FileName(Repeat("🐋", 300)).Contains('\ufffd'));
        Assert.IsTrue(QuotePicture.FileName(Repeat("🐋", 300)).IsNormalized());
    }
}
