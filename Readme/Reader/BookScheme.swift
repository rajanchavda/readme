import Foundation
import WebKit

/// Serves `readme-book://app/…`: the bundled `Web` folder, plus the current book at a path that
/// changes with each open. Files are read away from the main thread and streamed in chunks.
@MainActor
final class BookScheme: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "readme-book"
    nonisolated static let readerURL = URL(string: "readme-book://app/reader.html")!
    /// foliate's README requires scripts to be blocked by CSP: WebKit needs `allow-scripts` on its
    /// iframes, and they inherit this policy through their `blob:` URLs.
    /// `style-src` names `blob:` because `*` doesn't cover it, and foliate serves a book's stylesheets
    /// from `blob:` URLs.
    /// PDF.js compiles its JPEG 2000, JBIG2 and colour decoders from WebAssembly, which needs
    /// `'wasm-unsafe-eval'` (it allows `WebAssembly.compile`, not `eval`), and starts a module
    /// worker, from `blob:` when it thinks the worker's origin differs from the page's.
    nonisolated static let contentSecurityPolicy = "default-src 'self' blob: readme-book:; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; connect-src 'self' blob: readme-book:; img-src * blob: data: readme-book:; style-src * blob: 'unsafe-inline'; font-src * blob: data: readme-book:"

    private nonisolated static let host = "app"
    private static let bookFolder = "/book/"
    private nonisolated static let chunkSize = 256 * 1024

    private let webRoot: URL
    private var bookPath: String?
    private var bookFile: URL?
    /// The book's type, from its format. Its own bytes say, as an import's staged copy has no extension.
    private var bookType = "application/octet-stream"
    /// Keyed by an ID of our own. A stopped task's address can be reused by a new one, and a reader
    /// still winding down must not be able to write to that.
    private var running: [UUID: any WKURLSchemeTask] = [:]
    private var readers: [UUID: Task<Void, Never>] = [:]
    private var ids: [ObjectIdentifier: UUID] = [:]

    init(webRoot: URL) {
        self.webRoot = webRoot
    }

    /// The reader page, whatever query it's asked for with.
    nonisolated static func isReader(_ url: URL) -> Bool {
        url.scheme == scheme && url.host == host && url.path == readerURL.path
    }

    /// The reader page, tagged so its `ready` message can be told from an earlier page's.
    nonisolated static func readerURL(load: String) -> URL {
        URL(string: "\(readerURL.absoluteString)?load=\(load)")!
    }

    /// Makes `file` available to the page and returns the URL to fetch it from.
    func serve(book file: URL) -> URL {
        let path = Self.bookFolder + UUID().uuidString
        bookPath = path
        bookFile = file
        bookType = BookFormats.standard.detect(file)?.mimeTypes.first ?? "application/octet-stream"
        return URL(string: "\(Self.scheme)://\(Self.host)\(path)")!
    }

    /// The file under `root` for a request path, or nil if the path is empty or leaves `root`.
    nonisolated static func resourceURL(forPath path: String, in root: URL) -> URL? {
        let relative = path.drop { $0 == "/" }
        guard !relative.isEmpty else { return nil }
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = root.appendingPathComponent(String(relative))
            .standardizedFileURL.resolvingSymlinksInPath()
        return candidate.path.hasPrefix(rootPath + "/") ? candidate : nil
    }

    /// What a request for the book asks for. PDF.js reads a PDF in ranges, so it never has to hold
    /// the whole file; a query is used, not a `Range` header, as the book is matched by path alone.
    enum BookRead: Equatable, Sendable {
        /// No query: the whole file.
        case whole
        /// `?length`: the file's size in bytes, as text.
        case length
        /// `?from=a&to=b`: bytes `a..<b`, half-open like `Blob.slice`.
        case range(Range<UInt64>)
        case invalid
    }

    nonisolated static func bookRead(for url: URL) -> BookRead {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.isEmpty else {
            return .whole
        }
        if items.count == 1, items[0].name == "length" { return .length }
        let names = Set(items.map(\.name))
        guard items.count == 2, names == ["from", "to"],
              let from = items.first(where: { $0.name == "from" })?.value.flatMap(UInt64.init),
              let to = items.first(where: { $0.name == "to" })?.value.flatMap(UInt64.init),
              from <= to
        else { return .invalid }
        return .range(from..<to)
    }

    /// A range cut to the file, so asking past the end gets what's there.
    nonisolated static func clamp(_ range: Range<UInt64>, toLength length: UInt64) -> Range<UInt64> {
        min(range.lowerBound, length)..<min(range.upperBound, length)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = UUID()
        ids[ObjectIdentifier(task)] = id
        running[id] = task
        let url = task.request.url
        let file = fileToServe(for: url)
        let isReader = url.map(Self.isReader) ?? false
        let read: BookRead? = file != nil && file == bookFile ? url.map(Self.bookRead) : nil
        let bookType = bookType
        readers[id] = Task.detached { [weak self] in
            await Self.stream(file, id: id, isReader: isReader, book: read, bookType: bookType, to: self)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        guard let id = ids.removeValue(forKey: ObjectIdentifier(task)) else { return }
        running[id] = nil
        readers.removeValue(forKey: id)?.cancel()
    }

    private func fileToServe(for url: URL?) -> URL? {
        guard let url, url.scheme == Self.scheme, url.host == Self.host else { return nil }
        if url.path.hasPrefix(Self.bookFolder) {
            return url.path == bookPath ? bookFile : nil
        }
        return Self.resourceURL(forPath: url.path, in: webRoot)
    }

    /// `book` is what the request asks of the book, or nil when it isn't for the book, which is served
    /// whole as `bookType`.
    private nonisolated static func stream(
        _ file: URL?, id: UUID, isReader: Bool, book: BookRead?, bookType: String, to scheme: BookScheme?
    ) async {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else {
            await scheme?.respond(id, status: 404, length: 0, mimeType: "text/plain", isReader: false)
            await scheme?.finish(id, error: nil)
            return
        }
        defer { try? handle.close() }
        let length = (try? handle.seekToEnd()) ?? 0
        do {
            var range = 0..<length
            var mimeType = book == nil ? mimeType(for: file) : bookType
            switch book {
            case .invalid:
                await scheme?.respond(id, status: 400, length: 0, mimeType: "text/plain", isReader: false)
                await scheme?.finish(id, error: nil)
                return
            case .length:
                let body = Data(String(length).utf8)
                await scheme?.respond(id, status: 200, length: UInt64(body.count), mimeType: "text/plain", isReader: false)
                await scheme?.deliver(id, body)
                await scheme?.finish(id, error: nil)
                return
            case .range(let asked):
                range = clamp(asked, toLength: length)
                mimeType = "application/octet-stream"
            case .whole, nil:
                break
            }
            try handle.seek(toOffset: range.lowerBound)
            await scheme?.respond(id, status: 200, length: UInt64(range.count), mimeType: mimeType, isReader: isReader)
            var left = range.count
            while !Task.isCancelled, left > 0,
                  let chunk = try handle.read(upToCount: min(chunkSize, left)), !chunk.isEmpty {
                left -= chunk.count
                await scheme?.deliver(id, chunk)
            }
            await scheme?.finish(id, error: nil)
        } catch {
            await scheme?.finish(id, error: error)
        }
    }

    // WebKit throws an exception if a task it has stopped is sent anything, so each of these
    // checks that the task is still running.

    private func respond(_ id: UUID, status: Int, length: UInt64, mimeType: String, isReader: Bool) {
        guard let task = running[id], let url = task.request.url else { return }
        var headers = ["Content-Type": mimeType, "Content-Length": String(length), "Cache-Control": "no-store"]
        if isReader { headers["Content-Security-Policy"] = Self.contentSecurityPolicy }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
    }

    private func deliver(_ id: UUID, _ data: Data) {
        running[id]?.didReceive(data)
    }

    private func finish(_ id: UUID, error: (any Error)?) {
        guard let task = running.removeValue(forKey: id) else { return }
        readers[id] = nil
        ids[ObjectIdentifier(task)] = nil
        if let error { task.didFailWithError(error) } else { task.didFinish() }
    }

    nonisolated static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "wasm": "application/wasm"
        case "css": "text/css; charset=utf-8"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        default: "application/octet-stream"
        }
    }
}
