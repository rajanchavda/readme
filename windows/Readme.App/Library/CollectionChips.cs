using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Readme.Core.Layout;
using Readme.Core.Library;
using Readme.Core.Model;
using Readme.Core.Storage;
using Windows.UI;

namespace Readme.App.Library;

/// <summary>
/// The row of chips on the search's line (CollectionChips.swift): All, Reading and Finished when they
/// have books, the collections by name, then +. Chips that don't fit go into a More chip's menu, and
/// the active one is always on the row. Choosing a chip, + and the chips' Rename… and Delete Collection
/// go through <see cref="ShelfCollections"/>, which the shelf watches.
/// </summary>
sealed class CollectionChips
{
    public const double Height = 30;
    const double Padding = 14;
    const double FontSize = 16;

    readonly LibraryStore _library;
    readonly ShelfCollections _collections;
    readonly StackPanel _row = new() { Orientation = Orientation.Horizontal, Spacing = ChipRowLayout.Gap, Height = Height };
    static readonly Readme.Core.Library.GeneratedCover.Measure Measure =
        BundledFonts.Measurer(BundledFonts.EbGaramond, FontWeights.Normal, Windows.UI.Text.FontStyle.Normal);

    public CollectionChips(LibraryStore library, ShelfCollections collections)
    {
        _library = library;
        _collections = collections;
        AutomationProperties.SetName(_row, "Collections");
    }

    public FrameworkElement Root => _row;

    sealed record Chip(ShelfFilter Filter, string Name)
    {
        /// <summary>The collection it is, if it's one: only those can be renamed or deleted.</summary>
        public Guid? CollectionId => Filter is ShelfFilter.Collection c ? c.Id : null;
    }

    /// <summary>Lays the row out again for <paramref name="available"/> room, between its start and the search.</summary>
    public void Show(double available)
    {
        var books = _library.Books;
        var chips = new List<Chip> { new(ShelfFilter.All, "All") };
        chips.AddRange(ShelfCollections.BuiltInChips(books).Select(f => new Chip(f, f == ShelfFilter.Reading ? "Reading" : "Finished")));
        chips.AddRange(_library.Collections.Select(c => new Chip(new ShelfFilter.Collection(c.Id), c.Name)));
        var active = _collections.FilterIn(_library);
        var activeIndex = Math.Max(0, chips.FindIndex(c => c.Filter == active));
        var fit = ChipRowLayout.Fit(chips.Select(c => Width(c.Name)).ToList(), activeIndex, available,
            moreWidth: Width("99 more") + 16, addWidth: Height);

        _row.Children.Clear();
        foreach (var index in fit.Visible) _row.Children.Add(ChipButton(chips[index], index == activeIndex));
        if (fit.Overflow.Count > 0) _row.Children.Add(MoreChip(fit.Overflow.Select(i => chips[i]).ToList()));
        _row.Children.Add(AddButton());
    }

    /// <summary>A chip's width with <paramref name="name"/> in it: the text, its padding and its outline.</summary>
    public static double Width(string name) => Math.Ceiling(Measure(name, FontSize)) + 2 * Padding + 2;

    Button ChipButton(Chip chip, bool isActive)
    {
        var button = Styled(new Button(), isActive);
        button.Content = Label(chip.Name);
        button.Click += (_, _) => _collections.Filter = chip.Filter;
        AutomationProperties.SetName(button, chip.CollectionId == null ? chip.Name : $"{chip.Name}, collection");
        if (isActive) AutomationProperties.SetItemStatus(button, "selected");
        if (chip.CollectionId is { } id)
        {
            var menu = new MenuFlyout();
            var rename = new MenuFlyoutItem { Text = "Rename…" };
            rename.Click += (_, _) => _collections.Sheet = new CollectionSheet.Rename(id);
            var delete = new MenuFlyoutItem { Text = "Delete Collection" };
            delete.Click += (_, _) => AskToDelete(id);
            menu.Items.Add(rename);
            menu.Items.Add(delete);
            button.ContextFlyout = menu;
        }
        return button;
    }

