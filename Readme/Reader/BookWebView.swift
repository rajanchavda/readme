import AppKit
import OSLog
import WebKit

enum BookWebViewError: Error, Equatable {
    case unreadable
    case openFailed(String)
    case javaScript(String)
    case timedOut
    case superseded
    /// A PDF that needs a password, which formats/pdf.js says with `passwordCode`.
    case passwordProtected

    /// What formats/pdf.js rejects with for a PDF that needs a password (`PASSWORD_REQUIRED`).
    static let passwordCode = "readme:password-required"
}

/// Shows one book, paginated by foliate-js in a `WKWebView`, through its format's web adapter.
///
/// To use it offscreen, host it in a window: `webView` is exposed for `takeSnapshot`. It keeps
/// working in a window that isn't on screen, although WebKit slows the page's timers there.
///
/// `next()`, `previous()` and the `go` methods return the new location, or nil if nothing moved.
/// They run in the order they're called, so turns fired quickly are all honoured.
/// `onRelocate` hears each settled location once, whatever caused it, and not the stops on the way.
/// Parts of the reader that have to follow the book, whoever moves it, add a relocation listener,
/// which hears the same and leaves `onRelocate` to the window.
@MainActor
final class BookWebView: NSView {
    var onRelocate: ((ReaderLocation) -> Void)?
    /// Hears a link in the book being followed, and again when it's landed, after its relocation.
    /// `landed` says which.
    var onLink: ((_ landed: Bool) -> Void)?
    /// Hears the reader select words worth marking, or nil when the selection is gone.
    var onSelection: ((SelectionInfo?) -> Void)?
    /// Hears a click on a highlight: its CFI and where it is on the page.
    var onHighlightClicked: ((_ cfi: String, _ rect: CGRect) -> Void)?
    private var relocationListeners: [(ReaderLocation) -> Void] = []
    private var linkListeners: [(_ landed: Bool) -> Void] = []
    /// Counts relocations heard, so a reply can tell whether one came in while it was on its way.
    private var relocationsHeard = 0
    private(set) var currentLocation: ReaderLocation?
    /// The book that's open, its styles and its column limit, so a second view can be made to match.
    private(set) var bookURL: URL?
    private(set) var css = ""
    private(set) var columns = 2
    /// The width, in points, columns should have, or nil to let foliate pick. See `SpreadLayout`.
    private(set) var columnWidth: Double?
    /// How its pages are zoomed, as `setZoom` last answered. Each book opens at fit.
    private(set) var zoom = PageZoom.fit
    /// The theme, which a book of fixed pages (a PDF) is tinted or inverted for, as its own colours
    /// can't be restyled. Flowing text takes the theme from `css`.
    private(set) var theme = Theme.paper
    var isBookOpen: Bool { isOpen }
    let webView: WKWebView
    /// Messages the page sent that weren't the bridge's. Nothing in a book should be able to send any.
    private(set) var rejectedMessageCount = 0

