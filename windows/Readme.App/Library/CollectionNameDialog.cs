using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Readme.Core.Library;
using Readme.Core.Model;
using Readme.Core.Storage;

namespace Readme.App.Library;

/// <summary>
/// Naming a collection (CollectionNameSheet.swift): a new one, with the books it was asked for from, or
/// one being renamed. A name that's taken already, whatever its case, puts the books in that one; a
/// rename to another collection's name says so and can't be saved.
/// </summary>
sealed class CollectionNameDialog
{
    const double ContentWidth = 352;

    readonly LibraryStore _library;
    readonly CollectionSheet _sheet;
    readonly ContentDialog _dialog;
    readonly TextBox _name = new() { MaxLength = BookCollection.MaxNameLength, FontFamily = BundledFonts.EbGaramond, FontSize = 17 };
    readonly TextBlock _conflict = ShelfStyle.Line("", 14, ShelfStyle.Muted, italic: true);

    public CollectionNameDialog(LibraryStore library, CollectionSheet sheet, XamlRoot root)
    {
        _library = library;
        _sheet = sheet;
        var isCreating = sheet is CollectionSheet.Create;
        if (sheet is CollectionSheet.Rename rename) _name.Text = library.Collection(rename.Id)?.Name ?? "";
        AutomationProperties.SetName(_name, "Name");
        _conflict.Visibility = Visibility.Collapsed;
        _conflict.TextWrapping = TextWrapping.Wrap;

        var content = new StackPanel { Spacing = 16, Width = ContentWidth };
        var nameGroup = new StackPanel { Spacing = 6 };
        nameGroup.Children.Add(ShelfStyle.Line("Name", 14, ShelfStyle.Muted));
        nameGroup.Children.Add(_name);
        nameGroup.Children.Add(_conflict);
        content.Children.Add(nameGroup);
        var suggestions = BookCollection.Suggestions(library.Collections);
        if (isCreating && suggestions.Count > 0)
        {
            var group = new StackPanel { Spacing = 8 };
            group.Children.Add(ShelfStyle.Line("Suggestions", 14, ShelfStyle.Muted));
            group.Children.Add(Wrapped(suggestions));
            content.Children.Add(group);
        }
        var ids = sheet is CollectionSheet.Create create ? create.BookIds : [];
        if (ShelfSelection.AddsLine(ids.Count) is { } adds) content.Children.Add(ShelfStyle.Line(adds, 15, ShelfStyle.Muted, italic: true));

        _dialog = new ContentDialog
        {
            Title = isCreating ? "New Collection" : "Rename Collection",
            Content = content,
            PrimaryButtonText = isCreating ? "Create" : "Save",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = root,
            RequestedTheme = ElementTheme.Dark,
            Background = ShelfStyle.Brush(ShelfStyle.Top),
        };
        _dialog.PrimaryButtonClick += (_, e) =>
        {
            if (!CanCommit) e.Cancel = true;
            else Commit();
        };
        _name.TextChanged += (_, _) => Refresh();
        _dialog.Opened += (_, _) => _name.Focus(FocusState.Programmatic);
        Refresh();
    }

    public ContentDialog Dialog => _dialog;

    public Task<ContentDialogResult> ShowAsync() => _dialog.ShowAsync().AsTask();

    /// <summary>For the self-checks: types a name, as a person would.</summary>
    internal void Type(string name) => _name.Text = name;
    internal string? ConflictLine => _conflict.Visibility == Visibility.Visible ? _conflict.Text : null;
    internal bool CanSave => _dialog.IsPrimaryButtonEnabled;

    string? Conflict => _sheet is CollectionSheet.Rename rename ? ShelfSelection.RenameConflict(_name.Text, rename.Id, _library.Collections) : null;

    bool CanCommit => BookCollection.CleanName(_name.Text) != null && Conflict == null;

    void Refresh()
    {
        var conflict = Conflict;
        _conflict.Text = conflict ?? "";
        _conflict.Visibility = conflict == null ? Visibility.Collapsed : Visibility.Visible;
        _dialog.IsPrimaryButtonEnabled = CanCommit;
    }

    void Commit()
    {
        switch (_sheet)
        {
            case CollectionSheet.Create create:
                // A name that's taken already, whatever its case, puts the books in that one.
                if (_library.CreateCollection(_name.Text) is { } collection) _library.SetCollection(collection.Id, true, create.BookIds);
                break;
            case CollectionSheet.Rename rename:
                _library.RenameCollection(rename.Id, _name.Text);
                break;
        }
    }

    /// <summary>The suggestions as chips, in lines that wrap at the dialog's width. Clicking one fills in the name.</summary>
    StackPanel Wrapped(IReadOnlyList<string> names)
    {
        var lines = new StackPanel { Spacing = 6 };
        StackPanel? line = null;
        double used = 0;
        foreach (var name in names)
        {
            var width = CollectionChips.Width(name);
            if (line == null || used + width > ContentWidth)
            {
                line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                lines.Children.Add(line);
                used = 0;
            }
            var chip = CollectionChips.Styled(new Button { Content = name }, false);
            chip.Click += (_, _) =>
            {
                _name.Text = name;
                _name.SelectionStart = name.Length;
            };
            line.Children.Add(chip);
            used += width + 6;
        }
        return lines;
    }
}