    DropDownButton MoreChip(IReadOnlyList<Chip> chips)
    {
        var more = Styled(new DropDownButton(), false);
        more.Content = Label($"{chips.Count} more");
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft };
        foreach (var chip in chips)
        {
            var item = new MenuFlyoutItem { Text = chip.Name };
            item.Click += (_, _) => _collections.Filter = chip.Filter;
            menu.Items.Add(item);
        }
        more.Flyout = menu;
        AutomationProperties.SetName(more, $"{chips.Count} more collections");
        return more;
    }

    Button AddButton()
    {
        var add = Styled(new Button(), false);
        add.Width = Height;
        add.Padding = new Thickness(0);
        add.Content = new FontIcon { Glyph = "", FontSize = 12 };
        add.Click += (_, _) => _collections.Sheet = new CollectionSheet.Create([]);
        ToolTipService.SetToolTip(add, "New Collection");
        AutomationProperties.SetName(add, "New Collection");
        return add;
    }

    /// <summary>An empty collection goes at once; one with books in it asks first.</summary>
    void AskToDelete(Guid id)
    {
        if (ShelfCollections.Shown(_library.Books, id).Count == 0) _collections.Delete(id, _library);
        else _collections.ConfirmingDelete = id;
    }

    static TextBlock Label(string text) => new()
    {
        Text = text,
        FontFamily = BundledFonts.EbGaramond,
        FontSize = FontSize,
        TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>
    /// A capsule as tall as the search field: filled cream when it's the one showing, and otherwise
    /// solid like the search field, so covers scrolling under the row don't show through, with a faint
    /// outline.
    /// </summary>
    public static T Styled<T>(T button, bool isActive) where T : ContentControl
    {
        button.Height = Height;
        button.Padding = new Thickness(Padding, 0, Padding, 0);
        button.CornerRadius = new CornerRadius(Height / 2);
        button.BorderThickness = new Thickness(1);
        button.FontFamily = BundledFonts.EbGaramond;
        button.FontSize = FontSize;
        button.VerticalAlignment = VerticalAlignment.Center;
        var fill = isActive ? ShelfStyle.Text : ShelfStyle.Field;
        var ink = isActive ? ShelfStyle.Bottom : ShelfStyle.Soft;
        var edge = isActive ? ShelfStyle.Text : Mix(ShelfStyle.Field, ShelfStyle.Text, 0.14);
        var hover = isActive ? ShelfStyle.Text : Mix(ShelfStyle.Field, ShelfStyle.Text, 0.06);
        var pressed = isActive ? ShelfStyle.Soft : Mix(ShelfStyle.Field, ShelfStyle.Text, 0.12);
        button.Background = ShelfStyle.Brush(fill);
        button.Foreground = ShelfStyle.Brush(ink);
        button.BorderBrush = ShelfStyle.Brush(edge);
        foreach (var (state, color) in new[] { ("PointerOver", hover), ("Pressed", pressed) })
        {
            button.Resources[$"ButtonBackground{state}"] = ShelfStyle.Brush(color);
            button.Resources[$"ButtonForeground{state}"] = ShelfStyle.Brush(ink);
            button.Resources[$"ButtonBorderBrush{state}"] = ShelfStyle.Brush(edge);
        }
        return button;
    }

    /// <summary><paramref name="over"/> laid over <paramref name="under"/> at <paramref name="share"/> opacity, as one solid colour.</summary>
    static Color Mix(Color under, Color over, double share) => Color.FromArgb(255,
        (byte)Math.Round(under.R + (over.R - under.R) * share),
        (byte)Math.Round(under.G + (over.G - under.G) * share),
        (byte)Math.Round(under.B + (over.B - under.B) * share));

    /// <summary>For the self-checks: the chips on the row, active marked, and what's in the More menu.</summary>
    internal (IReadOnlyList<string> Row, IReadOnlyList<string> More) Shown()
    {
        var row = new List<string>();
        var more = new List<string>();
        foreach (var child in _row.Children)
        {
            if (child is DropDownButton drop)
            {
                row.Add(((TextBlock)drop.Content).Text + " ▾");
                more.AddRange(((MenuFlyout)drop.Flyout).Items.OfType<MenuFlyoutItem>().Select(i => i.Text));
            }
            else if (child is Button { Content: TextBlock text } button)
                row.Add(AutomationProperties.GetItemStatus(button) == "selected" ? $"[{text.Text}]" : text.Text);
            else row.Add("+");
        }
        return (row, more);
    }

    internal DropDownButton? MoreButton => _row.Children.OfType<DropDownButton>().FirstOrDefault();
}
