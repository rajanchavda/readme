import AppKit

/// A quote picture on its way out of the app. Only ever to where the reader sends it.
@MainActor
enum QuoteExport {
    /// Holds the files handed to the share menu.
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("QuotePictures", isDirectory: true)
    }

    static func copy(_ png: Data, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setData(png, forType: .png)
    }

    /// The picture as a file named for its book, which is the name an email or AirDrop shows.
    static func shareFile(_ png: Data, title: String, in folder: URL = QuoteExport.folder) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(QuotePicture.fileName(for: title))
        try png.write(to: file, options: .atomic)
        return file
    }

    static func emptyFolder(_ folder: URL = QuoteExport.folder) {
        try? FileManager.default.removeItem(at: folder)
    }
}
