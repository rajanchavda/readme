namespace Readme.Core.Zip;

public enum ImportError
{
    /// <summary>Not a book in any format Readme reads.</summary>
    NotABook,
    /// <summary>Locked with DRM, which the app can't open.</summary>
    CopyProtected,
    /// <summary>A book that couldn't be copied or opened.</summary>
    Unreadable,
    /// <summary>A PDF that needs a password to open, which Readme doesn't ask for.</summary>
    PasswordProtected,
}

public sealed class ImportException(ImportError error) : Exception(error.ToString())
{
    public ImportError Error { get; } = error;
}
