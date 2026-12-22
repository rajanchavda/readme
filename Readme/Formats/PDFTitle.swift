import Foundation

/// The title a PDF is listed by. A PDF's title is often what made it rather than what it is:
/// "Untitled", the name of the Word file it came from, or empty. Those give way to the file's name.
enum PDFTitle {
    private static let wordPrefix = "Microsoft Word - "
    private static let fileNameEndings = [".doc", ".docx", ".pdf"]

    static func clean(_ title: String?, fileName: String) -> String {
        var title = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.hasPrefix(wordPrefix) {
            title = String(title.dropFirst(wordPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lowered = title.lowercased()
        if title.isEmpty || lowered == "untitled" || fileNameEndings.contains(where: lowered.hasSuffix) {
            return fileName
        }
        return title
    }
}
