namespace Readme.Core.Zip;

public enum ImportError
{
    /// <summary>Not an EPUB at all.</summary>
    NotAnEpub,
    /// <summary>Locked with DRM, which the app can't open.</summary>
    CopyProtected,
    /// <summary>An EPUB that couldn't be copied or opened.</summary>
    Unreadable,
}

public sealed class ImportException(ImportError error) : Exception(error.ToString())
{
    public ImportError Error { get; } = error;
}
