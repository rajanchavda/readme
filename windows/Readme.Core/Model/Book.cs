using System.Text.Json.Serialization;

namespace Readme.Core.Model;

/// <summary>
/// A book in the library, as <c>library.json</c> keeps it (Book.swift). <see cref="Id"/> is the
/// SHA-256 of the file (see <see cref="BookId"/>), so the same book is the same wherever it came from.
/// A field marked required must be in the file, or the whole file is unreadable, as on Mac.
/// </summary>
public sealed record Book
{
    public required string Id { get; init; }
    public required string Title { get; init; }
    public string? Author { get; init; }
    /// <summary>The copy's name in the library's Books folder, <c>&lt;id&gt;.&lt;StoredExtension&gt;</c> for its format.</summary>
    public required string FileName { get; init; }
    public required bool HasCover { get; init; }
    public required DateTimeOffset AddedAt { get; init; }
    public DateTimeOffset? LastReadAt { get; init; }
    /// <summary>Where the reader left off, as the shelf shows it.</summary>
    public string? ChapterTitle { get; init; }
    public double? ChapterMinutesLeft { get; init; }
    /// <summary>When the reader pinned it to the front of the shelf, or null if it isn't pinned.</summary>
    public DateTimeOffset? PinnedAt { get; init; }
    /// <summary>
    /// The collections it's in. Always written, even empty, as Swift writes it; a file from before
    /// collections has none, which reads as empty.
    /// </summary>
    [JsonPropertyName("collectionIDs")]
    public IReadOnlyList<Guid> CollectionIds { get; init; } = [];
    /// <summary>How far through the book the reader is, 0 to 1, or null if it's never been opened.</summary>
    public double? Progress { get; init; }
    /// <summary>When it was finished, by turning past the end or by hand, or null if it isn't.</summary>
    public DateTimeOffset? FinishedAt { get; init; }

    /// <summary>A book never read counts from when it was added.</summary>
    [JsonIgnore]
    public DateTimeOffset Recency => LastReadAt ?? AddedAt;

    [JsonIgnore]
    public bool IsStarted => Progress != null;

    [JsonIgnore]
    public bool IsFinished => FinishedAt != null;

    /// <summary>How far through the book a place is: all the way on the last spread, as its fraction stays below 1.</summary>
    public static double ProgressOf(ReaderLocation location) => location.IsAtEnd ? 1 : Math.Clamp(location.Fraction, 0, 1);

    /// <summary>Equal field by field, the collections by their contents, as Swift's Equatable compares them.</summary>
    public bool Equals(Book? other) =>
        other is not null && Id == other.Id && Title == other.Title && Author == other.Author && FileName == other.FileName
        && HasCover == other.HasCover && AddedAt == other.AddedAt && LastReadAt == other.LastReadAt
        && ChapterTitle == other.ChapterTitle && ChapterMinutesLeft == other.ChapterMinutesLeft && PinnedAt == other.PinnedAt
        && CollectionIds.SequenceEqual(other.CollectionIds) && Progress == other.Progress && FinishedAt == other.FinishedAt;

    public override int GetHashCode() => HashCode.Combine(Id, Title, AddedAt, LastReadAt, PinnedAt, CollectionIds.Count, Progress, FinishedAt);
}
