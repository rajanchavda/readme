using System.Runtime.InteropServices;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Readme.App.Library;
using Readme.Core.Layout;
using Readme.Core.Reader;
using Windows.Storage.Streams;

namespace Readme.App.Reader.Tools;

/// <summary>
/// Makes a picture of a passage (QuoteSheet.swift): the picture at the left, as it will be sent, and
/// the choices at the right. A dialog can't be larger than its window, so in a small one the picture
/// shrinks and the choices scroll, with the buttons always in view.
/// </summary>
sealed class QuoteDialog
{
    const double Width = 860, Height = 560, ChoicesWidth = 332, Inset = 24;

    readonly Quote _quote;
    readonly Panel _host;
    readonly nint _hwnd;
    readonly ContentDialog _dialog;
    readonly Grid _content = new();
    readonly StackPanel _choices = new() { Spacing = 14 };
    readonly Image _image = new() { Stretch = Stretch.Uniform };
    readonly ComboBox _fonts = new() { MinWidth = 150, FontFamily = BundledFonts.EbGaramond, FontSize = 16 };
    readonly Slider _size = new() { Minimum = QuotePicture.Smallest, StepFrequency = 0.5, IsThumbToolTipEnabled = false };
    readonly TextBlock _tooLong = Wrapping("This passage is too long to fit, so the picture ends early.");
    readonly TextBlock _note = Wrapping("");
    readonly List<Button> _buttons = [];
    readonly List<Action> _refreshes = [];
    /// <summary>Set while the controls are being put right, so that isn't taken for the reader choosing.</summary>
    bool _isSettling;
    bool _isDrawing, _isClosed, _isBusy;
    int _wanted;
    Task _drawn = Task.CompletedTask;
    byte[]? _png;

    /// <param name="host">A panel in the window, for the picture to be drawn in.</param>
    public QuoteDialog(Quote quote, Theme theme, BookFont font, Panel host, nint hwnd)
    {
        _quote = quote;
        _host = host;
        _hwnd = hwnd;
        Look = new QuoteLook(theme, QuoteShape.Square, true, font);
        Build();
        _dialog = new ContentDialog
        {
            Content = _content,
            XamlRoot = host.XamlRoot,
            RequestedTheme = ElementTheme.Dark,
            Background = ShelfStyle.Brush(ShelfStyle.Top),
        };
        // This dialog's alone: others keep the usual width.
        _dialog.Resources["ContentDialogMaxWidth"] = Width;
        _dialog.Resources["ContentDialogMaxHeight"] = Height;
        _dialog.Resources["ContentDialogPadding"] = new Thickness(0);
        AutomationProperties.SetName(_dialog, "Quote Picture");
        _dialog.Opened += (_, _) => _buttons[^1].Focus(FocusState.Programmatic);
        Fit();
        Refresh();
        Draw();
    }

    public QuoteLook Look { get; private set; }

    public async Task ShowAsync()
    {
        void Changed(XamlRoot sender, XamlRootChangedEventArgs e) => Fit();
        var root = _host.XamlRoot;
        root.Changed += Changed;
        try { await _dialog.ShowAsync(); }
        finally
        {
            _isClosed = true;
            root.Changed -= Changed;
        }
    }

    public void Close() => _dialog.Hide();

    // MARK: Laying out

    void Fit()
    {
        var room = _host.XamlRoot.Size;
        // The dialog's own edge, and the row it keeps for a title.
        _content.Width = Math.Min(Width, Math.Max(room.Width - 32, 0)) - 2;
        _content.Height = Math.Min(Height, Math.Max(room.Height - 48, 0)) - 14;
    }

