using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Readme.Core.Library;
using Readme.Core.Model;
using Readme.Core.Storage;

namespace Readme.App.Library;

/// <summary>
/// Putting a book's title and author right (BookDetailsSheet.swift). Only what the library calls it
/// changes, never the file.
/// </summary>
sealed class BookDetailsDialog
{
    readonly ContentDialog _dialog;
    readonly TextBox _title = Field("Title");
    readonly TextBox _author = Field("Author");

    public BookDetailsDialog(LibraryStore library, Book book, XamlRoot root)
    {
        _title.Text = book.Title;
        _author.Text = book.Author ?? "";
        var content = new StackPanel { Spacing = 16, Width = 352 };
        content.Children.Add(Group("Title", _title));
        content.Children.Add(Group("Author", _author));
        _dialog = new ContentDialog
        {
            Title = "Edit Details",
            Content = content,
            PrimaryButtonText = "Save",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = root,
            RequestedTheme = ElementTheme.Dark,
            Background = ShelfStyle.Brush(ShelfStyle.Top),
        };
        _dialog.PrimaryButtonClick += (_, e) => e.Cancel = !library.EditDetails(book.Id, _title.Text, _author.Text);
        _title.TextChanged += (_, _) => Refresh();
        _dialog.Opened += (_, _) =>
        {
            _title.Focus(FocusState.Programmatic);
            _title.SelectAll();
        };
        Refresh();
    }

    public ContentDialog Dialog => _dialog;

    public Task<ContentDialogResult> ShowAsync() => _dialog.ShowAsync().AsTask();

    /// <summary>For the self-checks: types the details, as a person would.</summary>
    internal void Type(string title, string author) => (_title.Text, _author.Text) = (title, author);
    internal bool CanSave => _dialog.IsPrimaryButtonEnabled;

    void Refresh() => _dialog.IsPrimaryButtonEnabled = EditedDetails.Clean(_title.Text, _author.Text) != null;

    static TextBox Field(string name)
    {
        var box = new TextBox { FontFamily = BundledFonts.EbGaramond, FontSize = 17 };
        AutomationProperties.SetName(box, name);
        return box;
    }

    static StackPanel Group(string name, TextBox field)
    {
        var group = new StackPanel { Spacing = 6 };
        group.Children.Add(ShelfStyle.Line(name, 14, ShelfStyle.Muted));
        group.Children.Add(field);
        return group;
    }
}