    /// Must outlast bridge.js's own 15 s limit on commands.
    static let commandTimeout: Duration = .seconds(20)
    private static let openTimeout: Duration = .seconds(60)
    private static let loadTimeout: Duration = .seconds(15)
    nonisolated static let defaultRemoteBlockRules = #"""
        [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]
        """#
    private static let log = Logger(subsystem: "com.rajanchavda.Readme", category: "BookWebView")

    /// Internal, not private, so tests can serve a book of their own.
    let scheme: BookScheme
    private let delegate = BookWebViewDelegate()
    private var isOpen = false
    private var isBlockingRemoteLoads = false
    /// Replaceable so tests can make the compile fail.
    var remoteBlockRules = BookWebView.defaultRemoteBlockRules
    /// Runs when a reply carrying a location has arrived, before the location is used. Tests use it
    /// to have a relocation overtake the reply, as one can when it's queued ahead of the reply's
    /// continuation.
    var replyArrived: (() async -> Void)?
    private var openGeneration = 0
    private var pendingLoad: CheckedContinuation<Void, any Error>?
    /// The navigation `pendingLoad` waits on, and the tag its `ready` message will carry. WebKit
    /// also reports on loads that have been replaced, which mustn't settle a newer one.
    private var pendingNavigation: WKNavigation?
    private var pendingLoadID: String?
    private var loadCount = 0
    private var relayoutTask: Task<Void, Never>?
    /// The call running bridge.js's `open`. Replacing the page can leave it unanswered.
    private var openReply: Reply?
    private var loadTimer: Task<Void, Never>?

    override convenience init(frame: NSRect) {
        self.init(frame: frame, formats: .standard)
    }

    /// A view that opens `formats`. Those that bring their own web adapter (`BookFormat.webAdapter`)
    /// have it added to the reader page before its modules load.
    init(frame: NSRect, formats: BookFormats) {
        let webRoot = Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true)
        scheme = BookScheme(webRoot: webRoot)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(scheme, forURLScheme: BookScheme.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(delegate, name: "readme")
        for adapter in formats.all.compactMap(\.webAdapter) {
            configuration.userContentController.addUserScript(WKUserScript(
                source: "(globalThis.readmeFormatQueue ??= []).push(\(adapter))",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        webView = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: configuration)
        super.init(frame: frame)
        delegate.owner = self
        webView.navigationDelegate = delegate
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("BookWebView is created in code")
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed && isOpen { scheduleRelayout() }
    }

    /// Listeners hear a location before `onRelocate` does, so they're up to date by the time the
    /// window acts on it.
    func addRelocationListener(_ listener: @escaping (ReaderLocation) -> Void) {
        relocationListeners.append(listener)
    }

    /// Link listeners hear of a link before `onLink` does, as relocation listeners do.
    func addLinkListener(_ listener: @escaping (_ landed: Bool) -> Void) {
        linkListeners.append(listener)
    }

    // MARK: Opening

    func open(_ url: URL, at cfi: String?) async throws -> ReaderLocation {
        openGeneration += 1
        zoom = .fit
        let generation = openGeneration
        openReply?.finish(.failure(BookWebViewError.superseded))
        openReply = nil
        isOpen = false
        currentLocation = nil
        bookURL = nil
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw BookWebViewError.unreadable
        }
        // The page can't paginate at no size. Later layout resizes it and foliate re-renders.
        if bounds.isEmpty { setFrameSize(NSSize(width: 1000, height: 700)) }
        let sizeAtOpen = bounds.size

        try await blockRemoteLoads()
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        try await loadReader()
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        let bookURL = scheme.serve(book: url)
        let location: ReaderLocation?
        do {
            location = try await call(
                "return await readmeBridge.open(url, cfi, css, columns, columnWidth, theme)",
                arguments: [
                    "url": bookURL.absoluteString,
                    "cfi": cfi ?? NSNull(),
                    "css": css,
                    "columns": columns,
                    "columnWidth": columnWidth ?? NSNull(),
                    "theme": theme.rawValue,
                ],
                as: ReaderLocation.self,
                timeout: Self.openTimeout,
                isOpenCall: true)
        } catch BookWebViewError.javaScript(let message) {
            // The page was replaced by a newer open, which is why this call failed.
            guard generation == openGeneration else { throw BookWebViewError.superseded }
            if message.contains(BookWebViewError.passwordCode) { throw BookWebViewError.passwordProtected }
            throw BookWebViewError.openFailed(message)
        }
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        guard let location else { throw BookWebViewError.openFailed("The book has no pages") }
        isOpen = true
        self.bookURL = url
        currentLocation = location
        if !highlightCFIs.isEmpty { await setHighlights(highlightCFIs, texts: highlightTexts, colors: highlightColors) }
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        if let markerCFI { await setMarker(markerCFI) }
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        if bounds.size != sizeAtOpen { scheduleRelayout() }
        return currentLocation ?? location
    }

    /// What `info()` and `coverData()` would say of the book at `url`, read through its format's web
    /// adapter alone, with no pages laid out and nothing left open. For importing a format whose
    /// renderer isn't built yet (fixed layout, until Phase 3 of the PDF plan).
    func details(of url: URL) async throws -> (info: Info, cover: Data?) {
        openGeneration += 1
        let generation = openGeneration
        openReply?.finish(.failure(BookWebViewError.superseded))
        openReply = nil
        isOpen = false
        currentLocation = nil
        bookURL = nil
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw BookWebViewError.unreadable }
        try await blockRemoteLoads()
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        try await loadReader()
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        struct Details: Decodable, Sendable {
            var title: String?
            var author: String?
            var format: String?
            var capabilities: BookCapabilities?
            var cover: String?
        }
        let details: Details?
        do {
            details = try await call(
                "return await readmeBridge.details(url)",
                arguments: ["url": scheme.serve(book: url).absoluteString],
                as: Details.self, timeout: Self.openTimeout, isOpenCall: true)
        } catch BookWebViewError.javaScript(let message) {
            guard generation == openGeneration else { throw BookWebViewError.superseded }
            if message.contains(BookWebViewError.passwordCode) { throw BookWebViewError.passwordProtected }
            throw BookWebViewError.openFailed(message)
        }
        guard generation == openGeneration else { throw BookWebViewError.superseded }
        guard let details else { throw BookWebViewError.openFailed("The book said nothing") }
        let info = Info(title: details.title, author: details.author, format: details.format, capabilities: details.capabilities)
        return (info, details.cover.flatMap { Data(base64Encoded: $0) })
    }

    /// A required part of the design. WebKit won't run in a sandboxed app without the
    /// `network.client` entitlement, and the CSP allows remote images, styles and fonts, so this is
    /// what stops a book from calling out. Called before any page loads, and a failure makes `open`
    /// throw, so a book is never shown unprotected.
    private func blockRemoteLoads() async throws {
        guard !isBlockingRemoteLoads else { return }
        guard let store = WKContentRuleListStore.default() else {
            throw BookWebViewError.openFailed("Content rules are unavailable")
        }
        let compiled: WKContentRuleList?
        do {
            compiled = try await store.compileContentRuleList(
                forIdentifier: "readme-block-remote", encodedContentRuleList: remoteBlockRules)
        } catch {
            throw BookWebViewError.openFailed("Content rules did not compile: \(error)")
        }
        guard let compiled else { throw BookWebViewError.openFailed("Content rules did not compile") }
        // Overlapping opens can both get here.
        guard !isBlockingRemoteLoads else { return }
        webView.configuration.userContentController.add(compiled)
        isBlockingRemoteLoads = true
    }

    /// Returns when bridge.js says it's ready. WebKit's didFinish can come before modules have run.
    private func loadReader() async throws {
        finishLoad(.failure(BookWebViewError.superseded))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            pendingLoad = continuation
            loadTimer = Task { [weak self] in
                try? await Task.sleep(for: Self.loadTimeout)
                if !Task.isCancelled { self?.finishLoad(.failure(BookWebViewError.timedOut)) }
            }
            loadCount += 1
            let id = String(loadCount)
            let url = BookScheme.readerURL(load: id)
            pendingLoadID = id
            pendingNavigation = webView.load(URLRequest(url: url))
        }
    }

    fileprivate func finishLoad(_ result: Result<Void, any Error>) {
        loadTimer?.cancel()
        loadTimer = nil
        pendingLoad?.resume(with: result)
        pendingLoad = nil
        pendingNavigation = nil
        pendingLoadID = nil
    }

    fileprivate func navigationFailed(_ navigation: WKNavigation?, error: any Error) {
        guard let navigation, navigation === pendingNavigation else { return }
        finishLoad(.failure(BookWebViewError.openFailed(error.localizedDescription)))
    }

    var isLoadingReader: Bool { pendingLoad != nil }

    /// Settles the current load if `load` is its tag. An earlier page's message is ignored.
    func readerIsReady(load: String?) {
        guard let load, load == pendingLoadID else { return }
        finishLoad(.success(()))
    }

    /// The main frame only changes while `open` is loading the reader, which rules out a reload from
    /// the context menu, as that would leave a blank page behind an open book. Not limited to the
    /// newest load: cancelling a replaced one here can stop the load that replaced it.
    fileprivate func allowsMainFrameNavigation(to url: URL) -> Bool {
        pendingLoad != nil && Self.allowsNavigation(to: url, inMainFrame: true)
    }

    // MARK: Moving

    func next() async -> ReaderLocation? {
        await navigate("return await readmeBridge.next()")
    }

    func previous() async -> ReaderLocation? {
        await navigate("return await readmeBridge.previous()")
    }

    func go(toCFI cfi: String) async -> ReaderLocation? {
        await navigate("return await readmeBridge.goToCFI(cfi)", arguments: ["cfi": cfi])
    }

    func go(toFraction fraction: Double) async -> ReaderLocation? {
        guard fraction.isFinite else { return nil }
        let clamped = min(1, max(0, fraction))
        return await navigate("return await readmeBridge.goToFraction(fraction)", arguments: ["fraction": clamped])
    }

    /// Words the reader selected. `rect` is in the page's own coordinates, from its top left.
    struct SelectionInfo: Equatable {
        var cfi: String
        var text: String
        var fraction: Double
        var chapterTitle: String?
        var rect: CGRect
    }

    /// The highlights drawn on the book, and the shade of each, by CFI. Kept here so a book opened
    /// later has them too.
    private(set) var highlightCFIs: [String] = []
    private(set) var highlightColors: [String: String] = [:]
    /// The words each highlight was made on, by CFI, so the page can find a highlight again by its
    /// words when its CFI no longer leads to them (see `onHighlightMoved`).
    private(set) var highlightTexts: [String: String] = [:]

    /// Draws exactly these highlights. `texts` are their words and `colors` their shades, by CFI.
    func setHighlights(_ cfis: [String], texts: [String: String] = [:], colors: [String: String]) async {
        highlightCFIs = cfis
        highlightTexts = texts.filter { cfis.contains($0.key) }
        highlightColors = colors.filter { cfis.contains($0.key) }
        guard isOpen else { return }
        _ = try? await call(
            "await readmeBridge.setHighlights(cfis, colors, texts)",
            arguments: ["cfis": cfis, "colors": highlightColors, "texts": highlightTexts], as: Bool.self)
    }

    /// Hears the page find a highlight's words somewhere other than its CFI leads (a PDF's text laid
    /// out differently by a newer PDF.js, say): the CFI it had and the one it's drawn at now, which
    /// is the one to keep.
    var onHighlightMoved: ((_ from: String, _ to: String) -> Void)?

    private func highlightMoved(from: String, to: String) {
        guard let place = highlightCFIs.firstIndex(of: from) else { return }
        let color = highlightColors.removeValue(forKey: from)
        if highlightCFIs.contains(to) {
            highlightCFIs.remove(at: place)
        } else {
            highlightCFIs[place] = to
            highlightColors[to] = color
        }
        if let text = highlightTexts.removeValue(forKey: from) { highlightTexts[to] = text }
        onHighlightMoved?(from, to)
    }

    /// The reading marker, as the page keeps it: a point at the start of the spread it was set on.
    /// Kept here so a book opened later has it too.
    private(set) var markerCFI: String?

    private struct MarkerReply: Decodable, Sendable {
        var cfi: String?
        var isMarked: Bool
    }

    /// Sets the reading marker at the start of `cfi`, or takes it away with nil, and answers with the
    /// point kept. `currentLocation` says at once whether the spread on show holds it.
    @discardableResult
    func setMarker(_ cfi: String?) async -> String? {
        markerCFI = cfi
        guard let reply = try? await call(
            "return readmeBridge.setMarker(cfi)", arguments: ["cfi": cfi ?? NSNull()], as: MarkerReply.self)
        else { return cfi }
        markerCFI = reply.cfi
        if isOpen { currentLocation?.isMarked = reply.isMarked }
        return reply.cfi
    }

    /// Draws a highlight on `cfi` in the shade `color`, made on the words `text`. One there already
    /// changes to `color`.
    func addHighlight(_ cfi: String, text: String? = nil, color: String) async {
        if !highlightCFIs.contains(cfi) { highlightCFIs.append(cfi) }
        highlightColors[cfi] = color
        if let text { highlightTexts[cfi] = text }
        _ = try? await call(
            "await readmeBridge.addHighlight(cfi, text, color)",
            arguments: ["cfi": cfi, "text": text ?? NSNull(), "color": color], as: Bool.self)
    }

    func removeHighlight(_ cfi: String) async {
        highlightCFIs.removeAll { $0 == cfi }
        highlightColors[cfi] = nil
        highlightTexts[cfi] = nil
        _ = try? await call("await readmeBridge.removeHighlight(cfi)", arguments: ["cfi": cfi], as: Bool.self)
    }

    /// How long an edge click waits to hear what's under it before it leaves the page alone.
    static let spotTimeout: Duration = .milliseconds(500)

    /// What's under `point`, in this view's coordinates, for a click near the page's edge. The question
    /// goes to the page before this returns, so ask as the button goes down: it then reaches the page
    /// ahead of the click, which may follow a link to another page. No answer, or a late one, is taken
    /// as the page's own click, so the page doesn't turn for it.
    func spot(at point: NSPoint) -> Task<EdgeSpot, Never> {
        let local = webView.convert(point, from: self)
        let y = webView.isFlipped ? local.y : webView.bounds.height - local.y
        let (answers, answer) = AsyncStream.makeStream(of: EdgeSpot.self)
        // Wrapped as `call` wraps its scripts, so the page always answers with a string: WebKit's
        // overlay traps on a call that answers with neither a result nor an error.
        webView.callAsyncJavaScript(
            "return JSON.stringify({ value: globalThis.readmeBridge?.spotAt(x, y) ?? null })",
            arguments: ["x": Double(local.x), "y": Double(y)], in: nil, in: .page
        ) { result in
            answer.yield(Self.spot(fromReply: try? result.get()))
            answer.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: Self.spotTimeout)
            answer.yield(.own)
            answer.finish()
        }
        return Task {
            defer { timer.cancel() }
            for await spot in answers { return spot }
            return .own
        }
    }

    /// The spot in `spot(at:)`'s reply, or the page's own click for anything else.
    nonisolated static func spot(fromReply reply: Any?) -> EdgeSpot {
        guard let json = (reply as? String)?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let value = object["value"] as? String
        else { return .own }
        return EdgeSpot(rawValue: value) ?? .own
    }

    func clearSelection() async {
        _ = try? await call("readmeBridge.clearSelection()", as: Bool.self)
    }

    /// What following a link did.
    enum LinkResult: Equatable {
        /// It leads nowhere in the book.
        case unresolved
        /// It led somewhere, and this is where, or nil if the book was already there.
        case went(ReaderLocation?)
    }

    /// Goes to a place in the contents, by its href.
    func go(toHref href: String) async -> LinkResult {
        guard isOpen else { return .unresolved }
        let heard = relocationsHeard
        do {
            let reply = try await call(
                "return await readmeBridge.goToHref(href)", arguments: ["href": href], as: LinkReply.self)
            await replyArrived?()
            guard let reply, reply.resolved else { return .unresolved }
            take(reply.location, ifNothingHeardSince: heard)
            return .went(reply.location)
        } catch {
            Self.log.error("Following a link failed: \(String(describing: error), privacy: .public)")
            return .unresolved
        }
    }

    private struct LinkReply: Decodable, Sendable {
        var resolved: Bool
        var location: ReaderLocation?
    }

    /// The spread that holds the start of `page`, counted as `ReaderLocation.page` is.
    func go(toPage page: Int) async -> ReaderLocation? {
        await navigate("return await readmeBridge.goToPage(page)", arguments: ["page": page])
    }

    /// The first spread, which `isAtStart` is true on.
    func goToStart() async -> ReaderLocation? {
        await navigate("return await readmeBridge.goToStart()")
    }

    /// The last spread, which `isAtEnd` is true on. `go(toFraction: 1)` can stop a spread short of it.
    func goToEnd() async -> ReaderLocation? {
        await navigate("return await readmeBridge.goToEnd()")
    }

    private func navigate(_ body: String, arguments: [String: Any] = [:]) async -> ReaderLocation? {
        guard isOpen else { return nil }
        let heard = relocationsHeard
        do {
            let location = try await call(body, arguments: arguments, as: ReaderLocation.self)
            await replyArrived?()
            take(location, ifNothingHeardSince: heard)
            return location
        } catch {
            Self.log.error("Navigation failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// A relocation heard while a call ran is at least as new as the call's reply, which can be
    /// handled after it, so the reply's location only counts if none was. The call's own move is
    /// reported the same way, so nothing is lost.
    private func take(_ location: ReaderLocation?, ifNothingHeardSince heard: Int) {
        guard let location, relocationsHeard == heard else { return }
        currentLocation = location
    }

    /// Returns once the page has stopped changing, which a move doesn't wait for: any relayout has
    /// run, fonts and images are in, and foliate has paginated around them. Take snapshots after this.
    func settle() async {
        guard isOpen else { return }
        await relayoutTask?.value
        let heard = relocationsHeard
        do {
            let location = try await call("return await readmeBridge.settled()", as: ReaderLocation.self)
            await replyArrived?()
            take(location, ifNothingHeardSince: heard)
        } catch {
            Self.log.error("Settling failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// A zoomed two-page spread's fold, as the page draws it, and the part of the view its pages cover,
    /// in points from the view's top left. The fold can be panned out of view, past either side.
    struct SpreadOnShow: Decodable, Equatable, Sendable {
        var fold: CGFloat
        var x, y, width, height: CGFloat
        var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        var isFoldOnShow: Bool { fold - x >= 1 && x + width - fold >= 1 }
    }

    /// A spot on the pages on show, as shares of their width and height from their top left, so it
    /// can be found again at another zoom.
    struct PageSpot: Codable, Equatable, Sendable {
        var x, y: Double
    }

    /// The spot of the pages under `point`, in points from the view's top left. Nil with no fixed
    /// pages on show.
    func spot(at point: CGPoint) async throws -> PageSpot? {
        guard isOpen else { return nil }
        return try await call(
            "return readmeBridge.pageSpotAt(x, y)", arguments: ["x": point.x, "y": point.y], as: PageSpot.self)
    }

    /// Pans the pages so `spot` lies under `point`, as near as the pages' edges allow.
    func show(_ spot: PageSpot, at point: CGPoint) async throws {
        guard isOpen else { return }
        _ = try await call(
            "readmeBridge.showPageSpot(x, y, atX, atY); return true",
            arguments: ["x": spot.x, "y": spot.y, "atX": point.x, "atY": point.y], as: Bool.self)
    }

    /// The spread on show, for a turn hinged at its fold, or nil with one page on show or at fit page.
    func spreadOnShow() async throws -> SpreadOnShow? {
        guard isOpen else { return nil }
        return try await call("return readmeBridge.spreadOnShow()", as: SpreadOnShow.self)
    }

    /// Where the reader is, as the page holds it across layout changes: the place last gone to, or
    /// the start of where a turn landed. A book opened at a place it couldn't find has where it opened.
    func place() async -> String? {
        guard isOpen else { return nil }
        return try? await call("return readmeBridge.place()", as: String.self)
    }

    // MARK: Search

    private struct SearchReply: Decodable, Sendable {
        var matches: [SearchMatch]
        var isCapped: Bool
        var isCancelled: Bool
    }

    /// Finds `query` in the book's readable text, ignoring case and accents, up to `limit` matches.
    /// Nil if a newer search stopped this one, or no book is open. It never moves the book.
    func search(_ query: String, limit: Int) async -> SearchOutcome? {
        guard isOpen,
              let reply = try? await call(
                "return await readmeBridge.search(query, limit)",
                arguments: ["query": query, "limit": limit], as: SearchReply.self, timeout: .seconds(120)),
              !reply.isCancelled
        else { return nil }
        return SearchOutcome(matches: reply.matches, isCapped: reply.isCapped)
    }

    /// Makes the words at `cfi` blink in `color` for a moment, so the eye finds them. It fades by
    /// itself and is never one of the reader's highlights.
    func flash(_ cfi: String, color: String) async {
        guard isOpen else { return }
        _ = try? await call(
            "await readmeBridge.flash(cfi, color); return true", arguments: ["cfi": cfi, "color": color], as: Bool.self)
    }

    /// The page number in the spread's corner, and its colour, as the page draws it. For tests.
    struct PageLabel: Decodable, Equatable, Sendable {
        var text: String
        var color: String
    }

    func pageLabel() async -> PageLabel? {
        guard isOpen else { return nil }
        return try? await call("return readmeBridge.pageLabel()", as: PageLabel.self)
    }

    // MARK: Library details

    /// What the book says about itself, as the library lists it, and its format and what the reader
    /// offers for it.
    struct Info: Decodable, Sendable, Equatable {
        var title: String?
        var author: String?
        var format: String? = nil
        var capabilities: BookCapabilities? = nil
        /// For a book of fixed pages (a PDF), its first page's width over its height, which the
        /// window sizes the book by. Nil for flowing text.
        var pageAspect: Double? = nil
    }

    /// Every page's printed label, in order, for Go to Page, or nil when the book's pages have none.
    func pageLabels() async -> [String]? {
        guard isOpen else { return nil }
        return try? await call("return readmeBridge.pageLabels()", as: [String].self)
    }

    func info() async -> Info? {
        guard isOpen else { return nil }
        do {
            return try await call("return readmeBridge.bookInfo()", as: Info.self)
        } catch {
            Self.log.error("Reading the book's details failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Whether the book has any text to search or highlight: false for a PDF of scanned pages, nil
    /// when it couldn't be told. It reads the first pages' text, so it's asked once the book is laid out.
    func hasText() async -> Bool? {
        guard isOpen else { return nil }
        return try? await call("return await readmeBridge.hasText()", as: Bool?.self) ?? nil
    }

    /// The cover image as the book holds it, in whatever format that is, or nil if it has none or it
    /// can't be read in time.
    func coverData() async -> Data? {
        guard isOpen else { return nil }
        do {
            guard let encoded = try await call("return await readmeBridge.cover()", as: String.self) else { return nil }
            return Data(base64Encoded: encoded)
        } catch {
            Self.log.error("Reading the cover failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Contents and styles

    func toc() async -> [TOCEntry] {
        guard isOpen else { return [] }
        do {
            return try await call("return await readmeBridge.toc()", as: [TOCEntry].self) ?? []
        } catch {
            Self.log.error("Reading the contents failed: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    /// Applies reading styles and the number of columns, and holds the reader's place. They also
    /// apply to any book opened later. By the time this returns, the position has re-settled.
    ///
    /// `columns` is the most foliate will use. Accepted limit: foliate forces one column when the view
    /// is taller than wide, whatever is asked for here, and offers no way to override it.
    ///
    /// `columnWidth` is how wide each column should be, so that line width shows in the text. The page
    /// works out what to give foliate from its own size, and does so again when the view is resized.
    func applyStyles(css: String, columns: Int, columnWidth: Double? = nil, theme: Theme = .paper) async {
        self.css = css
        self.columns = max(1, columns)
        self.columnWidth = columnWidth
        self.theme = theme
        guard isOpen else { return }
        let heard = relocationsHeard
        do {
            _ = try await call(
                "await readmeBridge.applyStyles(css, columns, columnWidth, theme)",
                arguments: [
                    "css": css, "columns": self.columns, "columnWidth": columnWidth ?? NSNull(),
                    "theme": theme.rawValue,
                ],
                as: Bool.self)
            let location = try await call(
                "return readmeBridge.location()", as: ReaderLocation.self)
            await replyArrived?()
            take(location, ifNothingHeardSince: heard)
        } catch {
            Self.log.error("Applying styles failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Zooms a book of fixed pages (`capabilities.zoom`): "in" or "out" a step between fit and 400%,
    /// "fit-page", "fit-width", or a multiple of fit page. Answers how it's zoomed once the pages are
    /// drawn; a book of flowing text stays at fit. Nil if no book is open or the page didn't answer.
    func setZoom(_ value: PageZoom.Request) async -> PageZoom? {
        guard isOpen else { return nil }
        let generation = openGeneration
        do {
            let answer = try await call(
                "return await readmeBridge.setZoom(value)", arguments: ["value": value.argument], as: PageZoom.self)
            // Another book opened meanwhile is at fit.
            if let answer, generation == openGeneration { zoom = answer }
            return answer
        } catch {
            Self.log.error("Zooming failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// foliate caps columns by the width it's given, and in a hidden window nothing else tells
    /// the page it was resized, so the bridge lays out again and holds the reader's place.
    private func scheduleRelayout() {
        relayoutTask?.cancel()
        relayoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self, self.isOpen else { return }
            _ = try? await self.call(
                "readmeBridge.resized(width)",
                arguments: ["width": Double(self.bounds.width)],
                as: Bool.self)
        }
    }

    // MARK: JavaScript

    /// Runs `body` as an async function and decodes what it returns. A hung call throws
    /// `.timedOut` rather than waiting forever.
    ///
    /// The value travels inside a JSON string: WebKit's Swift overlay traps if a call answers with
    /// neither a result nor an error, which it can do when JavaScript returns `undefined`.
    func call<Value: Decodable & Sendable>(
        _ body: String,
        arguments: [String: Any] = [:],
        as type: Value.Type,
        timeout: Duration = BookWebView.commandTimeout,
        isOpenCall: Bool = false
    ) async throws -> Value? {
        let wrapped = "return JSON.stringify({ value: (await (async () => { \(body) })()) ?? null })"
        let json = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            let reply = Reply(continuation)
            if isOpenCall { openReply = reply }
            let timer = Task {
                try? await Task.sleep(for: timeout)
                if !Task.isCancelled { reply.finish(.failure(BookWebViewError.timedOut)) }
            }
            webView.callAsyncJavaScript(wrapped, arguments: arguments, in: nil, in: .page) { result in
                timer.cancel()
                switch result {
                case .success(let value):
                    reply.finish(.success(value as? String ?? "{}"))
                case .failure(let error):
                    reply.finish(.failure(BookWebViewError.javaScript(Self.message(of: error))))
                }
            }
        }
        do {
            return try JSONDecoder().decode(Reply.Envelope<Value>.self, from: Data(json.utf8)).value
        } catch {
            throw BookWebViewError.javaScript("Unexpected reply: \(error)")
        }
    }

    private static func message(of error: any Error) -> String {
        let info = (error as NSError).userInfo
        return info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
    }

    // MARK: Events from the page

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == BookScheme.scheme,
              let text = message.body as? String,
              let event = try? JSONDecoder().decode(BridgeEvent.self, from: Data(text.utf8))
        else {
            rejectedMessageCount += 1
            return
        }
        switch (event.type, event.location) {
        case ("ready", _):
            readerIsReady(load: event.load)
        case ("link", nil):
            let landed = event.landed ?? true
            linkListeners.forEach { $0(landed) }
            onLink?(landed)
        case ("relocate", let location?):
            relocationsHeard += 1
            currentLocation = location
            relocationListeners.forEach { $0(location) }
            onRelocate?(location)
        case ("selection", _):
            if let cfi = event.cfi, let text = event.text, let rect = event.rect {
                onSelection?(SelectionInfo(
                    cfi: cfi, text: text, fraction: event.fraction ?? 0, chapterTitle: event.label,
                    rect: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)))
            } else {
                onSelection?(nil)
            }
        case ("highlight-moved", _):
            if let from = event.cfi, let to = event.to {
                highlightMoved(from: from, to: to)
            } else {
                rejectedMessageCount += 1
            }
        case ("highlight", _):
            if let cfi = event.cfi, let rect = event.rect {
                onHighlightClicked?(cfi, CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
            } else {
                rejectedMessageCount += 1
            }
        default:
            rejectedMessageCount += 1
        }
    }

    fileprivate func webContentProcessDied() {
        Self.log.error("The web content process stopped")
        isOpen = false
        finishLoad(.failure(BookWebViewError.openFailed("The web content process stopped")))
    }

    /// Only the reader page may fill the main frame, and a book's frames can't leave the app.
    nonisolated static func allowsNavigation(to url: URL, inMainFrame: Bool) -> Bool {
        if inMainFrame { return BookScheme.isReader(url) }
        return ["blob", "about"].contains(url.scheme?.lowercased())
    }

    private struct BridgeEvent: Decodable {
        var type: String
        var location: ReaderLocation?
        var load: String?
        var landed: Bool?
        var cfi: String?
        /// For `highlight-moved`, the CFI the highlight is at now.
        var to: String?
        var text: String?
        var fraction: Double?
        var label: String?
        var rect: Rect?

        struct Rect: Decodable {
            var x: Double
            var y: Double
            var width: Double
            var height: Double
        }
    }
}

/// Finishes a waiting call once, whichever of the reply and the timeout comes first.
@MainActor
private final class Reply {
    struct Envelope<Value: Decodable>: Decodable {
        var value: Value?
    }

    private var continuation: CheckedContinuation<String, any Error>?

    init(_ continuation: CheckedContinuation<String, any Error>) {
        self.continuation = continuation
    }

    func finish(_ result: Result<String, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// WebKit keeps its message handlers strongly, so this sits between it and `BookWebView`.
@MainActor
private final class BookWebViewDelegate: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    weak var owner: BookWebView?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url, let frame = action.targetFrame else {
            decisionHandler(.cancel)
            return
        }
        let allowed = frame.isMainFrame
            ? owner?.allowsMainFrameNavigation(to: url) ?? false
            : BookWebView.allowsNavigation(to: url, inMainFrame: false)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        owner?.navigationFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        owner?.navigationFailed(navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        owner?.webContentProcessDied()
    }
}

/// How a book of fixed pages is zoomed: how many times the size that fits the window its pages are
/// drawn at, and whether that's bigger than the window, so the page pans under the wheel and turns
/// without the curl, whose pictures are of whole pages.
struct PageZoom: Decodable, Equatable, Sendable {
    var factor: Double
    var pans: Bool

    static let fit = PageZoom(factor: 1, pans: false)

    /// Bigger than fit page, so the book has the whole desk (`BookFrame` `fillsDesk`).
    var isPastFit: Bool { factor > 1.001 }

    /// What `BookWebView.setZoom` is asked for.
    enum Request: Equatable, Sendable {
        case zoomIn, zoomOut, fitPage, fitWidth
        /// A multiple of fit page, such as the zoom already chosen, again after the book's resized.
        case factor(Double)

        var argument: String {
            switch self {
            case .zoomIn: "in"
            case .zoomOut: "out"
            case .fitPage: "fit-page"
            case .fitWidth: "fit-width"
            case let .factor(factor): String(factor)
            }
        }
    }
}