    void Build()
    {
        _content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(ChoicesWidth) });

        AutomationProperties.SetName(_image, $"Picture of the passage, {_quote.Title}");
        _content.Children.Add(new Border { Background = ShelfStyle.Brush(ShelfStyle.Field), Padding = new Thickness(20), Child = _image });

        _choices.Children.Add(new TextBlock
        {
            Text = "Quote Picture", FontFamily = BundledFonts.Fraunces, FontWeight = FontWeights.Light, FontSize = 26,
            Foreground = ShelfStyle.Brush(ShelfStyle.Text),
        });
        AddChips("Theme", [("Paper", Theme.Paper), ("Sepia", Theme.Sepia), ("Night", Theme.Night)],
            () => Look.Theme, theme => Look with { Theme = theme });
        var pixels = ShelfStyle.Line("", 14, ShelfStyle.Muted, italic: true);
        _refreshes.Add(() => pixels.Text = QuoteShapes.SizeLine(Look.Shape));
        AddChips("Shape", Enum.GetValues<QuoteShape>().Select(s => (s.ToString(), s)).ToArray(),
            () => Look.Shape, shape => Look with { Shape = shape }, pixels);

        foreach (var font in Enum.GetValues<BookFont>()) _fonts.Items.Add(ReaderToolbar.Name(font));
        _fonts.SelectionChanged += (_, _) =>
        {
            if (!_isSettling && _fonts.SelectedIndex >= 0) Choose(Look with { Font = Enum.GetValues<BookFont>()[_fonts.SelectedIndex] });
        };
        Add("Font", _fonts);

        var sizing = new Grid { ColumnSpacing = 10, Height = CollectionChips.Height };
        sizing.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sizing.ColumnDefinitions.Add(new ColumnDefinition());
        sizing.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        FrameworkElement[] parts = [ShelfStyle.Line("A", 13, ShelfStyle.Soft), _size, ShelfStyle.Line("A", 22, ShelfStyle.Soft)];
        for (var i = 0; i < parts.Length; i++)
        {
            parts[i].VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(parts[i], i);
            sizing.Children.Add(parts[i]);
        }
        _size.ValueChanged += (_, e) => { if (!_isSettling) Choose(Look with { Size = e.NewValue }); };
        Add("Text size", sizing, _size);

        if (_quote.Color != null)
            AddChips("Highlight colour", [("Show", true), ("Hide", false)], () => Look.ShowsColor, shows => Look with { ShowsColor = shows });
        _choices.Children.Add(_tooLong);
        // Return is Copy from anywhere among the choices, before a chip takes it as a press.
        _choices.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Windows.System.VirtualKey.Enter || _fonts.IsDropDownOpen) return;
            e.Handled = true;
            if (!e.KeyStatus.WasKeyDown) Copy();
        };

        var scroll = new ScrollViewer
        {
            Content = _choices, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(Inset, Inset, Inset, 8),
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (name, press) in new (string, Action)[] { ("Done", Close), ("Save…", Save), ("Share…", Share), ("Copy", Copy) })
        {
            var button = CollectionChips.Styled(new Button { Content = name, MinWidth = 0 }, isActive: name == "Copy");
            button.Click += (_, _) => press();
            _buttons.Add(button);
            row.Children.Add(button);
        }
        AutomationProperties.SetLiveSetting(_note, AutomationLiveSetting.Polite);
        _note.MinHeight = 20;
        _note.MaxLines = 3;
        var bottom = new StackPanel { Spacing = 8, Margin = new Thickness(Inset, 0, 0, Inset) };
        bottom.Children.Add(_note);
        bottom.Children.Add(row);

        var side = new Grid();
        side.RowDefinitions.Add(new RowDefinition());
        side.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        side.Children.Add(scroll);
        Grid.SetRow(bottom, 1);
        side.Children.Add(bottom);
        Grid.SetColumn(side, 1);
        _content.Children.Add(side);
    }

    static TextBlock Wrapping(string text)
    {
        var line = ShelfStyle.Line(text, 15, ShelfStyle.Soft);
        line.TextWrapping = TextWrapping.Wrap;
        return line;
    }

    void Add(string name, FrameworkElement control, FrameworkElement? named = null, TextBlock? detail = null)
    {
        AutomationProperties.SetName(named ?? control, name);
        var heading = new Grid();
        heading.Children.Add(ShelfStyle.Line(name, 14, ShelfStyle.Muted));
        if (detail != null)
        {
            detail.HorizontalAlignment = HorizontalAlignment.Right;
            heading.Children.Add(detail);
        }
        var group = new StackPanel { Spacing = 6 };
        group.Children.Add(heading);
        group.Children.Add(control);
        _choices.Children.Add(group);
    }

    void AddChips<T>(string name, (string Name, T Value)[] options, Func<T> current, Func<T, QuoteLook> choose, TextBlock? detail = null)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (label, value) in options)
        {
            var chip = new Button { Content = label, MinWidth = 0 };
            chip.Click += (_, _) => Choose(choose(value));
            // Styled again rather than made again, so the keyboard's focus stays on it.
            _refreshes.Add(() =>
            {
                var isOn = Equals(current(), value);
                CollectionChips.Styled(chip, isOn);
                AutomationProperties.SetItemStatus(chip, isOn ? "selected" : "");
                // The template reads its colours again only when the theme changes, and the pointer is on
                // the chip just pressed.
                chip.RequestedTheme = ElementTheme.Light;
                chip.RequestedTheme = ElementTheme.Dark;
            });
            row.Children.Add(chip);
        }
        Add(name, row, detail: detail);
    }

    // MARK: Choosing and drawing

    void Choose(QuoteLook look)
    {
        if (look == Look) return;
        Look = look;
        Say("");
        Refresh();
        Draw();
    }

    void Refresh()
    {
        _isSettling = true;
        foreach (var refresh in _refreshes) refresh();
        _fonts.SelectedIndex = Array.IndexOf(Enum.GetValues<BookFont>(), Look.Font);
        var layout = QuoteRenderer.LayoutFor(_quote, Look);
        var largest = QuoteRenderer.Largest(_quote, Look);
        // The slider ends where the passage stops fitting, so sizing it never cuts it off.
        _size.IsEnabled = largest - QuotePicture.Smallest >= 1;
        _size.Maximum = _size.IsEnabled ? largest : QuotePicture.Most;
        _size.Value = layout.Passage.Size / QuoteShapes.Unit(Look.Shape);
        _tooLong.Visibility = layout.IsCut ? Visibility.Visible : Visibility.Collapsed;
        _isSettling = false;
    }

    void Draw()
    {
        _wanted++;
        if (!_isDrawing) _drawn = DrawAsync();
    }

    /// <summary>Draws until the picture is of the latest choices. A drag passes over the ones between.</summary>
    async Task DrawAsync()
    {
        _isDrawing = true;
        for (var done = 0; done != _wanted && !_isClosed;)
        {
            done = _wanted;
            try
            {
                var png = await QuoteRenderer.PngAsync(_quote, Look, _host);
                using var stream = new InMemoryRandomAccessStream();
                using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
                {
                    writer.WriteBytes(png);
                    await writer.StoreAsync();
                }
                var bitmap = new BitmapImage();
                await bitmap.SetSourceAsync(stream);
                _image.Source = bitmap;
                _png = png;
            }
            catch (Exception error) when (IsExpected(error))
            {
                _png = null;
                Say("The picture couldn’t be made.");
            }
        }
        _isDrawing = false;
    }

    /// <summary>Puts it in the note, and has Narrator read it.</summary>
    void Say(string note)
    {
        _note.Text = note;
        if (note != "") FrameworkElementAutomationPeer.CreatePeerForElement(_note)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    static bool IsExpected(Exception error) =>
        error is IOException or UnauthorizedAccessException or COMException or ArgumentException or InvalidOperationException;

    // MARK: The buttons

    void Copy() => _ = SendAsync(async png =>
    {
        await QuoteExport.CopyAsync(png);
        return "Copied";
    });

    void Save() => _ = SendAsync(async png => await QuoteExport.SaveAsync(png, _quote.Title, _hwnd) ? "Saved" : "");

    void Share() => _ = SendAsync(async png =>
    {
        await QuoteExport.ShareAsync(png, _quote.Title, _hwnd);
        return "";
    });

    /// <summary>One at a time, with the picture as last chosen, and what came of it in the note.</summary>
    async Task SendAsync(Func<byte[], Task<string>> send)
    {
        if (_isBusy) return;
        _isBusy = true;
        try
        {
            await _drawn;
            if (_png is { } png) Say(await send(png));
        }
        catch (Exception error) when (IsExpected(error))
        {
            Say(error.Message);
        }
        finally
        {
            _isBusy = false;
        }
    }

    // MARK: For the self-checks

    internal Quote Quote => _quote;
    internal string Note => _note.Text;
    internal byte[]? Png => _png;
    internal double TextSize => _size.Value;
    internal double LargestSize => _size.Maximum;
    internal bool CanResize => _size.IsEnabled;
    internal IReadOnlyList<Button> Buttons => _buttons;
    internal Task DrawnAsync() => _drawn;
    internal void PressCopy() => Copy();
    internal void Pick(QuoteLook look) => Choose(look);
    internal void Drag(double size) => _size.Value = size;
}
