using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Readme.App.Library;
using Readme.Core.Layout;
using Readme.Core.Library;
using Readme.Core.Reader;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;
using Windows.UI;
using FontStyle = Windows.UI.Text.FontStyle;
using FontWeight = Windows.UI.Text.FontWeight;

namespace Readme.App.Reader.Tools;

/// <summary>Draws a picture of a passage with XAML, at the shape's own size whatever the screen's scale (QuoteRenderer.swift).</summary>
static class QuoteRenderer
{
    /// <summary>How strongly a highlight is drawn, as on the page.</summary>
    const double WashStrength = 0.3;

    sealed record Face(FontFamily Family, FontWeight Weight, FontStyle Style)
    {
        public GeneratedCover.Measure Measure => BundledFonts.Measurer(Family, Weight, Style, isExact: true);
    }

    static (Face Passage, Face Title, Face Author) Faces(BookFont font)
    {
        var (upright, italic) = font switch
        {
            BookFont.Literata => (BundledFonts.Literata, BundledFonts.LiterataItalic),
            // It has no italic of its own, so it's slanted, as in a book.
            BookFont.Fraunces => (BundledFonts.Fraunces, BundledFonts.Fraunces),
            _ => (BundledFonts.EbGaramond, BundledFonts.EbGaramondItalic),
        };
        return (new(upright, FontWeights.Normal, FontStyle.Normal), new(upright, FontWeights.SemiBold, FontStyle.Normal),
            new(italic, FontWeights.Normal, FontStyle.Italic));
    }

    public static QuotePicture.Layout LayoutFor(Quote quote, QuoteLook look)
    {
        var faces = Faces(look.Font);
        return QuotePicture.LayoutFor(quote, look.Shape, faces.Passage.Measure, faces.Title.Measure, faces.Author.Measure, look.Size);
    }

    /// <summary>The largest size, in units, that the whole passage fits at.</summary>
    public static double Largest(Quote quote, QuoteLook look) =>
        QuotePicture.Largest(quote, look.Shape, Faces(look.Font).Passage.Measure);

    /// <summary>
    /// The picture as a PNG. XAML only draws what's in a window, so it's put in <paramref name="host"/>
    /// for a moment, far off to the side.
    /// </summary>
    public static async Task<byte[]> PngAsync(Quote quote, QuoteLook look, Panel host)
    {
        var (width, height) = QuoteShapes.Pixels(look.Shape);
        var picture = Picture(quote, look, host.XamlRoot.RasterizationScale);
        // A Canvas takes no room and doesn't clip.
        var stage = new Canvas
        {
            Width = 0, Height = 0, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
            IsHitTestVisible = false,
        };
        AutomationProperties.SetAccessibilityView(stage, AccessibilityView.Raw);
        Canvas.SetLeft(picture, -20_000);
        stage.Children.Add(picture);
        host.Children.Add(stage);
        try
        {
            stage.UpdateLayout();
            var target = new RenderTargetBitmap();
            await target.RenderAsync(picture);
            var pixels = (await target.GetPixelsAsync()).ToArray();
            return await EncodeAsync(pixels, target.PixelWidth, target.PixelHeight, width, height);
        }
        finally
        {
            host.Children.Remove(stage);
            stage.Children.Clear();
        }
    }

