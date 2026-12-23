using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Readme.Core.Formats;
using Readme.Core.Library;
using Readme.Core.Model;
using Readme.Core.Reader;
using Readme.Core.Storage;
using Windows.UI.ViewManagement;

namespace Readme.App.Reader;

/// <summary>
/// The reading window's content (the reading part of ReaderWindowController.swift): the desk, the book
/// on it laid out by <see cref="BookFrame"/>, the spine's shadow, the progress hairline, and everything
/// that turns, jumps and restyles the book while keeping the reader's place.
/// </summary>
public sealed partial class ReaderView
{
    static readonly TimeSpan Motion = TimeSpan.FromMilliseconds(200);
    /// <summary>How long the window has to keep its size before a resize counts as over.</summary>
    static readonly TimeSpan ResizeQuiet = TimeSpan.FromMilliseconds(150);
    static readonly TimeSpan NoticeDuration = TimeSpan.FromSeconds(4);

    readonly LibraryStore _library;
    readonly PlaceWriter _writer;
    readonly UISettings _system = new();
    readonly BookWebView _book = new();
    readonly Grid _root = new();
    readonly Canvas _desk = new();
    readonly Border _bookHost = new();
    readonly Rectangle _spineLeft = new() { IsHitTestVisible = false };
    readonly Rectangle _spineRight = new() { IsHitTestVisible = false };
    readonly EdgeClick _edgeClick = new();
    /// <summary>An edge click's turn, waiting out the double-click time in case it's the start of a run.</summary>
    CancellationTokenSource? _pendingTurn;
    readonly Image _cover = new() { IsHitTestVisible = false, Stretch = Stretch.Fill, Visibility = Visibility.Collapsed };
    /// <summary>The last spread a book was left on, shown under its page until the page is ready.</summary>
    readonly Image _placeholder = new() { IsHitTestVisible = false, Stretch = Stretch.Fill, Visibility = Visibility.Collapsed };
    readonly LastSpreadCache _spreads;
    static readonly TimeSpan SpreadInterval = TimeSpan.FromSeconds(1);
    Task? _spreadMemory;
    bool _spreadWanted;
    DateTime _lastSpreadAttempt = DateTime.MinValue;
    readonly Rectangle _progress = new() { Height = 1, IsHitTestVisible = false, VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Left };
    readonly TextBlock _notice = new() { Opacity = 0, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 10), FontSize = 13 };

    ReaderSettings _settings;
    BookFrame _layout;
    bool _isFullscreen;
    readonly PlaceKeeper _places = new();
    int _openGeneration;
    bool _isOpening;
    Task? _restyling;
    bool _restyleWanted;
    bool _restyleAnimated;
    PlaceKeeper.Capture? _restyleCapture;
    CancellationTokenSource? _resizeSettling;
    bool _isResizeOwnChange;
    bool _isCovered;
    int _turnsInFlight;
    /// <summary>Jumps moving the book now, counted from when they start moving it, not when asked for.</summary>
    int _jumpsLanding;
    /// <summary>A link in the book followed and not yet landed.</summary>
    bool _followingLink;
    /// <summary>The place before the latest, for the finish rule: a turn across 95% finishes the book.</summary>
    ReaderLocation? _lastPlace;
    CancellationTokenSource? _noticeFading;

    /// <summary>The library book open, once it's opened.</summary>
    public Book? Record { get; private set; }
    public string? BookId { get; private set; }
    public UIElement Root => _root;
    public ReaderSettings Settings => _settings;
    public bool IsFullscreen => _isFullscreen;
    public ReaderLocation? Location => _book.IsOpen ? _book.CurrentLocation : null;
    internal BookWebView Book => _book;

    /// <summary>
    /// Where the reader is in a library book: when it has opened, and at each place kept. The last
    /// argument says the book has just been finished, by turning pages across 95% or onto the last spread.
    /// </summary>
    public event Action<string, ReaderLocation, bool>? Read;
    public event Action<Book, string>? OpenFailed;
    public event Action<ReaderCommand>? CommandRequested;
    /// <summary>A key the reader doesn't use, for the window: Ctrl+O, say.</summary>
    public event Action<PageKey>? UnhandledKey;
    public event Action<string>? TitleChanged;
    /// <summary>Takes keys before the reader does, answering whether it used them; null leaves them to the reader.</summary>
    public Func<PageKey, bool?>? Intercept { get; set; }

    public ReaderView(LibraryStore library, LastSpreadCache spreads, ReaderSettings settings)
    {
        _library = library;
        _spreads = spreads;
        _writer = new PlaceWriter(library.Positions);
        _settings = settings;
        _layout = new BookFrame(1048, 620, settings, false);

        _bookHost.Child = _book.Control;
        _book.Control.Opacity = 0;
        _desk.Children.Add(_placeholder);
        _desk.Children.Add(_bookHost);
        _desk.Children.Add(_cover);
        _desk.Children.Add(_spineLeft);
        _desk.Children.Add(_spineRight);
        _root.Children.Add(_desk);
        _root.Children.Add(_progress);
        _root.Children.Add(_notice);
        BuildCurl();
        BuildTools();

        _root.SizeChanged += (_, _) =>
        {
            // The page under an edge click's turn still waiting is being laid out again.
            CancelEdgeTurn();
            Resized();
        };
        // The page keeps every click, so text near the edges can be selected; it tells the window
        // about the button, and a plain click near an edge turns the page.
        // The page's points are CSS pixels, which are the control's DIPs while WebView2's zoom stays at
        // 1: BookWebView turns zoom control off, and nothing sets ZoomFactor.
        _book.Pressed += (x, y, count, plain, spot) =>
        {
            CancelEdgeTurn();
            // The click that brings the window forward is only that, as on the Mac. The page's
            // message comes after the window's activation, so it's told by how soon after it came.
            var direction = Now - _activatedAt < ActivationClickTime ? null : EdgeClick.TurnAt(x, y, _book.Control.Width, _book.Control.Height);
            _edgeClick.Press(x, y, direction, count, plain, spot);
        };
        _book.Dragged += (x, y) => _edgeClick.Drag(x, y);
        _book.Released += (x, y, _) =>
        {
            switch (_edgeClick.Release(x, y))
            {
                case (var direction, EdgeTurn.Now):
                    EdgeTurned(direction);
                    break;
                case (var direction, EdgeTurn.AfterDoubleClick):
                    TurnAfterDoubleClick(direction);
                    break;
            }
        };
        _book.Relocated += location =>
        {
            Show(location);
            // While laying out too, so the place a book opens on is the one its first turn starts from.
            // Outside laying out, a place no jump or link brought is a page turned, by key, click or swipe.
            var finishing = FinishRule.Finishes(_lastPlace, location, byTurning: _jumpsLanding == 0 && !_followingLink);
            _lastPlace = location;
            if (!IsLayingOut) Keep(location, finishing);
        };
        // A link is a jump the window didn't make, so it counts as one: when followed and when landed.
        _book.LinkFollowed += landed =>
        {
            // An edge click's turn still waiting would turn the page the link went to.
            CancelEdgeTurn();
            _places.Turned();
            _followingLink = !landed;
        };
        _book.KeyPressed += key => HandleKey(key);
        // A mouse wheel does nothing, as on Mac; touchpad swipes come with the curl (phase 7).
        _book.Wheel += (_, _) => { };
        // Auto follows Windows' light or dark mode as it changes.
        _system.ColorValuesChanged += (_, _) => _root.DispatcherQueue.TryEnqueue(() =>
        {
            if (_settings.Theme == ThemeChoice.Auto) Restyle(animated: true);
        });
        ApplyColors();
    }

    static bool SystemIsDark(UISettings system)
    {
        var background = system.GetColorValue(UIColorType.Background);
        return background.R + background.G + background.B < 3 * 128;
    }

    public Theme Theme => _settings.ResolvedTheme(SystemIsDark(_system));

    /// <summary>Windows' "Animation effects" setting; off means no slide, fade or crossfade.</summary>
    bool AnimationsOn => _system.AnimationsEnabled;

    string Css() => ReadingCss.Css(_settings, Theme, _isFullscreen);

    /// <summary>While the book opens or its layout changes, the pages it lands on aren't the reader's moves.</summary>
    bool IsLayingOut => _isOpening || _restyling != null || _places.IsChangingLayout;

    // MARK: Opening

    public async Task<bool> OpenAsync(Book record, string? cfi = null)
    {
        CancelEdgeTurn();
        if (_book.IsOpen) await KeepPlaceAsync();
        // Taken off the shelf while the book before it was being put away.
        if (_library.Book(record.Id) == null) return false;
        // The book before it is put away, its place kept: nothing more is kept for it, as its picture
        // put off till now would be taken zoomed, with the zoom set back to fit for the new book.
        BookId = null;
        await ShowLastSpreadAsync(record);
        return await OpenFileAsync(_library.FilePath(record), record, cfi);
    }

    /// <summary>Lets go of the book, as when it's taken off the shelf. Nothing more is kept for it.</summary>
    public void CloseBook()
    {
        CancelEdgeTurn();
        ++_openGeneration;
        _isOpening = false;
        _spreadWanted = false;
        _book.Unload();
        CloseCurl();
        ResetTools();
        SleepToolbar();
        Record = null;
        BookId = null;
        _book.Control.Opacity = 0;
        HidePlaceholder();
        PlaceViews();
        TitleChanged?.Invoke("");
    }

    // MARK: The last spread

    double Scale => _root.XamlRoot?.RasterizationScale ?? 1;

    /// <summary>
    /// Returns once the view is in the window and laid out, so its scale and size are the real ones:
    /// at launch it isn't yet, and a picture matched against a scale of 1 never matches.
    /// </summary>
    async Task LoadedAsync()
    {
        if (_root.XamlRoot != null && _root.ActualWidth > 0) return;
        var loaded = new TaskCompletionSource();
        void Done(object sender, SizeChangedEventArgs e)
        {
            if (_root.XamlRoot != null && e.NewSize.Width > 0) loaded.TrySetResult();
        }
        _root.SizeChanged += Done;
        try { await Task.WhenAny(loaded.Task, Task.Delay(2000)); }
        finally { _root.SizeChanged -= Done; }
    }

    /// <summary>The look a spread has in the window now, to match a kept picture against.</summary>
    string SpreadSignature() => LastSpreadCache.Signature(
        _layout.Frame.Width, _layout.Frame.Height, Scale, _layout.Columns, _layout.ColumnWidth, Css());

    /// <summary>Shows the picture of the spread the book was left on, if one was kept in the look the window has now.</summary>
    async Task ShowLastSpreadAsync(Book record)
    {
        HidePlaceholder();
        await LoadedAsync();
        // The book's pages' shape, kept with its picture: the book before it may have had others.
        _pageAspect = _spreads.PageAspect(record.Id);
        // Each book opens at fit, where its picture was taken, whatever the book before it was zoomed to.
        _zoom = PageZoom.Fit;
        _isFitWidth = false;
        _layout = FrameFor(_root.ActualWidth > 0 ? _root.ActualWidth : 1048, _root.ActualHeight > 0 ? _root.ActualHeight : 620);
        var wanted = SpreadSignature();
        Log.Write($"last spread wanted: {wanted[..Math.Min(40, wanted.Length)]}");
        if (_spreads.Image(record.Id, wanted) is not { } png) return;
        var image = new BitmapImage();
        using (var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream())
        {
            await stream.WriteAsync(System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.AsBuffer(png));
            stream.Seek(0);
            await image.SetSourceAsync(stream);
        }
        _placeholder.Source = image;
        _placeholder.Visibility = Visibility.Visible;
        ApplyColors();
        PlaceViews();
        Log.Write($"showing the last spread of {record.Id[..8]}");
    }

    void HidePlaceholder()
    {
        _placeholder.Visibility = Visibility.Collapsed;
        _placeholder.Source = null;
    }

    public bool IsShowingLastSpread => _placeholder.Visibility == Visibility.Visible;

    /// <summary>Keeps a picture of the spread the reader's on, at most once a second, and soon after the last place asked for.</summary>
    void RememberSpread()
    {
        if (BookId == null) return;
        _spreadWanted = true;
        if (_spreadMemory != null) return;
        var wait = SpreadInterval - (DateTime.UtcNow - _lastSpreadAttempt);
        _spreadMemory = Remember(wait > TimeSpan.Zero ? wait : TimeSpan.Zero);
        async Task Remember(TimeSpan delay)
        {
            await Task.Yield();
            if (delay > TimeSpan.Zero) await Task.Delay(delay);
            await WriteSpreadAsync();
            _spreadMemory = null;
            if (_spreadWanted) RememberSpread();
        }
    }

    async Task WriteSpreadAsync()
    {
        _spreadWanted = false;
        _lastSpreadAttempt = DateTime.UtcNow;
        // Only a settled page, in the look it's kept under.
        if (BookId is not { } id || !_book.IsOpen || _isCovered || IsLayingOut || _book.Control.Opacity < 1) return;
        // It opens at fit, so a picture of it zoomed would be wrong, and the last one at fit may be of
        // another page. Back at fit, one is kept again.
        if (_zoom.IsPastFit)
        {
            await Task.Run(() => _spreads.Remove(id));
            return;
        }
        var signature = LastSpreadCache.Signature(_layout.Frame.Width, _layout.Frame.Height, Scale, _book.Columns, _book.ColumnWidth, _book.Css);
        var pageAspect = _pageAspect;
        using var png = await _book.SnapshotAsync();
        if (png == null || BookId != id || _zoom.IsPastFit) return;
        Log.Write($"last spread kept: {signature[..Math.Min(40, signature.Length)]}");
        var bytes = new byte[png.Size];
        using (var reader = new Windows.Storage.Streams.DataReader(png))
        {
            await reader.LoadAsync((uint)png.Size);
            reader.ReadBytes(bytes);
        }
        await Task.Run(() => _spreads.Save(bytes, signature, id, pageAspect));
    }

    /// <summary>Returns once the place is written, then the picture of its spread.</summary>
    public async Task KeepPlaceAsync()
    {
        await PlacesKeptAsync();
        if (_spreadMemory is { } memory) await memory;
        await WriteSpreadAsync();
    }

    async Task<bool> OpenFileAsync(string file, Book? record, string? cfi)
    {
        var generation = ++_openGeneration;
        bool Current() => generation == _openGeneration;
        _isOpening = true;
        Record = record;
        BookId = null;
        _places.MovedTo(null);
        _jumpsLanding = 0;
        _followingLink = false;
        _lastPlace = null;
        _book.Control.Opacity = 0;
        HideNotice();
        ResetTools();
        // The shape kept with the book's last spread, so the book and that picture are laid out as
        // they'll be once it has opened. The open book has the last word.
        _pageAspect = record != null ? _spreads.PageAspect(record.Id) : null;
        _pageLabels = null;
        // Each book opens at fit.
        _zoom = PageZoom.Fit;
        _isFitWidth = false;
        _layout = FrameFor(_root.ActualWidth > 0 ? _root.ActualWidth : 1048, _root.ActualHeight > 0 ? _root.ActualHeight : 620);
        PlaceViews();
        ApplyColors();
        try
        {
            await _book.InitializeAsync();
            await _book.ApplyStylesAsync(Css(), _layout.Columns, _layout.ColumnWidth, Theme);
            var bookId = record?.Id ?? await Core.Storage.BookId.OfAsync(file);
            var saved = _library.Positions.Location(bookId);
            var start = cfi ?? saved?.Cfi;
            // How far through the book the place was, for when the place itself is gone.
            var share = saved != null && saved.Cfi == start ? saved.Fraction : (double?)null;
            var location = await _book.OpenAsync(file, start);
            if (!Current()) return false;
            BookId = bookId;
            _capabilities = await _book.CapabilitiesAsync();
            if (!Current()) return false;
            // Fixed pages are laid out by their shape, which only the open book knows: as big as the
            // desk allows, one or two across.
            var aspect = await _book.PageAspectAsync();
            if (!Current()) return false;
            if (aspect != null || _pageAspect != null)
            {
                _pageAspect = aspect;
                if (aspect != null)
                {
                    _pageLabels = await _book.PageLabelsAsync();
                    if (!Current()) return false;
                }
                _layout = FrameFor(_root.ActualWidth > 0 ? _root.ActualWidth : 1048, _root.ActualHeight > 0 ? _root.ActualHeight : 620);
                PlaceViews();
                ApplyColors();
                await _book.ApplyStylesAsync(Css(), _layout.Columns, _layout.ColumnWidth, Theme);
                if (!Current()) return false;
            }
            await LoadMarksAsync(bookId, Current);
            if (!Current()) return false;
            // The book opens on the page that holds its place, which starts before it. A place it
            // couldn't find is replaced by where it opened, or by the same share of the way through.
            var place = await _book.PlaceAsync() ?? location.Cfi;
            if (!Current()) return false;
            var isLost = start != null && place != start;
            if (isLost && share > 0 && await _book.GoToFractionAsync(share.Value) is { } found)
            {
                if (!Current()) return false;
                place = await _book.PlaceAsync() ?? found.Cfi;
            }
            _places.MovedTo(place);
            var opened = _places.Take(place);
            TitleChanged?.Invoke(record?.Title ?? System.IO.Path.GetFileNameWithoutExtension(file));
            Show(location);
            // The curl turns the pages, or with less motion a crossfade, so foliate's own slide stays off.
            await _book.SetSlideAsync(false);
            await _book.SettleAsync();
            if (!Current()) return false;
            _isOpening = false;
            // The spine shows now the book is open, even with no last spread shown before it.
            PlaceViews();
            // A page turned as the book settled is where the reader now is.
            if ((isLost || _places.HasTurnedSince(opened)) && _book.CurrentLocation is { } here) Keep(here);
            else if (_book.CurrentLocation is { } now) Read?.Invoke(bookId, now, false);
            // The place it opened on is where the first turn starts from.
            _lastPlace ??= _book.CurrentLocation;
            // Over the last spread, if that's showing, so the page never dims on its way in.
            Fade(_book.Control, 1, () =>
            {
                if (Current()) HidePlaceholder();
                RememberSpread();
            });
            _book.Control.Focus(FocusState.Programmatic);
            UpdateRibbon(animated: false);
            var mentionsMarker = MentionMarker();
            RefreshSpreads();
            // Asked last, as it reads the first pages' text: a scanned PDF can be read, but not
            // searched or highlighted, which it says unless the marker's notice is showing.
            if (!mentionsMarker)
            {
                var hasText = await _book.HasTextAsync();
                if (!Current()) return false;
                if (ScanNotice.Shared.ShouldSay(hasText, bookId)) ShowNotice(ScanNotice.Text);
            }
            return true;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        catch (Exception error) when (error is BookWebViewException or TimeoutException or IOException or UnauthorizedAccessException)
        {
            Debug.WriteLine($"Opening failed: {error}");
            if (!Current()) return false;
            _isOpening = false;
            Record = null;
            HidePlaceholder();
            if (record != null) OpenFailed?.Invoke(record, error.Message);
            return false;
        }
    }

    // MARK: Keeping the place

    /// <summary>
    /// The reader is at <paramref name="location"/> now: layout changes go back to it, and it's saved
    /// under the book's id.
    /// </summary>
    void Keep(ReaderLocation location, bool finishing = false)
    {
        _places.MovedTo(location.Cfi);
        if (BookId is not { } id) return;
        _writer.Save(location, id);
        Read?.Invoke(id, location, finishing);
        RememberSpread();
    }

    /// <summary>Returns once the turns and restyles under way are over and the place is written.</summary>
    public async Task PlacesKeptAsync()
    {
        try { await _turns.LandedAsync(); } catch (Exception) { }
        if (_restyling is { } restyling) await restyling;
        await _writer.WrittenAsync();
    }

    void Show(ReaderLocation location)
    {
        PlaceProgress(location);
        if (_turnsInFlight == 0) UpdateRibbon(animated: true);
        if (_toolbar.IsAwake) RefreshToolbar();
    }

    // MARK: Commands and keys

    /// <summary>What a key does, from the page or from the window. Answers whether it was used.</summary>
    public bool HandleKey(PageKey key)
    {
        // While the Quote Picture dialog is up, the book is behind it.
        if (_quote != null) return true;
        // While the shelf covers the book, its keys are the shelf's, not page turns underneath.
        if (Intercept?.Invoke(key) is { } handled) return handled;
        var isEscape = key.Key == "Escape" && key.Modifiers == Modifiers.None;
        // Esc puts the shortcuts away, and any other key does what it does once they're gone.
        if (_shortcutsShown && isEscape)
        {
            CloseShortcuts();
            return true;
        }
        // 1 to 4 pick a colour while the highlight bar shows.
        if (_bar.IsShown && !_shortcutsShown && HighlightKeys.ColorOf(key.Key, key.Modifiers) is { } color)
        {
            if (!key.IsRepeat) PressedColor(color);
            return true;
        }
        var action = KeyAction.Of(key.Key, key.Modifiers, key.IsRepeat, _isFullscreen, isTyping: false,
            isInContents: _contentsShown || _highlightsShown);
        if (action == null && isEscape && _bar.IsShown)
        {
            HideBar();
            _ = _book.ClearSelectionAsync();
            return true;
        }
        if (_shortcutsShown && action is not (KeyAction.Command { Value: ReaderCommand.ShowShortcuts } or KeyAction.Ignore)) CloseShortcuts();
        // A key that does something comes after an edge click's turn still waiting, which is dropped.
        if (action is not (null or KeyAction.Ignore)) CancelEdgeTurn();
        switch (action)
        {
            case KeyAction.Command { Value: var command }:
                Perform(command);
                return true;
            case KeyAction.Turn { Direction: var direction, IsRepeat: var repeat }:
                if (!_book.IsOpen) return false;
                Turn(direction, repeat);
                return true;
            case KeyAction.LeaveFullscreen:
                CommandRequested?.Invoke(ReaderCommand.ToggleFullscreen);
                return true;
            case KeyAction.CloseContents:
                CloseContents();
                CloseHighlights();
                return true;
            case KeyAction.Ignore:
                return true;
            default:
                UnhandledKey?.Invoke(key);
                return false;
        }
    }

    public void Perform(ReaderCommand command)
    {
        // An edge click's turn still waiting would land after whatever the command does.
        CancelEdgeTurn();
        // Nothing the book's format doesn't offer.
        if (!_capabilities.Allows(command)) return;
        if (PerformTool(command)) return;
        switch (command)
        {
            case ReaderCommand.BiggerText or ReaderCommand.SmallerText when _capabilities.ZoomsInsteadOfText:
                Zoom(command == ReaderCommand.BiggerText ? PageZoom.Request.ZoomIn : PageZoom.Request.ZoomOut);
                break;
            case ReaderCommand.BiggerText or ReaderCommand.SmallerText:
                Change(_settings with { FontSize = ReaderCommands.FontSizeAfter(command, _settings.FontSize) });
                break;
            case ReaderCommand.FitPage:
                Zoom(PageZoom.Request.FitPage);
                break;
            case ReaderCommand.FitWidth:
                Zoom(PageZoom.Request.FitWidth);
                break;
            case ReaderCommand.GoToStart:
                Jump(book => book.GoToStartAsync());
                break;
            case ReaderCommand.GoToEnd:
                Jump(book => book.GoToEndAsync());
                break;
            default:
                // Full screen and the library are the window's.
                CommandRequested?.Invoke(command);
                break;
        }
    }

    /// <summary>
    /// A plain click on text near a page's edge turns the page once the double-click time has passed
    /// with no other press, as it may be the start of a double or triple click, which selects.
    /// </summary>
    async void TurnAfterDoubleClick(TurnDirection direction)
    {
        CancelEdgeTurn();
        using var wait = new CancellationTokenSource();
        _pendingTurn = wait;
        try { await Task.Delay(TimeSpan.FromMilliseconds(GetDoubleClickTime()), wait.Token); }
        catch (OperationCanceledException) { return; }
        finally { if (_pendingTurn == wait) _pendingTurn = null; }
        EdgeTurned(direction);
    }

    /// <summary>How soon after the window comes forward a press is taken as the click that brought it.</summary>
    const double ActivationClickTime = 0.3;
    /// <summary>When the window last came forward, on the reader's clock.</summary>
    double _activatedAt = double.NegativeInfinity;
    bool _isWindowActive = true;

    /// <summary>The window came forward or went behind another.</summary>
    public void WindowActivated(bool active)
    {
        if (active && !_isWindowActive) _activatedAt = Now;
        _isWindowActive = active;
        if (!active) CancelEdgeTurn();
    }

    /// <summary>Drops an edge click's turn that hasn't happened yet, as when the reader's moved on from the page.</summary>
    void CancelEdgeTurn()
    {
        _pendingTurn?.Cancel();
        _pendingTurn = null;
    }

    /// <summary>
    /// A click on a page's edge turns the page. EdgeClick has already left alone one the page took
    /// itself: on a link, which the page follows, or on a highlight, which it shows.
    /// </summary>
    void EdgeTurned(TurnDirection direction)
    {
        if (_isCovered || _isBehind || !_book.IsOpen) return;
        Turn(direction);
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDoubleClickTime();

    /// <summary>
    /// Turns a page with the curl, through the turn coordinator: every press counts, a press that
    /// outruns the pictures changes the page with no curl, and a held key's repeats are dropped while a
    /// turn lands, so letting go stops the book at once.
    /// </summary>
    public void Turn(TurnDirection direction, bool isRepeat = false)
    {
        if (_isCovered || !_book.IsOpen) return;
        _places.Turned();
        // Words selected aren't carried to another page: the page puts them away too, not only the
        // bar, or it would report them again and bring the bar back.
        DropSelection();
        _turns.Turn(direction, isRepeat);
    }

    /// <summary>
    /// Takes the book somewhere new, after the turns before it have landed, with no curl. A jump counts
    /// as a turn when asked for and again when it lands, so a restyle won't take the reader back to a
    /// place captured before it landed.
    /// </summary>
    void Jump(Func<BookWebView, Task<ReaderLocation?>> go)
    {
        if (_isCovered || !_book.IsOpen) return;
        CancelEdgeTurn();
        ClosePanelsForJump();
        DropSelection();
        _places.Turned();
        if (_turnsInFlight++ == 0) TurnBegan();
        _ = Land();
        async Task Land()
        {
            try
            {
                // Counted from when the jump moves the book, not when it's asked for: a turn asked for
                // before it lands first, and one asked for after it waits for it to land.
                await _turns.JumpAsync(async () =>
                {
                    _jumpsLanding++;
                    try { return await go(_book); }
                    finally { _jumpsLanding--; }
                });
                _places.Turned();
            }
            finally
            {
                if (!_turns.IsTurning) _turnsInFlight = 0;
                TurnLanded();
            }
        }
    }

    // MARK: Settings and layout

    public void Change(ReaderSettings changed)
    {
        if (changed == _settings) return;
        _settings = changed;
        _settings.Save(AppPaths.Settings);
        // As on Mac, the toolbar goes, so the reader sees the page in its new look.
        SleepToolbar();
        Restyle(animated: true);
    }

    string? Place => _places.PlaceShowing(_book.CurrentLocation?.Cfi);

    /// <summary>
    /// Lays the book out for the settings, theme and window as they are now. Animated crossfades from
    /// the old look. Restyles run one at a time; those asked for meanwhile fold into the next.
    /// </summary>
    void Restyle(bool animated, PlaceKeeper.Capture? capture = null)
    {
        _restyleWanted = true;
        _restyleAnimated |= animated;
        _restyleCapture ??= capture ?? _places.Take(Place);
        if (_restyling != null) return;
        _restyling = Run();
        async Task Run()
        {
            // Never finishes before it's stored: with nothing to wait for, it would clear
            // _restyling first and then be stored as finished for good, stopping every later restyle.
            await Task.Yield();
            while (_restyleWanted)
            {
                _restyleWanted = false;
                var wantsAnimation = _restyleAnimated;
                var wanted = _restyleCapture;
                _restyleAnimated = false;
                _restyleCapture = null;
                try { await ApplyLayoutAsync(wantsAnimation, wanted); }
                catch (Exception error) when (error is BookWebViewException or TimeoutException) { Debug.WriteLine(error); }
            }
            _restyling = null;
        }
    }

    /// <summary>
    /// For a book of fixed pages (a PDF), its first page's width over its height, which the book is
    /// sized by (<see cref="BookFrame"/>); null for flowing text, and until the book has said.
    /// </summary>
    double? _pageAspect;
    /// <summary>The open book's printed page labels, which Go to Page goes by first, or null if it has none.</summary>
    IReadOnlyList<string>? _pageLabels;

    /// <summary>Where the book lies on a desk this big, and how many pages across.</summary>
    BookFrame FrameFor(double width, double height) => new(width, height, _settings, _isFullscreen, _pageAspect, FillsDesk);

    // MARK: Zoom

    /// <summary>How the open book's pages are zoomed. Only a book of fixed pages zooms; each book opens at fit.</summary>
    PageZoom _zoom = PageZoom.Fit;
    /// <summary>Fit width was asked for, and nothing since: the pages fill the desk's width.</summary>
    bool _isFitWidth;
    /// <summary>Done once the page has the size <see cref="PlaceViews"/> last gave its view.</summary>
    Task _resizing = Task.CompletedTask;
    /// <summary>The zoom under way, so the next waits its turn.</summary>
    Task _zooming = Task.CompletedTask;

    /// <summary>
    /// A zoomed book of fixed pages has the whole desk to pan in, rather than its pages' own shape, which
    /// would leave fit width the same as fit page.
    /// </summary>
    bool FillsDesk => _pageAspect != null && (_isFitWidth || _zoom.IsPastFit);

    /// <summary>Past fit, a press turns the view as one sheet, and the wheel pans it rather than turning.</summary>
    internal bool TurnsAsOneSheet => _zoom.Pans;
    internal PageZoom ZoomForChecks => _zoom;
    internal Task ZoomingForChecks => _zooming;

    /// <summary>Zooms the open book, one step after another as the commands come (ReaderWindowController.zoomBook).</summary>
    void Zoom(PageZoom.Request request)
    {
        var earlier = _zooming;
        _zooming = ZoomAsync(earlier, request, _openGeneration);
    }

    /// <summary>The largest zoom a step or a pinch goes to, as a multiple of fit page: 400%.</summary>
    const double MaxZoom = 4;

    /// <summary>
    /// Past fit the book takes the whole desk, and back at fit its pages' shape again; fit width takes the
    /// desk first, as it's the desk's width the pages fill.
    /// </summary>
    async Task ZoomAsync(Task earlier, PageZoom.Request request, int generation)
    {
        try { await earlier; } catch (Exception error) { Debug.WriteLine($"An earlier zoom failed: {error.Message}"); }
        // Asked of the book open then: another opened since opens at fit.
        if (generation != _openGeneration) return;
        var file = _book.File;
        if (!_book.IsOpen) return;
        // Zooming in from 400% or more, as fit width can be on pages much taller than wide, leaves the
        // pages as they are (renderers/fixed.js zoomAttribute), fit width included.
        _isFitWidth = request == PageZoom.Request.FitWidth
            || (request == PageZoom.Request.ZoomIn && _isFitWidth && _zoom.Factor >= MaxZoom - 0.01);
        if (_isFitWidth) await LayOutBookAsync();
        if (await _book.SetZoomAsync(request) is not { } zoom || _book.File != file || !_book.IsOpen
            || generation != _openGeneration) return;
        SetZoom(zoom);
        if (FrameFor(_root.ActualWidth, _root.ActualHeight) != _layout)
        {
            await LayOutBookAsync();
            // The same zoom in the book's new size, which may pan where it didn't, or not.
            var again = await _book.SetZoomAsync(_isFitWidth ? PageZoom.Request.FitWidth : PageZoom.Request.Factor(zoom.Factor));
            if (_book.File != file || !_book.IsOpen || generation != _openGeneration) return;
            if (again != null) SetZoom(again);
        }
        // The curl's pictures, and the one the book next opens over, are of its pages at fit, so they're
        // let go as it zooms and made again once it's back.
        RefreshSpreads();
        RememberSpread();
    }

    /// <summary>
    /// The same zoom again in the book's new size, once the zooms asked for are done: a page that panned
    /// may now fit, or the other way about (ReaderWindowController.zoomAgain).
    /// </summary>
    Task ZoomAgainAsync()
    {
        if (!_isFitWidth && !_zoom.IsPastFit) return Task.CompletedTask;
        var generation = _openGeneration;
        return _zooming = Again(_zooming);

        async Task Again(Task earlier)
        {
            try { await earlier; } catch (Exception error) { Debug.WriteLine($"An earlier zoom failed: {error.Message}"); }
            var file = _book.File;
            if (generation != _openGeneration || !_book.IsOpen || (!_isFitWidth && !_zoom.IsPastFit)) return;
            // The page has its new size a moment after the view does.
            await _resizing;
            await _book.SettleAsync();
            var again = await _book.SetZoomAsync(_isFitWidth ? PageZoom.Request.FitWidth : PageZoom.Request.Factor(_zoom.Factor));
            if (again != null && _book.File == file && _book.IsOpen && generation == _openGeneration) SetZoom(again);
        }
    }

    void SetZoom(PageZoom zoom)
    {
        _zoom = zoom;
        ShowOrHideSpine();
        if (_toolbar.IsAwake) RefreshToolbar();
    }

    /// <summary>Lays the book out again where <see cref="FrameFor"/> now puts it, and waits for it to settle there.</summary>
    async Task LayOutBookAsync()
    {
        _layout = FrameFor(_root.ActualWidth, _root.ActualHeight);
        PlaceViews();
        ApplyColors();
        await _book.ApplyStylesAsync(Css(), _layout.Columns, _layout.ColumnWidth, Theme);
        await _book.SettleAsync();
    }

    async Task ApplyLayoutAsync(bool animated, PlaceKeeper.Capture? capture)
    {
        _layout = FrameFor(_root.ActualWidth, _root.ActualHeight);
        var css = Css();
        if (!_book.IsOpen)
        {
            PlaceViews();
            ApplyColors();
            await _book.ApplyStylesAsync(css, _layout.Columns, _layout.ColumnWidth, Theme);
            return;
        }
        var restyles = _book.Css != css || _book.Theme != BookWebView.ThemeName(Theme) || _book.Columns != _layout.Columns
            || _book.ColumnWidth != _layout.ColumnWidth;
        Log.Write($"layout {_layout.Frame} columns {_layout.Columns} restyles={restyles} animated={animated}");
        if (restyles && animated && AnimationsOn) await CoverAsync();
        Log.Write("covered");
        PlaceViews();
        if (restyles) await _book.ApplyStylesAsync(css, _layout.Columns, _layout.ColumnWidth, Theme);
        Log.Write("styled");
        // Read after the restyle, so a page turned meanwhile is kept.
        if (_places.Target(capture) is { } cfi && _book.CurrentLocation?.Cfi != cfi) await _book.GoToCfiAsync(cfi);
        await ZoomAgainAsync();
        if (restyles && _isCovered) await _book.SettleAsync();
        Log.Write("settled");
        ApplyColors();
        Uncover();
        RefreshSpreads();
        if (_book.CurrentLocation is { } here)
        {
            Show(here);
            // A page turned while the layout changed is where the reader now is.
            if (_places.HasTurnedSince(capture)) Keep(here);
            else RememberSpread();
        }
    }

    /// <summary>Lays the old look over the book, so the new one can arrive behind it and fade in.</summary>
    async Task CoverAsync()
    {
        using var png = await _book.SnapshotAsync();
        if (png == null) return;
        var image = new BitmapImage();
        await image.SetSourceAsync(png);
        _cover.Source = image;
        _cover.Opacity = 1;
        _cover.Visibility = Visibility.Visible;
        _isCovered = true;
    }

    void Uncover()
    {
        if (!_isCovered) return;
        _isCovered = false;
        Fade(_cover, 0, () =>
        {
            if (_isCovered) return;
            _cover.Visibility = Visibility.Collapsed;
            _cover.Source = null;
        });
    }

    /// <summary>Puts the book, its spine and edges where the layout says.</summary>
    void PlaceViews()
    {
        var frame = _layout.Frame;
        Put(_bookHost, frame);
        Put(_cover, frame);
        Put(_placeholder, frame);
        PlaceCurl(frame);
        if (Math.Abs(_book.Control.Width - frame.Width) > 0.5) _resizing = ResizedLaterAsync(frame.Width);
        else if (Math.Abs(_book.Control.Height - frame.Height) > 0.5) _resizing = Task.Delay(50);
        _book.Control.Width = frame.Width;
        _book.Control.Height = frame.Height;
        var middle = frame.X + frame.Width / 2;
        Put(_spineLeft, new Box(middle - SpineShadow.Reach, frame.Y, SpineShadow.Reach, frame.Height));
        Put(_spineRight, new Box(middle, frame.Y, SpineShadow.Reach, frame.Height));
        ShowOrHideSpine();
        PlaceTools();
        if (_book.CurrentLocation is { } location && _book.IsOpen) PlaceProgress(location);
        else _progress.Width = 0;
    }

    /// <summary>
    /// A zoomed book's pages pan, and the spine would stay put as they did. Zooming can leave the book's
    /// frame as it was (a spread that already fills the desk's width), so this follows the zoom as well
    /// as the layout.
    /// </summary>
    void ShowOrHideSpine() =>
        _spineLeft.Visibility = _spineRight.Visibility =
            _layout.Columns == 2 && !FillsDesk && (_book.IsOpen || IsShowingLastSpread) ? Visibility.Visible : Visibility.Collapsed;

    internal bool IsSpineShownForChecks => _spineLeft.Visibility == Visibility.Visible;

    /// <summary>
    /// foliate caps columns by the width it's given; the bridge is told the new width once the view
    /// has it, and lays out again holding the place.
    /// </summary>
    async Task ResizedLaterAsync(double width)
    {
        await Task.Delay(50);
        await _book.ResizedAsync(width);
    }

    static void Put(FrameworkElement element, Box box)
    {
        Canvas.SetLeft(element, box.X);
        Canvas.SetTop(element, box.Y);
        element.Width = Math.Max(0, box.Width);
        element.Height = Math.Max(0, box.Height);
    }

    /// <summary>The hairline along the bottom of the desk, full at the end of the book.</summary>
    void PlaceProgress(ReaderLocation location)
    {
        var share = location.IsAtEnd ? 1 : Math.Clamp(location.Fraction, 0, 1);
        _progress.Width = Math.Round(_root.ActualWidth * share);
    }

    /// <summary>The desk, spine and hairline take the theme's colours.</summary>
    void ApplyColors()
    {
        var colors = ReadingCss.Colors(Theme);
        _root.Background = Brush(colors.Desk);
        _progress.Fill = Brush(colors.Soft);
        _notice.Foreground = Brush(colors.Page.WithAlpha(0.75));
        _spineLeft.Fill = SpineBrush(colors.Spine, towardsSpine: true);
        _spineRight.Fill = SpineBrush(colors.Spine, towardsSpine: false);
        // The desk is dark in every theme, so the window's own controls are drawn for a dark ground.
        _root.RequestedTheme = ElementTheme.Dark;
        ApplyToolColors();
    }

    static SolidColorBrush Brush(Rgba color) => new(Windows.UI.Color.FromArgb((byte)Math.Round(color.A * 255), color.R, color.G, color.B));

    static LinearGradientBrush SpineBrush(Rgba spine, bool towardsSpine)
    {
        var brush = new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(towardsSpine ? 0 : 1, 0.5),
            EndPoint = new Windows.Foundation.Point(towardsSpine ? 1 : 0, 0.5),
        };
        foreach (var (location, share) in SpineShadow.Falloff)
            brush.GradientStops.Add(new GradientStop { Offset = location, Color = Windows.UI.Color.FromArgb((byte)Math.Round(spine.A * share * 255), spine.R, spine.G, spine.B) });
        return brush;
    }

    // MARK: Window

    /// <summary>
    /// A resize is a layout change, and the book's landings during it aren't the reader's moves. A
    /// change in the number of pages can't wait, or two columns would squeeze onto one page; otherwise
    /// the restyle waits until the window has kept its size a moment, then goes back to where it began.
    /// </summary>
    void Resized()
    {
        if (_root.ActualWidth <= 0 || _root.ActualHeight <= 0) return;
        if (!_places.IsChangingLayout)
        {
            _places.BeginLayoutChange(Place);
            _isResizeOwnChange = true;
        }
        var wanted = FrameFor(_root.ActualWidth, _root.ActualHeight);
        if (wanted.Columns != _layout.Columns) Restyle(animated: false, _places.LayoutChangeCapture);
        else
        {
            _layout = wanted;
            PlaceViews();
        }
        SettleResize();
    }

    void SettleResize()
    {
        _resizeSettling?.Cancel();
        var settling = _resizeSettling = new CancellationTokenSource();
        _ = Settle();
        async Task Settle()
        {
            try { await Task.Delay(ResizeQuiet, settling.Token); }
            catch (TaskCanceledException) { return; }
            if (!_isResizeOwnChange) return;
            _isResizeOwnChange = false;
            if (_places.IsChangingLayout) Restyle(animated: false, _places.EndLayoutChange());
        }
    }

    /// <summary>Full screen has larger text and a wider book; its change is one layout change.</summary>
    public void SetFullscreen(bool on)
    {
        if (on == _isFullscreen) return;
        if (!_places.IsChangingLayout) _places.BeginLayoutChange(Place);
        _isResizeOwnChange = true;
        _isFullscreen = on;
        if (!on) SetAwake(_toolbar.IsAwake);
        RefreshToolbar();
        SettleResize();
    }

    // MARK: Notices

    public void ShowNotice(string text)
    {
        _noticeFading?.Cancel();
        _notice.Text = text;
        Fade(_notice, 1);
        var fading = _noticeFading = new CancellationTokenSource();
        _ = Later();
        async Task Later()
        {
            try { await Task.Delay(NoticeDuration, fading.Token); }
            catch (TaskCanceledException) { return; }
            Fade(_notice, 0);
        }
    }

    void HideNotice()
    {
        _noticeFading?.Cancel();
        _notice.Opacity = 0;
    }

    /// <summary>Fades an element's opacity with the app's 200 ms ease-out, or at once with animations off.</summary>
    void Fade(UIElement element, double to, Action? done = null)
    {
        if (!AnimationsOn)
        {
            element.Opacity = to;
            done?.Invoke();
            return;
        }
        var animation = new DoubleAnimation
        {
            To = to,
            Duration = new Duration(Motion),
            EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut },
        };
        Storyboard.SetTarget(animation, element);
        Storyboard.SetTargetProperty(animation, "Opacity");
        var storyboard = new Storyboard();
        storyboard.Children.Add(animation);
        storyboard.Completed += (_, _) =>
        {
            element.Opacity = to;
            done?.Invoke();
        };
        storyboard.Begin();
    }
}
