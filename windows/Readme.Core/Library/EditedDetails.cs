namespace Readme.Core.Library;

/// <summary>A book's title and author as the reader typed them (EditedDetails.swift).</summary>
public sealed record EditedDetails(string Title, string? Author)
{
    /// <summary>Without spaces at either end. Null when there's no title; an empty author is no author.</summary>
    public static EditedDetails? Clean(string title, string author)
    {
        title = title.Trim();
        author = author.Trim();
        return title.Length == 0 ? null : new EditedDetails(title, author.Length == 0 ? null : author);
    }
}