    static async Task<byte[]> EncodeAsync(byte[] pixels, int fromWidth, int fromHeight, int width, int height)
    {
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)fromWidth, (uint)fromHeight, 96, 96, pixels);
        // At 150%, say, the size in XAML's units isn't whole, and rounding can leave it a pixel off.
        if (fromWidth != width || fromHeight != height)
        {
            encoder.BitmapTransform.ScaledWidth = (uint)width;
            encoder.BitmapTransform.ScaledHeight = (uint)height;
            encoder.BitmapTransform.InterpolationMode = BitmapInterpolationMode.Fant;
        }
        await encoder.FlushAsync();
        var bytes = new byte[stream.Size];
        stream.Seek(0);
        using var data = new DataReader(stream);
        await data.LoadAsync((uint)stream.Size);
        data.ReadBytes(bytes);
        return bytes;
    }

    /// <summary>The picture in XAML's units, which are <paramref name="scale"/> pixels each.</summary>
    static Canvas Picture(Quote quote, QuoteLook look, double scale)
    {
        var (width, height) = QuoteShapes.Pixels(look.Shape);
        var unit = QuoteShapes.Unit(look.Shape);
        var colors = ReadingCss.Colors(look.Theme);
        var faces = Faces(look.Font);
        var layout = LayoutFor(quote, look);
        var canvas = new Canvas
        {
            Width = width / scale, Height = height / scale, Background = ShelfStyle.Brush(colors.Page),
            // The picture is for others, so this reader's own high contrast isn't in it.
            HighContrastAdjustment = ElementHighContrastAdjustment.None,
        };

        void Draw(string text, Face face, double size, Rgba ink, double top, double lineHeight, Color? wash, bool isRightToLeft)
        {
            TextBlock Block(string content) => new()
            {
                Text = content, FontFamily = face.Family, FontWeight = face.Weight, FontStyle = face.Style, FontSize = size / scale,
                Foreground = ShelfStyle.Brush(ink), TextWrapping = TextWrapping.NoWrap,
                // Nor is the text size in Windows' settings, which would push words off the edge.
                IsTextScaleFactorEnabled = false,
                FlowDirection = isRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight,
            };
            var unlimited = new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity);
            var line = Block(text);
            line.Measure(unlimited);
            var wide = line.DesiredSize.Width * scale;
            var x = isRightToLeft ? width - QuotePicture.Margin * unit - wide : QuotePicture.Margin * unit;
            if (wash is { } color)
            {
                // Whole pixels, so one line's wash meets the next's with no seam and no overlap.
                double from = Math.Round(top), to = Math.Round(top + lineHeight), left = Math.Round(x - 3 * unit);
                var behind = new Rectangle
                {
                    Width = Math.Round(wide + 6 * unit) / scale, Height = (to - from) / scale, Fill = ShelfStyle.Brush(color, WashStrength),
                };
                Canvas.SetLeft(behind, left / scale);
                Canvas.SetTop(behind, from / scale);
                canvas.Children.Add(behind);
            }
            // By the font's own height, as a line with another font's letters in it is taller.
            var ruler = Block("x");
            ruler.Measure(unlimited);
            var baseline = top / scale + (lineHeight / scale - ruler.DesiredSize.Height) / 2 + ruler.BaselineOffset;
            Canvas.SetLeft(line, x / scale);
            Canvas.SetTop(line, baseline - line.BaselineOffset);
            canvas.Children.Add(line);
        }

        Color? shade = look.ShowsColor && quote.Color is { } marked ? Shade(ToolColors.Highlight(marked, look.Theme)) : null;
        var passageLine = layout.Passage.Size * QuotePicture.LineHeight;
        var isRightToLeft = QuotePicture.IsRightToLeft(quote.Text);
        for (var i = 0; i < layout.Passage.Text.Count; i++)
            Draw(layout.Passage.Text[i], faces.Passage, layout.Passage.Size, colors.Ink, layout.PassageTop + i * passageLine, passageLine,
                shade, isRightToLeft);
        Draw(layout.Title, faces.Title, QuotePicture.TitleSize * unit, colors.Ink, layout.TitleTop,
            QuotePicture.TitleSize * QuotePicture.TitleLineHeight * unit, null, false);
        if (layout.Author != null)
            Draw(layout.Author, faces.Author, QuotePicture.AuthorSize * unit, colors.Soft, layout.AuthorTop,
                QuotePicture.AuthorSize * QuotePicture.AuthorLineHeight * unit, null, false);
        return canvas;
    }

    /// <summary><c>#rrggbb</c>.</summary>
    static Color Shade(string hex)
    {
        var value = Convert.ToUInt32(hex[1..], 16);
        return Color.FromArgb(255, (byte)(value >> 16), (byte)(value >> 8), (byte)value);
    }
}
