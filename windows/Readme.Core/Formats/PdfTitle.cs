namespace Readme.Core.Formats;

/// <summary>
/// The title a PDF is listed by (PDFTitle.swift). A PDF's title is often what made it rather than what
/// it is: "Untitled", the name of the Word file it came from, or empty. Those give way to the file's name.
/// </summary>
public static class PdfTitle
{
    const string WordPrefix = "Microsoft Word - ";
    static readonly string[] FileNameEndings = [".doc", ".docx", ".pdf"];

    public static string Clean(string? title, string fileName)
    {
        var cleaned = (title ?? "").Trim();
        if (cleaned.StartsWith(WordPrefix, StringComparison.Ordinal)) cleaned = cleaned[WordPrefix.Length..].Trim();
        var lowered = cleaned.ToLowerInvariant();
        if (cleaned.Length == 0 || lowered == "untitled" || FileNameEndings.Any(lowered.EndsWith)) return fileName;
        return cleaned;
    }
}
