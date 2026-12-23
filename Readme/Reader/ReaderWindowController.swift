import AppKit
import Combine
import OSLog
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The reading window, as in `docs/mockups/open-book-v2.html`: the book on a desk that takes the
/// theme's colour, a soft shadow down the spine, a hairline of progress along the bottom, and a quiet
/// toolbar that shows only while the mouse moves. It shows one page when it's too narrow for two.
///
/// Every change to the look, whether theme, font, size, line width, window size or fullscreen, lays the
/// book out again, goes back to the spread it was on and refreshes the curl's images, so the next curl
/// never shows the old look.
///
/// It's the app's one window, and the library lies over the book when it's shown, the two crossfading.
/// A book from the library opens behind the picture of the spread it was last left on, if one was kept
/// in this look, so it appears at once and the live page fades in over it once it has landed.
@MainActor
final class ReaderWindowController: NSWindowController, NSWindowDelegate {
    /// One open book and everything turning its pages. Each book gets a new one.
    private struct Session {
        let book: BookWebView
        let curl: CurlView
        let cache: SpreadCache
        let turns: TurnCoordinator
        /// Which book it is, for its place. Known once the book has been read.
        var bookID: String?
        /// The library's book, if it's one from the library.
        var record: Book?
    }

    var onShowLibrary: (() -> Void)?
    /// Hears where the reader is in a library book: when it has opened, and at each place kept, with
    /// whether turning pages to that place finished the book.
    var onRead: ((_ bookID: String, ReaderLocation, _ finishing: Bool) -> Void)?
    /// Hears that a library book couldn't be opened, as when its file is no longer a book.
    var onOpenFailed: ((Book) -> Void)?
    /// Esc pressed over the library, which clears a search or puts down the books picked out on the shelf.
    var onLibraryEscape: (() -> Void)?
    /// ⌘F pressed over the library, which opens the shelf's search.
    var onLibraryFind: (() -> Void)?
    /// Hears whether the open book has a reading marker, for the menu.
    var onMarkerChange: ((Bool) -> Void)?
    /// Hears what the open book's format offers, for the menus.
    var onCapabilitiesChange: ((BookCapabilities) -> Void)?
    /// What the open book's format offers. Commands and controls it doesn't are left out.
    private(set) var capabilities = BookCapabilities.reflowable {
        didSet {
            guard capabilities != oldValue else { return }
            toolbarModel.capabilities = capabilities
            onCapabilitiesChange?(capabilities)
        }
    }
    /// For a book of fixed pages (a PDF), its first page's width over its height, which the book is
    /// sized by (`BookFrame`). Nil for flowing text, and until the book has said.
    private var pageAspect: Double?
    /// The open book's printed page labels, which Go to Page goes by first, or nil if it has none.
    private var pageLabels: [String]?

    /// Where the book lies on the desk now, and how many pages across.
    private func bookFrame() -> BookFrame {
        BookFrame(
            in: desk.bounds.size, settings: settings, fullscreen: isFullscreen, pageAspect: pageAspect,
            fillsDesk: fillsDesk)
    }
    /// Hears the library being shown, or put away.
    var onShowingLibraryChange: ((Bool) -> Void)?

    /// The mockup's stage, which makes the book the size the curl was approved at.
    private static let contentSize = NSSize(width: 1048, height: 620)
    /// Narrow enough for one page, wide enough for the toolbar.
    private static let minimumSize = NSSize(width: 640, height: 420)
    private static let motion = 0.2
    /// How long the window has to keep its size before the curl's images are made again.
    private static let resizeQuiet: Duration = .milliseconds(150)
    private static let paintTimeout: Duration = .milliseconds(500)
    /// The picture of the spread a book was left on is taken at most this often.
    private static let spreadInterval: Duration = .seconds(1)
    private static let noticeDuration: Duration = .seconds(4)
    private static let log = Logger(subsystem: "com.rajanchavda.Readme", category: "ReaderWindowController")

    private let root = NSView()
    private let desk: DeskView
    /// The library, over the desk, while it's shown.
    private var libraryHost: NSView?
    private(set) var isShowingLibrary = false
    /// The last spread a book was left on, shown under its page until the page is ready.
    private let placeholder = PassThroughView()
    private var placeholderBookID: String?
    private let notice: NSTextField
    private var noticeFading: Task<Void, Never>?
    private let library: LibraryStore?
    private var watchingBooks: AnyCancellable?
    private var spreads: LastSpreadCache? { library?.spreads }
    private var spreadMemory: Task<Void, Never>?
    private var spreadWanted = false
    private var lastSpreadAttempt: ContinuousClock.Instant?
    private let cover = PassThroughView()
    private let spine = SpineView()
    private let progressBar = PassThroughView()
    private let hint: NSTextField
    private let toolbarModel: ReaderToolbarModel
    private let toolbar: ReaderToolbarHost
    private let contents = TOCSidebar(frame: NSRect(x: 0, y: 0, width: TOCSidebar.width, height: 600))
    private let contentsScrim = ContentsScrim()
    private let highlightsPanel = HighlightsSidebar(frame: NSRect(x: 0, y: 0, width: TOCSidebar.width, height: 600))
    private let highlightBar = HighlightBar()
    /// The Quote Picture sheet's, while it's up.
    private(set) var quoteModel: QuoteModel?
    private var isHighlightsShown = false
    /// What the reader selected, which the bar offers to highlight, or the CFI of the highlight it
    /// offers to remove.
    private var selection: BookWebView.SelectionInfo?
    private var targetedHighlight: String?
    private var barShownAt: ContinuousClock.Instant?
    /// The open book's highlights, in reading order.
    private(set) var bookHighlights: [Highlight] = []
    /// The open book's reading marker, if the reader set one.
    private var bookMarker: Marker?
    private let ribbon = MarkerRibbon(frame: NSRect(origin: .zero, size: MarkerRibbon.size))
    private var isRibbonOn = false
    /// True from a turn's start until it has landed, while the ribbon stays off the page.
    private var isTurning = false
    private var turnWatch: Task<Void, Never>?
    private var marking: Task<Void, Never>?
    private let pageField = GoToPageField(frame: NSRect(origin: .zero, size: GoToPageField.size))
    private let searchBox = SearchBox(frame: NSRect(x: 0, y: 0, width: SearchBox.width, height: 40))
    /// Dims the book behind the search box, and closes the box when clicked.
    private let searchScrim = ContentsScrim()
    private(set) var isSearchShown = false
    /// The last search, kept while the book is open so ⌘F comes back to it.
    private(set) var searchQuery = ""
    private(set) var searchOutcome: SearchOutcome?
    private(set) var searchSelection: Int?
    private let shortcutsPanel = ShortcutsPanel(
        frame: NSRect(x: 0, y: 0, width: ShortcutsPanel.width, height: ShortcutsPanel.preferredHeight))
    /// Dims the book behind the shortcuts, and closes them when clicked.
    private let shortcutsScrim = ContentsScrim()
    private(set) var isShortcutsShown = false

    private let defaults: UserDefaults
    /// Where each book was left. Without one, books open at their start and nothing is kept.
    private let positions: PositionStore?
    private(set) var settings: ReaderSettings
    private var session: Session?
    private var layout: BookFrame
    private var isFullscreen = false
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var magnifyMonitor: Any?
    private var clickMonitor: Any?
    /// The left button went down where it's no click on the page, as one that brings the window
    /// forward is, so it's ignored until it's let go.
    private var ignoresClick = false
    private var opening: Task<Void, Never>?
    /// The book being opened, until it's settled at its place.
    private var openingBook: BookWebView?
    private let writer: PlaceWriter?

    /// Restyles run one at a time, and those asked for while one runs are folded into the next.
    private var restyling: Task<Void, Never>?
    /// How the open book's pages are zoomed. Only a book of fixed pages zooms; each book opens at fit.
    private(set) var zoom = PageZoom.fit {
        didSet {
            toolbarModel.zoom = zoom
            showOrHideSpine()
        }
    }
    /// The zoom under way, which `placesKept` waits for.
    private var zooming: Task<Void, Never>?
    /// Fit width was asked for, and nothing since: the pages fill the desk's width.
    private var isFitWidth = false
    /// A zoomed book of fixed pages has the whole desk to pan in, rather than its pages' own shape,
    /// which would leave fit width the same as fit page.
    private var fillsDesk: Bool { pageAspect != nil && (isFitWidth || zoom.isPastFit) }
    /// Past fit, a press turns the view as one sheet, from pictures of it as shown, as the cache's
    /// are of whole pages and the reader sees only part of one; a swipe pans rather than turns.
    var turnsAsOneSheet: Bool { zoom.pans }
    private var restyleWanted = false
    private var restyleAnimated = false
    /// Where the queued restyle goes back to, captured before the change it's for began.
    private var restyleCapture: PlaceKeeper.Capture?
    private var places = PlaceKeeper()
    private var resizeSettling: Task<Void, Never>?
    /// True while a resize that isn't a live resize or a fullscreen transition, such as zooming, is
    /// its own layout change, which ends once the window keeps its size.
    private var isResizeOwnChange = false
    private var isResizeSettling = false
    /// Pages don't turn while the old look covers the book.
    private var isCovered = false

    /// The open book's contents, read the first time they're asked for. Empty if it has none.
    private var tableOfContents: [TOCEntry]?
    private var contentsLoading: Task<Void, Never>?
    private var isContentsShown = false
    private var isPageFieldShown = false
    private var jumping: Task<Void, Never>?
    /// The jumps going on now, from the moment each starts moving the book (after the turns before
    /// it) until it has landed. A place reached meanwhile is a jump's, and never finishes a book.
    private var jumpsLanding = 0
    /// Whether a link in the book is being followed, from its click until it has landed.
    private var followingLink = false
    /// The place before the one just arrived at, to see whether that move crossed the finish line.
    private var lastPlace: ReaderLocation?

    private var idle = IdleTimer()
    private var idleCheck: Task<Void, Never>?
    private var isOverToolbar = false
    private var areTrafficLightsShown = true

    /// Library books are opened from `library`, and it keeps their last spreads.
    init(defaults: UserDefaults = ReaderSettings.store, positions: PositionStore? = nil, library: LibraryStore? = nil) {
        self.defaults = defaults
        self.positions = positions
        self.library = library
        writer = positions.map(PlaceWriter.init(store:))
        settings = ReaderSettings.load(defaults)
        let frame = NSRect(origin: .zero, size: Self.contentSize)
        layout = BookFrame(in: frame.size, settings: settings, fullscreen: false)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Readme"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = Self.minimumSize

        desk = DeskView(frame: frame, bookFrame: layout.frame)
        desk.autoresizesSubviews = false
        desk.autoresizingMask = [.width, .height]
        root.frame = frame
        root.wantsLayer = true
        root.addSubview(desk)
        window.contentView = root

        hint = NSTextField(labelWithString: "Press ⌘O to open a book")
        hint.textColor = NSColor(srgbRed: 0.96, green: 0.94, blue: 0.89, alpha: 0.7)
        hint.font = .systemFont(ofSize: 15)
        // Only for a file that couldn't be opened: the library is where books are found.
        hint.isHidden = true
        notice = NSTextField(labelWithString: "")
        notice.textColor = hint.textColor
        notice.font = .systemFont(ofSize: 14)
        notice.alignment = .center

        toolbarModel = ReaderToolbarModel(settings: settings)
        toolbar = ReaderToolbarHost(model: toolbarModel)
        super.init(window: window)
        watchingBooks = library?.$books.sink { [weak self] in self?.retitle(from: $0) }

        for view in [cover, spine, progressBar, placeholder] { view.wantsLayer = true }
        setUpPinchCover()
        cover.isHidden = true
        placeholder.isHidden = true
        placeholder.layer?.contentsGravity = .resize
        desk.addSubview(spine)
        desk.addSubview(hint)
        desk.addSubview(progressBar)
        notice.alphaValue = 0
        desk.addSubview(notice)
        ribbon.alphaValue = 0
        desk.addSubview(ribbon, positioned: .above, relativeTo: spine)
        // Over the pages, the spine and any curl, under the ribbon and the toolbar.
        desk.addSubview(pinchCover, positioned: .above, relativeTo: spine)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        desk.addSubview(toolbar)
        NSLayoutConstraint.activate([
            toolbar.centerXAnchor.constraint(equalTo: desk.centerXAnchor),
            toolbar.topAnchor.constraint(equalTo: desk.topAnchor, constant: 12),
        ])
        searchScrim.wantsLayer = true
        searchScrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        shortcutsScrim.wantsLayer = true
        shortcutsScrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.2).cgColor
        for view in [
            pageField, contentsScrim, contents, highlightsPanel, highlightBar, searchScrim, searchBox, shortcutsScrim,
            shortcutsPanel,
        ] as [NSView] {
            view.isHidden = true
            desk.addSubview(view)
        }

        window.delegate = self
        window.setFrameAutosaveName("ReaderWindow")
        if !window.setFrameUsingName("ReaderWindow") { window.center() }
        showTrafficLights(false, animated: false)
        wire()
        installMonitors()
        placeViews()
        applyColors(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReaderWindowController is created in code")
    }

    private func wire() {
        desk.onEdgeClick = { [weak self] direction in self?.edgeClicked(direction) }
        desk.spotAt = { [weak self] point in
            guard let self, let book = self.session?.book else { return Task { .own } }
            return book.spot(at: book.convert(point, from: self.desk))
        }
        desk.onSwipe = { [weak self] signal in
            guard let self, !self.isCovered, let session = self.session else { return }
            // A swipe may turn the page, which is then where the reader wants to stay.
            switch signal {
            case .start:
                // The swipe turns the page, so an edge click's turn still waiting would be one too many.
                self.desk.cancelEdgeTurn()
                self.closeShortcuts()
                self.places.turned()
                self.turnBegan()
            case .release, .abandon:
                session.turns.follow(signal)
                self.watchTurnLanding()
                return
            case .move:
                break
            }
            session.turns.follow(signal)
        }
        // The open contents and the scrim beside them take every click, so one beside them closes them.
        // The first that takes a click has it, so the search box comes before the scrim around it.
        desk.chrome = [
            shortcutsPanel, shortcutsScrim, contents, highlightsPanel, contentsScrim, pageField, toolbar, highlightBar,
            searchBox, searchScrim,
        ]
        contents.onChoose = { [weak self] entry in self?.choose(entry) }
        contentsScrim.onClick = { [weak self] in
            self?.closeContents()
            self?.closeHighlights()
        }
        highlightsPanel.onChoose = { [weak self] highlight in self?.choose(highlight) }
        highlightsPanel.onRemove = { [weak self] highlight in self?.remove(highlight) }
        highlightBar.onPress = { [weak self] mode in self?.pressedBar(mode) }
        pageField.onGo = { [weak self] typed in self?.goToPage(typed: typed) ?? false }
        pageField.onClose = { [weak self] in self?.closePageField() }
        searchScrim.onClick = { [weak self] in self?.closeSearch() }
        shortcutsScrim.onClick = { [weak self] in self?.closeShortcuts() }
        searchBox.onQuery = { [weak self] query in
            guard let self else { return }
            Task { await self.search(query) }
        }
        searchBox.onPick = { [weak self] row in self?.pickSearchMatch(at: row) }
        searchBox.onClose = { [weak self] in self?.closeSearch() }
        searchBox.onResize = { [weak self] in self?.placeSearchBox() }
        // The desk hears the mouse in an inactive window too, for the traffic lights. The toolbar
        // only wakes in the window being read.
        desk.onMouseMoved = { [weak self] point in
            guard let self, !self.isShowingLibrary else { return }
            if self.window?.isKeyWindow == true { self.wake() }
            self.followPointer(to: point)
        }
        desk.onMouseExited = { [weak self] in
            guard let self, !self.isShowingLibrary else { return }
            self.sleep()
            if !self.isFullscreen { self.showTrafficLights(false, animated: true) }
        }
        desk.onAppearanceChange = { [weak self] in self?.restyle(animated: true) }

        toolbarModel.onSettingsChange = { [weak self] settings in self?.change(settings) }
        toolbarModel.onCommand = { [weak self] command in self?.perform(command) }
        toolbarModel.onHover = { [weak self] hovering in
            self?.isOverToolbar = hovering
            if !hovering { self?.wake() }
        }
    }

    /// Removed when the window closes, and put back when it shows again.
    private func installMonitors() {
        guard keyMonitor == nil else { return }
        // A monitor, because the web view takes keys once it's been clicked.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        // A monitor, because the web view takes clicks on the book, and should: they select its text.
        clickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.followClick(event)
            return event
        }
        // A monitor, because the web view takes pinches over the book, and does nothing with them.
        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                  !self.isShowingLibrary
            else { return event }
            let phase: PinchPhase
            if event.phase.contains(.began) {
                phase = .began
            } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                phase = .ended
            } else {
                phase = .changed
            }
            let point = self.desk.convert(event.locationInWindow, from: nil)
            return self.pinch(phase, magnification: event.magnification, at: point) ? nil : event
        }
        // A monitor, because the web view takes scrolling over the book. Nothing in it scrolls, as
        // the book's in pages.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, !self.isShowingLibrary else { return event }
            let route = self.scrollRoute(
                isOurWindow: event.window === window, hasSheet: window.attachedSheet != nil,
                contents: self.scrollPlace(at: self.desk.convert(event.locationInWindow, from: nil)))
            switch route {
            case .passOn:
                return event
            case .swallow:
                return nil
            case .desk:
                self.desk.scrollWheel(with: event)
                return nil
            }
        }
    }

    // MARK: Showing and opening

    func show() {
        installMonitors()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static let fullscreenKey = "reader.fullscreen"

    /// Whether the window was in full screen when Readme last quit, as after Restart Now for an update.
    var wasFullscreen: Bool { defaults.bool(forKey: Self.fullscreenKey) }

    /// Goes back into full screen if the window was there when Readme last quit. Full screen makes the
    /// text bigger, so coming back without it would look like the text size had been lost.
    func restoreFullscreen() {
        guard wasFullscreen, !isFullscreen, let window, window.isVisible else { return }
        window.toggleFullScreen(nil)
    }

    /// Asks for one or more books in a sheet, and hands them to `chosen`.
    func chooseBook(_ chosen: @escaping ([URL]) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = BookFormats.standard.contentTypes
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            chosen(panel.urls)
        }
    }

    /// Asks for one or more library bundles in a sheet, and hands them to `chosen`.
    func chooseBundle(_ chosen: @escaping ([URL]) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.readmeLibrary]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            chosen(panel.urls)
        }
    }

    /// Asks what to do with the books of an import that are here already: Keep Mine, Combine, or
    /// Cancel, which is nil.
    func askImportChoice(existing: Int, total: Int) async -> ImportChoice? {
        closeQuote()
        guard let window, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = ImportQuestion.message(existing: existing, total: total)
        alert.informativeText = ImportQuestion.informative
        for title in ImportQuestion.buttons { alert.addButton(withTitle: title) }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return .keepMine
        case .alertSecondButtonReturn: return .combine
        default: return nil
        }
    }

    /// Asks where to save an export, in a sheet. Nil if the reader cancels, or a sheet is up already.
    func chooseExportDestination(suggestedName: String) async -> URL? {
        guard let window, window.attachedSheet == nil else { return nil }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.readmeLibrary]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let response = await panel.beginSheetModal(for: window)
        return response == .OK ? panel.url : nil
    }

    /// The library book that's open, whether or not the library is over it.
    var openBook: Book? {
        guard let session, session.book.isBookOpen else { return nil }
        return session.record
    }

    /// Opens a library book at `cfi`, or where the reader left it, or at its start, and puts the
    /// library away once it has landed. A place that's no longer in the book opens it at the same
    /// share of the way through. A book that won't open is handed to `onOpenFailed`, with the
    /// library left as it was. The book open before it has its place kept first.
    func open(_ book: Book, at cfi: String? = nil) async {
        guard let library else { return }
        if session != nil { await keepPlace() }
        // Taken off the shelf while the book before it was being put away.
        guard library.book(id: book.id) != nil else { return }
        if placeholderBookID != book.id {
            hidePlaceholder()
            showLastSpread(of: book)
        }
        await open(file: library.fileURL(for: book), record: book, at: cfi)
    }

    /// The open book's title was edited on the shelf over it, perhaps. One still opening gets its own as it lands.
    private func retitle(from books: [Book]) {
        guard openingBook == nil, let id = currentRecordID, let book = books.first(where: { $0.id == id }) else { return }
        if window?.title != book.title { window?.title = book.title }
    }

    /// The library book open or opening, whether or not it has landed.
    var currentRecordID: String? { session?.record?.id }

    /// Closes the book, as when it's taken off the shelf. Nothing more is kept for it.
    func closeBook() {
        opening?.cancel()
        openingBook = nil
        spreadMemory?.cancel()
        spreadWanted = false
        closeFailed()
    }

    /// Opens a file that isn't in the library, as the tests do.
    func open(_ url: URL, at cfi: String? = nil) async {
        await open(file: url, record: nil, at: cfi)
    }

    private func open(file url: URL, record: Book?, at cfi: String?) async {
        loadsStarted += 1
        opening?.cancel()
        session?.curl.end()
        session?.book.removeFromSuperview()
        session?.curl.removeFromSuperview()
        cover.removeFromSuperview()
        closeContents()
        closeHighlights()
        hideHighlightBar()
        bookHighlights = []
        highlightsPanel.resetFilter()
        setBookMarker(nil)
        turnWatch?.cancel()
        isTurning = false
        closePageField()
        closeSearch()
        searchQuery = ""
        searchOutcome = nil
        searchSelection = nil
        contentsLoading?.cancel()
        tableOfContents = nil
        // The shape kept with the book's last spread, so the book and that picture are laid out as
        // they'll be once it has opened. The open book has the last word.
        pageAspect = record.flatMap { spreads?.pageAspect(bookID: $0.id) }
        pageLabels = nil

        layout = bookFrame()
        let book = BookWebView(frame: layout.frame)
        let curl = CurlView(frame: layout.frame)
        // Shown once it has the book, so an empty white page never flashes up.
        book.alphaValue = 0
        noticeFading?.cancel()
        notice.alphaValue = 0
        // The spine's shadow belongs to the pages, so it lies on the book and the cover, and the
        // turning page passes over it. The curl draws its own on the pages beneath.
        desk.addSubview(book, positioned: .below, relativeTo: spine)
        desk.addSubview(cover, positioned: .above, relativeTo: book)
        desk.addSubview(curl, positioned: .above, relativeTo: spine)
        // On the pages, under the turning one.
        desk.addSubview(ribbon, positioned: .below, relativeTo: curl)
        let cache = SpreadCache(visible: book)
        let turns = TurnCoordinator(book: book, cache: cache, curl: curl, isZoomed: { [weak self] in
            self?.turnsAsOneSheet == true
        })
        zooming?.cancel()
        zooming = nil
        dropPinch()
        zoom = .fit
        isFitWidth = false
        desk.cancelEdgeTurn()
        session = Session(book: book, curl: curl, cache: cache, turns: turns, record: record)
        jumpsLanding = 0
        followingLink = false
        lastPlace = nil
        openingBook = book
        places.moved(to: nil)
        book.onRelocate = { [weak self, weak book] location in
            guard let self, let book, self.session?.book === book else { return }
            self.relocated(to: location, in: book)
        }
        book.onSelection = { [weak self, weak book] info in
            guard let self, let book, self.session?.book === book else { return }
            self.selectionChanged(info)
        }
        book.onHighlightClicked = { [weak self, weak book] cfi, rect in
            guard let self, let book, self.session?.book === book else { return }
            self.highlightClicked(cfi, rect: rect)
        }
        // A link is a jump the window didn't make, so it counts as one: when it's followed and when
        // it lands.
        book.onLink = { [weak self, weak book] landed in
            guard let self, let book, self.session?.book === book else { return }
            // An edge click on a link that's still waiting to turn the page would turn the new one.
            self.desk.cancelEdgeTurn()
            self.places.turned()
            self.followingLink = !landed
        }
        hint.isHidden = true
        placeViews()
        applyColors(animated: false)

        let opening = Task { [weak self] in
            defer { if self?.openingBook === book { self?.openingBook = nil } }
            do {
                guard let self else { return }
                await book.applyStyles(
                    css: self.css(), columns: self.layout.columns, columnWidth: self.layout.columnWidth, theme: self.theme)
                var bookID = record?.id
                if bookID == nil { bookID = await self.bookID(of: url) }
                var saved: ReaderLocation?
                if let bookID { saved = await self.positions?.location(bookID: bookID) }
                let start = cfi ?? saved?.cfi
                // How far through the book the place was, for when the place itself is gone.
                let share = saved.flatMap { $0.cfi == start ? $0.fraction : nil }
                guard !Task.isCancelled, self.session?.book === book else { return }
                // Drawn as the book opens, so a marked page never shows bare.
                if let bookID, let store = self.library?.highlights {
                    let marks = await store.highlights(bookID: bookID)
                    guard !Task.isCancelled, self.session?.book === book else { return }
                    self.bookHighlights = marks
                    // Set here, as the session learns the book's ID only once it's open, and a
                    // highlight can move as the book opens.
                    book.onHighlightMoved = { [weak self, weak book] from, to in
                        guard let self, let book, self.session?.book === book else { return }
                        self.highlightMoved(from: from, to: to, bookID: bookID, in: book)
                    }
                    await book.setHighlights(
                        marks.map(\.cfi), texts: Self.texts(of: marks), colors: Self.colors(of: marks, theme: self.theme))
                }
                if let bookID, let store = self.library?.markers {
                    let marker = await store.marker(bookID: bookID)
                    guard !Task.isCancelled, self.session?.book === book else { return }
                    self.setBookMarker(marker)
                    await book.setMarker(marker?.cfi)
                }
                let location = try await book.open(url, at: start)
                guard !Task.isCancelled, self.session?.book === book else { return }
                self.session?.bookID = bookID
                let info = await book.info()
                guard !Task.isCancelled, self.session?.book === book else { return }
                self.capabilities = info?.capabilities ?? .reflowable
                // Fixed pages are laid out by their shape, which only the open book knows: as big as
                // the desk allows, one or two across.
                let aspect = info?.pageAspect
                if aspect != nil || self.pageAspect != nil {
                    self.pageAspect = aspect
                    if aspect != nil {
                        self.pageLabels = await book.pageLabels()
                        guard !Task.isCancelled, self.session?.book === book else { return }
                    }
                    self.layout = self.bookFrame()
                    self.placeViews()
                    self.applyColors(animated: false)
                    await book.applyStyles(
                    css: self.css(), columns: self.layout.columns, columnWidth: self.layout.columnWidth, theme: self.theme)
                    guard !Task.isCancelled, self.session?.book === book else { return }
                }
                // The book opens on the page that holds its place, which starts before it. A place it
                // couldn't find is replaced by where it opened, or by the same share of the way through.
                var place = await book.place() ?? location.cfi
                guard !Task.isCancelled, self.session?.book === book else { return }
                let isLost = start != nil && place != start
                if isLost, let share, share > 0, let found = await book.go(toFraction: share) {
                    guard !Task.isCancelled, self.session?.book === book else { return }
                    place = await book.place() ?? found.cfi
                    guard !Task.isCancelled, self.session?.book === book else { return }
                }
                self.places.moved(to: place)
                let opened = self.places.capture(place)
                self.window?.title = record.map { self.library?.book(id: $0.id)?.title ?? $0.title } ?? url.deletingPathExtension().lastPathComponent
                self.show(book.currentLocation ?? location)
                await book.settle()
                guard !Task.isCancelled, self.session?.book === book else { return }
                self.openingBook = nil
                // A page turned as the book settled is where the reader now is.
                if isLost || self.places.hasTurned(since: opened), let here = book.currentLocation {
                    self.keep(here, in: book)
                } else if let bookID, let here = book.currentLocation {
                    self.onRead?(bookID, here, false)
                }
                // The library stays until there's a book to show instead, so one that won't open
                // leaves it where it is.
                if record != nil { self.showBook(animated: true) }
                self.updateRibbon(animated: false)
                // The book opens where it was left. If the reader marked a page elsewhere, it says so.
                let mentionsMarker = self.bookMarker != nil && book.currentLocation?.isMarked == false
                if let marker = self.bookMarker, mentionsMarker {
                    self.showNotice("Marker on page \(self.printedNumber(ofPage: marker.page)) — ⌘⇧D to go there")
                }
                // Over the last spread, if that's showing, so the page never dims on its way in.
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.motion
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    book.animator().alphaValue = 1
                }, completionHandler: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.session?.book === book else { return }
                        self.hidePlaceholder()
                    }
                })
                if let here = book.currentLocation { await cache.refresh(around: here) }
                self.rememberSpread()
                // Asked last, as it reads the first pages' text: a scanned PDF can be read, but not
                // searched or highlighted, which it says unless the marker's notice is showing.
                if !mentionsMarker {
                    let hasText = await book.hasText()
                    guard !Task.isCancelled, self.session?.book === book else { return }
                    if ScanNotice.shouldSay(hasText: hasText, key: bookID ?? url.path) { self.showNotice(ScanNotice.text) }
                }
            } catch {
                Self.log.error("Opening failed: \(String(describing: error), privacy: .public)")
                guard !Task.isCancelled, let self, self.session?.book === book else { return }
                if let record {
                    self.closeFailed()
                    self.onOpenFailed?(record)
                } else {
                    self.showFailure(of: url)
                }
            }
        }
        self.opening = opening
        await opening.value
    }

    private func showFailure(of url: URL) {
        closeFailed()
        hint.stringValue = "\(url.lastPathComponent) couldn't be opened"
        hint.isHidden = false
        placeViews()
    }

    private func closeFailed() {
        session?.book.removeFromSuperview()
        session?.curl.removeFromSuperview()
        desk.cancelEdgeTurn()
        session = nil
        hidePlaceholder()
        setBookMarker(nil)
        updateRibbon(animated: false)
        toolbarModel.timeLeft = nil
        window?.title = "Readme"
        placeViews()
    }

    // MARK: The library and the last spread

    /// Lays `view` over the desk, to be shown by `showLibrary`.
    func setLibrary(_ view: NSView) {
        libraryHost?.removeFromSuperview()
        view.frame = root.bounds
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        view.isHidden = !isShowingLibrary
        view.alphaValue = isShowingLibrary ? 1 : 0
        root.addSubview(view, positioned: .above, relativeTo: desk)
        libraryHost = view
    }

    /// Fades the library in over the book, which stays open beneath it at its place.
    func showLibrary(animated: Bool = true) {
        guard !isShowingLibrary else { return }
        isShowingLibrary = true
        onShowingLibraryChange?(true)
        closeContents()
        closePageField()
        closeSearch()
        closeShortcuts()
        desk.abandonSwipe()
        abandonPinch()
        desk.cancelEdgeTurn()
        sleep()
        if let window, window.firstResponder !== window { window.makeFirstResponder(nil) }
        showTrafficLights(true, animated: animated)
        Task { await self.flushSpread() }
        guard let host = libraryHost else { return }
        host.isHidden = false
        fade(host, to: 1, animated: animated)
    }

    /// Fades the library away from over the book that's open.
    func showBook(animated: Bool = true) {
        guard isShowingLibrary else { return }
        isShowingLibrary = false
        onShowingLibraryChange?(false)
        // A field on the shelf mustn't keep the keyboard, or the reader's keys would type into it.
        if let window, let host = libraryHost, (window.firstResponder as? NSView)?.isDescendant(of: host) == true {
            window.makeFirstResponder(nil)
        }
        showTrafficLights(isFullscreen, animated: animated)
        guard let host = libraryHost else { return }
        fade(host, to: 0, animated: animated) { [weak self] in
            guard let self, !self.isShowingLibrary else { return }
            host.isHidden = true
        }
    }

    private func fade(_ view: NSView, to alpha: CGFloat, animated: Bool, then done: (@MainActor () -> Void)? = nil) {
        let moves = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = moves ? Self.motion : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = alpha
        }, completionHandler: {
            Task { @MainActor in done?() }
        })
    }

    /// What a picture of `book`'s spread shows: the page's own size, styles and columns, and the scale
    /// the picture was taken at.
    private func signature(of image: CGImage, in book: BookWebView) -> String {
        let size = book.frame.size
        let scale = size.width > 0 ? CGFloat(image.width) / size.width : 0
        return LastSpreadCache.signature(
            size: size, scale: scale, columns: book.columns, columnWidth: book.columnWidth, css: book.css)
    }

    /// The look a spread would have in the window now, to match a kept picture against.
    private func spreadSignature() -> String {
        LastSpreadCache.signature(
            size: layout.frame.size, scale: window?.backingScaleFactor ?? 2, columns: layout.columns,
            columnWidth: layout.columnWidth, css: css())
    }

    /// Shows the picture of the spread `book` was left on, if one was kept in the look the window has
    /// now. True if it did.
    @discardableResult
    func showLastSpread(of book: Book) -> Bool {
        guard let spreads else { return false }
        // The book's pages' shape, kept with its picture: the book before it may have had others.
        pageAspect = spreads.pageAspect(bookID: book.id)
        // Each book opens at fit, where its picture was taken, whatever the book before it was zoomed to.
        zoom = .fit
        isFitWidth = false
        layout = bookFrame()
        guard let image = spreads.image(bookID: book.id, signature: spreadSignature()) else { return false }
        placeholderBookID = book.id
        hint.isHidden = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeholder.layer?.contents = image
        placeholder.isHidden = false
        // Under the pages, which fade in over it, and under the spine's shadow, as the pages are.
        if let page = session?.book {
            desk.addSubview(placeholder, positioned: .below, relativeTo: page)
        } else {
            desk.addSubview(placeholder, positioned: .below, relativeTo: spine)
        }
        CATransaction.commit()
        placeViews()
        applyColors(animated: false)
        return true
    }

    private func hidePlaceholder() {
        placeholderBookID = nil
        placeholder.isHidden = true
        placeholder.layer?.contents = nil
        placeholder.removeFromSuperview()
        placeViews()
    }

    var isShowingLastSpread: Bool { placeholderBookID != nil }

    /// Keeps a picture of the spread the reader's on, at most once a `spreadInterval`, and soon after
    /// the last place asked for.
    private func rememberSpread() {
        guard spreads != nil, session?.bookID != nil else { return }
        spreadWanted = true
        guard spreadMemory == nil else { return }
        var wait = Duration.zero
        if let last = lastSpreadAttempt { wait = max(.zero, Self.spreadInterval - last.duration(to: .now)) }
        spreadMemory = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            await self?.writeSpread()
            self?.spreadMemory = nil
            if self?.spreadWanted == true { self?.rememberSpread() }
        }
    }

    private func writeSpread() async {
        spreadWanted = false
        lastSpreadAttempt = .now
        // A layout change remembers it once it's over.
        guard let spreads, let session, let bookID = session.bookID, let here = session.book.currentLocation,
              !isLayingOut
        else { return }
        // A resize that hasn't settled may not have reached the pictures yet.
        guard !isResizeSettling else {
            spreadWanted = true
            return
        }
        // A book taken off the shelf while it lay open under the library keeps nothing.
        if session.record != nil, library?.book(id: bookID) == nil { return }
        // It opens at fit, so a picture of it zoomed would be wrong, and the last one at fit may be of
        // another page. Back at fit, one is kept again.
        if zoom.isPastFit {
            await spreads.remove(bookID: bookID)
            return
        }
        var image = session.cache.imagesBelong(to: here) ? session.cache.image(for: .current) : nil
        if image == nil {
            // A picture taken mid-curl would be of the wrong page, so it waits for the next chance.
            guard !session.turns.isTurning else {
                spreadWanted = true
                return
            }
            image = await snapshot(of: session.book)
        }
        guard let image, self.session?.book === session.book, session.book.currentLocation?.cfi == here.cfi,
              !isLayingOut, !isResizeSettling, !zoom.isPastFit
        else { return }
        spreads.save(image, signature: signature(of: image, in: session.book), pageAspect: pageAspect, bookID: bookID)
    }

    /// Takes the picture that's waiting now, and returns once it's written.
    private func flushSpread() async {
        if let memory = spreadMemory {
            memory.cancel()
            await memory.value
        }
        await spreads?.written()
    }

    /// A quiet line along the bottom of the desk that goes by itself.
    func showNotice(_ text: String) {
        notice.stringValue = text
        notice.sizeToFit()
        placeViews()
        fade(notice, to: 1, animated: true)
        noticeFading?.cancel()
        noticeFading = Task { [weak self] in
            try? await Task.sleep(for: Self.noticeDuration)
            guard !Task.isCancelled, let self else { return }
            self.fade(self.notice, to: 0, animated: true)
        }
    }

    private func show(_ location: ReaderLocation) {
        toolbarModel.timeLeft = TimeLeft.text(minutes: location.chapterMinutesLeft)
        toolbarModel.isMarked = location.isMarked
        placeProgress(location, animated: true)
    }

    /// Nil if there's nowhere to keep places, or the file can't be read.
    private func bookID(of url: URL) async -> String? {
        guard positions != nil else { return nil }
        do {
            return try await BookID.of(url)
        } catch {
            Self.log.error("Reading the book's ID failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Keeping the place

    /// While the book opens or its layout changes, it lands on pages near the reader's place that
    /// aren't where they are, so only the moves made outside those are kept.
    private var isLayingOut: Bool {
        openingBook != nil || restyling != nil || places.isChangingLayout
    }

    private func relocated(to location: ReaderLocation, in book: BookWebView) {
        hideHighlightBar()
        show(location)
        updateRibbon(animated: true)
        // While laying out too, so the place a book opens on is the one its first turn starts from.
        // Outside laying out, a place no jump or link brought is a page turned, by key, click or swipe.
        let byTurning = jumpsLanding == 0 && !followingLink
        let finishing = FinishRule.finishes(from: lastPlace, to: location, byTurning: byTurning)
        lastPlace = location
        if !isLayingOut { keep(location, in: book, finishing: finishing) }
    }

    /// The reader is at `location` in `book` now: layout changes go back to it, and it's saved under
    /// that book's ID. A place from a book that's no longer the one open is nobody's.
    private func keep(_ location: ReaderLocation, in book: BookWebView, finishing: Bool = false) {
        guard let session, session.book === book else { return }
        places.moved(to: location.cfi)
        guard let bookID = session.bookID else { return }
        writer?.save(location, bookID: bookID)
        onRead?(bookID, location, finishing)
        rememberSpread()
    }

    /// Returns once the turns, jumps and restyles under way are over and the reader's place is
    /// written, and then the picture of its spread.
    func keepPlace() async {
        await placesKept()
        await flushSpread()
    }

    /// Returns once the turns, jumps and restyles under way are over and the reader's place is
    /// written. The app waits for this as it quits, before the picture of the spread, which can be slow.
    func placesKept() async {
        await session?.turns.landed()
        await jumping?.value
        await restyling?.value
        await pinchCommit?.value
        await zooming?.value
        await writer?.written()
    }

    // MARK: Commands and keys

    func perform(_ command: ReaderCommand) {
        // The menu bar's shortcuts still work over the Quote Picture sheet, and the book is behind it.
        if quoteModel != nil { return }
        // Over the library, only what's about the window does anything.
        if isShowingLibrary && command != .toggleFullscreen && command != .showLibrary { return }
        // Nor what the book's format doesn't offer.
        guard capabilities.allows(command) else { return }
        // An edge click's turn still waiting would land after whatever the command does.
        desk.cancelEdgeTurn()
        // The shortcuts are put away once one is used.
        if command != .showShortcuts { closeShortcuts() }
        switch command {
        case .biggerText, .smallerText:
            if capabilities.zoomsInsteadOfText {
                zoomBook(command == .biggerText ? .zoomIn : .zoomOut)
                return
            }
            var changed = settings
            changed.fontSize = ReaderCommand.fontSize(after: command, from: settings.fontSize)
            change(changed)
        case .fitPage:
            zoomBook(.fitPage)
        case .fitWidth:
            zoomBook(.fitWidth)
        case .toggleFullscreen:
            window?.toggleFullScreen(nil)
        case .showLibrary:
            onShowLibrary?()
        case .toggleTOC:
            toggleContents()
        case .toggleHighlights:
            toggleHighlights()
        case .goToStart:
            jump { await $0.goToStart() }
        case .goToEnd:
            jump { await $0.goToEnd() }
        case .goToPage:
            showPageField()
        case .toggleMarker:
            toggleMarker()
        case .goToMarker:
            guard let marker = bookMarker else { return }
            jump { await $0.go(toCFI: marker.cfi) }
        case .find:
            showSearch()
        case .showShortcuts:
            if isShortcutsShown { closeShortcuts() } else { showShortcuts() }
        }
    }

    // MARK: Zoom

    /// Zooms the open book, one step after another as the commands come, and keeps what it answers.
    /// Past fit the book takes the whole desk, and back at fit its pages' shape again (`fillsDesk`);
    /// fit width takes the desk first, as it's the desk's width the pages fill.
    private func zoomBook(_ request: PageZoom.Request) {
        guard let book = session?.book else { return }
        let earlier = zooming
        zooming = Task { [weak self, weak book] in
            await earlier?.value
            guard let self, let book, !Task.isCancelled, self.session?.book === book else { return }
            // Zooming in from 400% or more, as fit width can be on pages much taller than wide, leaves
            // the pages as they are (renderers/fixed.js `zoomAttribute`), fit width included.
            self.isFitWidth = request == .fitWidth
                || (request == .zoomIn && self.isFitWidth && self.zoom.factor >= Self.maxPinchFactor - 0.01)
            if self.isFitWidth { await self.layOutBook(book) }
            guard !Task.isCancelled, self.session?.book === book,
                  var zoom = await book.setZoom(request), self.session?.book === book
            else { return }
            self.zoom = zoom
            if self.bookFrame() != self.layout {
                await self.layOutBook(book)
                guard !Task.isCancelled, self.session?.book === book else { return }
                // The same zoom in the book's new size, which may pan where it didn't, or not.
                zoom = await book.setZoom(self.isFitWidth ? .fitWidth : .factor(zoom.factor)) ?? zoom
                guard self.session?.book === book else { return }
                self.zoom = zoom
            }
            self.refreshSpreads(of: book)
        }
    }

    /// The same zoom again in the book's new size, once the zooms asked for are done: a page that
    /// panned may now fit, or the other way about.
    private func zoomAgain(_ book: BookWebView) async {
        guard isFitWidth || zoom.isPastFit else { return }
        let earlier = zooming
        let again = Task { [weak self] in
            await earlier?.value
            guard let self, !Task.isCancelled, self.session?.book === book, self.isFitWidth || self.zoom.isPastFit
            else { return }
            await book.settle()
            guard let zoom = await book.setZoom(self.isFitWidth ? .fitWidth : .factor(self.zoom.factor)),
                  !Task.isCancelled, self.session?.book === book
            else { return }
            self.zoom = zoom
        }
        zooming = again
        await again.value
    }

    /// The curl's pictures, and the one the book next opens over, are of its pages at fit, so they're
    /// let go as it zooms and made again once it's back.
    private func refreshSpreads(of book: BookWebView) {
        guard let session, session.book === book, let here = book.currentLocation else { return }
        Task { await session.cache.refresh(around: here) }
        rememberSpread()
    }

    // MARK: Pinch

    enum PinchPhase { case began, changed, ended }

    /// Takes a pinch over the desk. True if it zooms the book, false if it's left alone.
    ///
    /// A pinch zooms a PDF to wherever the fingers stop, between fit and 400%, about the point between
    /// them, as Preview does. Drawing the pages at each size as the fingers move would be far too slow,
    /// so while they move it's a picture of the book that grows and shrinks, over the desk. When they
    /// let go the book is zoomed to match, panned so the spot that was under the fingers still is, and
    /// the picture comes off once the pages are drawn. `point` is on the desk.
    @discardableResult
    func pinch(_ phase: PinchPhase, magnification: CGFloat, at point: CGPoint) -> Bool {
        guard let book = session?.book, capabilities.zoom else { return false }
        switch phase {
        case .began:
            // A pinch that comes while the last is still being drawn is let go: it would start from
            // a picture of a zoom that's about to change.
            guard pinchCommit == nil else {
                activePinch = nil
                return true
            }
            activePinch = ActivePinch(at: point, factor: zoom.factor, frame: layout.frame)
            pinchPictureTaking = Task { [weak self, weak book] in
                guard let book, let image = await self?.snapshot(of: book), let self,
                      self.activePinch != nil || self.pinchCommit != nil
                else { return }
                self.showPinchPicture(image)
            }
        case .changed:
            guard var pinch = activePinch else { return true }
            pinch.scale *= 1 + magnification
            // Spread from past 400% (fit width on pages much taller than wide), the fingers leave the
            // page as it is, rather than shrinking it to 400%.
            pinch.scale = min(max(1, Self.maxPinchFactor / pinch.factor), max(1 / pinch.factor, pinch.scale))
            activePinch = pinch
            placePinchPicture()
        case .ended:
            guard let pinch = activePinch else { return true }
            activePinch = nil
            let factor = pinch.factor * pinch.scale
            // From past 400%, a pinch that stops still past it leaves the page as it is (and at fit
            // width): only one that comes down to 400% or less zooms.
            let isPast400 = pinch.factor > Self.maxPinchFactor && factor > Self.maxPinchFactor + 0.005
            guard abs(factor - pinch.factor) > 0.005, !isPast400 else {
                pinchPictureTaking?.cancel()
                hidePinchPicture()
                return true
            }
            let taking = pinchPictureTaking
            pinchCommit = Task { [weak self, weak book] in
                guard let self, let book else { return }
                await self.zooming?.value
                guard !Task.isCancelled, self.session?.book === book else { return }
                let spot = try? await book.spot(at: self.bookPoint(pinch.at))
                guard !Task.isCancelled, self.session?.book === book else { return }
                self.zoomBook(factor < 1.005 ? .fitPage : .factor(min(Self.maxPinchFactor, factor)))
                await self.zooming?.value
                guard !Task.isCancelled else { return }
                if let spot, self.session?.book === book {
                    try? await book.show(spot, at: self.bookPoint(pinch.at))
                    await book.settle()
                    await self.painted(book)
                }
                await taking?.value
                guard !Task.isCancelled else { return }
                self.hidePinchPicture()
                self.pinchCommit = nil
            }
        }
        return true
    }

    /// The largest zoom, as a multiple of fit page: the last of foliate's zoom steps.
    private static let maxPinchFactor = 4.0

    private struct ActivePinch {
        /// Where the fingers came down, on the desk.
        var at: CGPoint
        /// The zoom when they did.
        var factor: Double
        /// Where the book was then.
        var frame: CGRect
        /// How much the fingers have spread since.
        var scale: CGFloat = 1
    }
    private var activePinch: ActivePinch?
    private var pinchPictureTaking: Task<Void, Never>?
    private var pinchCommit: Task<Void, Never>?
    /// Over the desk, the colour of it, while a pinch is under way and until its zoom is drawn.
    private let pinchCover = NSView()
    private let pinchPicture = CALayer()
    /// Where the pinch's picture was taken, which it's scaled about the fingers from.
    private var pinchPictureFrame: CGRect = .zero

    private func setUpPinchCover() {
        pinchCover.wantsLayer = true
        pinchCover.isHidden = true
        pinchCover.layer?.masksToBounds = true
        pinchCover.layer?.addSublayer(pinchPicture)
    }

    /// `point` on the desk, in points from the book's top left, where the book is now.
    private func bookPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - layout.frame.minX, y: layout.frame.maxY - point.y)
    }

    private func showPinchPicture(_ image: CGImage) {
        guard let pinch = activePinch else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pinchCover.frame = desk.bounds
        pinchCover.layer?.backgroundColor = desk.layer?.backgroundColor
        pinchPicture.transform = CATransform3DIdentity
        pinchPicture.frame = pinch.frame
        pinchPictureFrame = pinch.frame
        pinchPicture.contents = image
        pinchPicture.contentsGravity = .resize
        pinchCover.isHidden = false
        CATransaction.commit()
        placePinchPicture()
    }

    /// Scales the picture about where the fingers came down, which stays put, as the spot of the page
    /// there will once it's zoomed.
    private func placePinchPicture() {
        guard let pinch = activePinch, !pinchCover.isHidden else { return }
        let centre = CGPoint(x: pinchPictureFrame.midX, y: pinchPictureFrame.midY)
        let shift = CGPoint(x: (pinch.at.x - centre.x) * (1 - pinch.scale), y: (pinch.at.y - centre.y) * (1 - pinch.scale))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pinchPicture.transform = CATransform3DScale(
            CATransform3DMakeTranslation(shift.x, shift.y, 0), pinch.scale, pinch.scale, 1)
        CATransaction.commit()
    }

    private func hidePinchPicture() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pinchCover.isHidden = true
        pinchPicture.contents = nil
        CATransaction.commit()
    }

    /// Lets go of a pinch, its picture and the zoom it was waiting to make, as another book opens.
    private func dropPinch() {
        activePinch = nil
        pinchPictureTaking?.cancel()
        pinchPictureTaking = nil
        pinchCommit?.cancel()
        pinchCommit = nil
        hidePinchPicture()
    }

    /// The end of a pinch may never come once the library, a sheet or another window has taken over, so
    /// its picture comes off, and the zoom stays as it was. A pinch already let go finishes by itself.
    private func abandonPinch() {
        guard activePinch != nil else { return }
        activePinch = nil
        pinchPictureTaking?.cancel()
        hidePinchPicture()
    }

    /// Whether the picture a pinch zooms is over the book. For tests.
    var isPinchCoverShown: Bool { !pinchCover.isHidden }

    /// Lays the book out again where `bookFrame` now puts it, and waits for it to settle there.
    private func layOutBook(_ book: BookWebView) async {
        layout = bookFrame()
        placeViews()
        applyColors(animated: false)
        await book.applyStyles(css: css(), columns: layout.columns, columnWidth: layout.columnWidth, theme: theme)
        await book.settle()
    }

    /// Where a scroll over the window goes. A page bigger than the window pans under it, so the
    /// scroll goes to the web view, and never turns the page.
    func scrollRoute(isOurWindow: Bool, hasSheet: Bool, contents: ScrollRoute.Contents) -> ScrollRoute {
        let route = ScrollRoute(isOurWindow: isOurWindow, hasSheet: hasSheet, contents: contents)
        return route == .desk && zoom.pans ? .passOn : route
    }

    // MARK: Shortcuts

    /// Shows every shortcut over the book, with whatever else was open over it put away.
    private func showShortcuts() {
        closeContents()
        closeHighlights()
        closePageField()
        closeSearch()
        hideHighlightBar()
        shortcutsPanel.setTheme(theme)
        if !isShortcutsShown {
            shortcutsPanel.alphaValue = 0
            shortcutsScrim.alphaValue = 0
        }
        isShortcutsShown = true
        shortcutsScrim.isHidden = false
        shortcutsPanel.isHidden = false
        placeShortcuts()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            shortcutsPanel.animator().alphaValue = 1
            shortcutsScrim.animator().alphaValue = 1
        }
    }

    func closeShortcuts() {
        guard isShortcutsShown else { return }
        isShortcutsShown = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            shortcutsPanel.animator().alphaValue = 0
            shortcutsScrim.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isShortcutsShown else { return }
                self.shortcutsPanel.isHidden = true
                self.shortcutsScrim.isHidden = true
            }
        })
    }

    /// In the middle of the window.
    private func placeShortcuts() {
        let height = ShortcutsPanel.preferredHeight
        shortcutsPanel.frame = NSRect(
            x: ((desk.bounds.width - ShortcutsPanel.width) / 2).rounded(),
            y: ((desk.bounds.height - height) / 2).rounded(),
            width: ShortcutsPanel.width, height: height)
        shortcutsScrim.frame = desk.bounds
    }

    // MARK: Search

    /// Opens the search box over the book, with the last search still in it.
    private func showSearch() {
        guard session != nil else { return }
        closeContents()
        closeHighlights()
        closePageField()
        hideHighlightBar()
        searchBox.setTheme(theme)
        if !isSearchShown { searchBox.alphaValue = 0 }
        isSearchShown = true
        searchScrim.frame = desk.bounds
        searchScrim.isHidden = false
        searchBox.isHidden = false
        searchBox.begin(query: searchQuery, outcome: searchOutcome, selected: searchSelection)
        placeSearchBox()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            searchBox.animator().alphaValue = 1
        }
    }

    /// Closes the box without moving. Called again as the field gives up the keyboard, which does
    /// nothing then.
    func closeSearch() {
        guard isSearchShown else { return }
        isSearchShown = false
        searchScrim.isHidden = true
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
           (editor.delegate as? NSView)?.isDescendant(of: searchBox) == true {
            window?.makeFirstResponder(nil)
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            searchBox.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isSearchShown else { return }
                self.searchBox.isHidden = true
            }
        })
    }

    /// Searches the open book for `query` straight away, and shows what's found. A reply to a search
    /// that's since been replaced, or to another book, is dropped.
    func search(_ query: String) async {
        searchQuery = query
        guard let book = session?.book, SearchResults.isSearchable(query) else {
            searchOutcome = nil
            searchSelection = nil
            searchBox.show(nil, for: query)
            return
        }
        guard let outcome = await book.search(query, limit: SearchResults.limit),
              searchQuery == query, session?.book === book
        else { return }
        searchOutcome = outcome
        searchSelection = nil
        searchBox.show(outcome, for: query)
        searchSelection = searchBox.selected
    }

    /// Closes the box and goes to the match, which glows for a moment once there.
    func pickSearchMatch(at index: Int) {
        guard let matches = searchOutcome?.matches, matches.indices.contains(index) else { return }
        let match = matches[index]
        searchSelection = index
        let glow = Self.glowColor(theme)
        jump { book in
            let landed = await book.go(toCFI: match.cfi)
            await book.flash(match.cfi, color: glow)
            return landed
        }
    }

    /// Centred below where the toolbar would be, like the go-to-page field.
    private func placeSearchBox() {
        let height = searchBox.preferredHeight
        searchBox.frame = NSRect(
            x: ((desk.bounds.width - SearchBox.width) / 2).rounded(),
            y: desk.bounds.height - 52 - height,
            width: SearchBox.width, height: height)
        searchScrim.frame = desk.bounds
    }

    func handle(_ event: NSEvent) -> Bool {
        // Esc puts the shortcuts away, and any other key does what it does once they're gone.
        if isShortcutsShown, event.window === window, event.keyCode == 53 {
            closeShortcuts()
            return true
        }
        // 1 to 4 pick a colour while the highlight bar shows.
        if !highlightBar.isHidden, !isShortcutsShown, event.window === window, window?.attachedSheet == nil,
           !isShowingLibrary, !(window?.firstResponder is NSText),
           let color = HighlightBar.color(
               forKey: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags) {
            if !event.isARepeat { pressedBar(.color(color)) }
            return true
        }
        guard let window, event.window === window, window.attachedSheet == nil, !isShowingLibrary,
              let action = KeyAction.of(
                key: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode, modifiers: event.modifierFlags,
                isRepeat: event.isARepeat, isFullscreen: isFullscreen, isTyping: window.firstResponder is NSText,
                isInContents: isContentsShown || isHighlightsShown)
        else {
            // Esc puts the bar away.
            if event.keyCode == 53, !highlightBar.isHidden, event.window === window {
                hideHighlightBar()
                return true
            }
            if event.keyCode == 53, isShowingLibrary, event.window === window, window?.attachedSheet == nil,
               let onLibraryEscape {
                onLibraryEscape()
                return true
            }
            if isShowingLibrary, event.window === window, window?.attachedSheet == nil,
               event.charactersIgnoringModifiers?.lowercased() == "f",
               event.modifierFlags.intersection(KeyShortcut.relevantModifiers) == [.command], let onLibraryFind {
                onLibraryFind()
                return true
            }
            return false
        }
        if isShortcutsShown, action != .command(.showShortcuts), action != .ignore { closeShortcuts() }
        // A key that does something comes after an edge click's turn still waiting, which is dropped.
        if action != .ignore { desk.cancelEdgeTurn() }
        switch action {
        case let .command(command):
            perform(command)
        case let .turn(direction, isRepeat):
            guard session != nil else { return false }
            turn(direction, isRepeat: isRepeat)
        case .leaveFullscreen:
            window.toggleFullScreen(nil)
        case .closeContents:
            closeContents()
            closeHighlights()
        case .ignore:
            break
        }
        return true
    }

    /// Passes the left button on to the desk, which turns the page for a plain click near an edge. A
    /// click that brings the window forward is only that, as AppKit has it for views, and so is one on
    /// a window with a sheet, or with the library over the book.
    private func followClick(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        if event.type == .leftMouseDown {
            ignoresClick = !window.isKeyWindow || window.attachedSheet != nil || isShowingLibrary
        }
        guard !ignoresClick else { return }
        desk.follow(event)
    }

    /// A click on a page's edge turns the page. The desk has already left alone one the page took
    /// itself: on a link, such as a page number in the contents, or on a highlight.
    private func edgeClicked(_ direction: TurnDirection) {
        guard !isCovered, !isShowingLibrary, session != nil else { return }
        turn(direction)
    }

    func turn(_ direction: TurnDirection, isRepeat: Bool = false) {
        guard !isCovered, let session else { return }
        places.turned()
        turnBegan()
        session.turns.turn(direction, isRepeat: isRepeat)
        watchTurnLanding()
    }

    // MARK: Jumps

    /// Takes the book somewhere new with no curl, once the turns before it have landed. A jump is a
    /// new place, so it counts as a turn when it's asked for and again when it lands: a restyle won't
    /// take the reader back to a place captured before it landed.
    private func jump(_ go: @escaping (BookWebView) async -> ReaderLocation?) {
        guard let session else { return }
        desk.cancelEdgeTurn()
        dropSelection()
        closeContents()
        closePageField()
        closeSearch()
        places.turned()
        jumping = Task { [weak self] in
            // Counted from when the jump moves the book, not when it's asked for: a turn asked for
            // before it lands first, and one asked for after it waits for it to land.
            _ = await session.turns.jump { [weak self] in
                self?.jumpsLanding += 1
                defer { self?.jumpsLanding -= 1 }
                return await go(session.book)
            }
            self?.places.turned()
        }
    }

    /// Goes to the page typed into the field and closes it. False, leaving it open, if what was typed
    /// isn't a page number.
    @discardableResult
    func goToPage(typed: String) -> Bool {
        guard let here = session?.book.currentLocation,
              let page = GoToPage.page(forTyped: typed, pageCount: here.pageCount, labels: pageLabels)
        else { return false }
        jump { await $0.go(toPage: page) }
        return true
    }

    /// What `page` is called: the number printed on it, such as "iii", or else its place in the book.
    private func printedNumber(ofPage page: Int) -> String {
        guard let pageLabels, pageLabels.indices.contains(page - 1), !pageLabels[page - 1].isEmpty
        else { return String(page) }
        return pageLabels[page - 1]
    }

    /// Closes the contents and goes to the chapter. A link the book can't follow just now is found by
    /// how far through the book it is, and one with no place in the book goes nowhere.
    func choose(_ entry: TOCEntry) {
        guard let fraction = entry.fraction else { return }
        jump { book in
            switch await book.go(toHref: entry.href) {
            case let .went(landed): landed
            case .unresolved: await book.go(toFraction: fraction)
            }
        }
    }

    private func showPageField() {
        guard let here = session?.book.currentLocation, here.pageCount > 0 else { return }
        closeContents()
        closeSearch()
        placeViews()
        pageField.setTheme(theme)
        if !isPageFieldShown { pageField.alphaValue = 0 }
        isPageFieldShown = true
        pageField.isHidden = false
        pageField.begin(page: here.page, label: here.pageLabel, pageCount: here.pageCount)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pageField.animator().alphaValue = 1
        }
    }

    /// Closes the field without moving. Called again as the field gives up the keyboard, which does
    /// nothing then.
    func closePageField() {
        guard isPageFieldShown else { return }
        isPageFieldShown = false
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
           (editor.delegate as? NSView)?.isDescendant(of: pageField) == true {
            window?.makeFirstResponder(nil)
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pageField.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isPageFieldShown else { return }
                self.pageField.isHidden = true
            }
        })
    }

    // MARK: Contents

    /// A book with no contents has nothing to show, so this does nothing for it.
    private func toggleContents() {
        if isContentsShown {
            closeContents()
            return
        }
        guard let session, session.book.isBookOpen else { return }
        contentsLoading?.cancel()
        contentsLoading = Task { [weak self] in
            guard let self else { return }
            let entries: [TOCEntry]
            if let known = self.tableOfContents {
                entries = known
            } else {
                entries = await session.book.toc()
                guard !Task.isCancelled, self.session?.book === session.book else { return }
                self.tableOfContents = entries
            }
            guard !Task.isCancelled, !entries.isEmpty else { return }
            self.openContents(entries, at: session.book.currentLocation?.fraction ?? 0)
        }
    }

    /// Slides the contents in over the left of the book, with the keyboard theirs.
    private func openContents(_ entries: [TOCEntry], at fraction: Double) {
        closePageField()
        closeSearch()
        closeHighlights()
        hideHighlightBar()
        isContentsShown = true
        contents.setTheme(theme)
        contents.show(entries, at: fraction)
        contents.frame = contentsFrame(shown: false)
        contents.isHidden = false
        contentsScrim.frame = desk.bounds
        contentsScrim.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            contents.animator().frame = contentsFrame(shown: true)
        }
        contents.focus()
    }

    private func closeContents() {
        contentsLoading?.cancel()
        guard isContentsShown else { return }
        isContentsShown = false
        contentsScrim.isHidden = true
        if contents.hasFocus { window?.makeFirstResponder(nil) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            contents.animator().frame = contentsFrame(shown: false)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isContentsShown else { return }
                self.contents.isHidden = true
            }
        })
    }

    private func contentsFrame(shown: Bool) -> NSRect {
        NSRect(x: shown ? 0 : -TOCSidebar.width, y: 0, width: TOCSidebar.width, height: desk.bounds.height)
    }

    /// Where an open panel is relative to a point on the desk, for routing scrolling.
    func scrollPlace(at point: NSPoint) -> ScrollRoute.Contents {
        // The search box scrolls its own list, and the page behind it never turns.
        if isSearchShown { return searchBox.frame.contains(point) ? .under : .beside }
        guard isContentsShown || isHighlightsShown else { return .closed }
        return contents.frame.contains(point) || highlightsPanel.frame.contains(point) ? .under : .beside
    }

    // MARK: Highlights

    /// The colour a picked search match glows in: a purple, which no highlight can have, so the glow
    /// is never taken for one.
    static func glowColor(_ theme: Theme) -> String {
        switch theme {
        case .paper: "#8a4fd0"
        case .sepia: "#7a3fc4"
        case .night: "#a87bf0"
        }
    }

    private var highlightStore: HighlightStore? { library?.highlights }

    /// The reader selected words, or let go of them.
    private func selectionChanged(_ info: BookWebView.SelectionInfo?) {
        guard let info else {
            // A click on a highlight collapses the selection just after it's shown the bar.
            if let shown = barShownAt, targetedHighlight != nil, shown.duration(to: .now) < .milliseconds(400) { return }
            hideHighlightBar()
            return
        }
        guard capabilities.highlights, highlightStore != nil, session?.bookID != nil, !isContentsShown,
              !isHighlightsShown else { return }
        selection = info
        if let highlight = bookHighlights.first(where: { $0.cfi == info.cfi }) {
            targetedHighlight = info.cfi
            showHighlightBar(.edit(highlight.color), at: info.rect)
        } else {
            targetedHighlight = nil
            showHighlightBar(.add, at: info.rect)
        }
    }

    private func highlightClicked(_ cfi: String, rect: CGRect) {
        guard !isContentsShown, !isHighlightsShown,
              let highlight = bookHighlights.first(where: { $0.cfi == cfi }) else { return }
        selection = nil
        targetedHighlight = cfi
        showHighlightBar(.edit(highlight.color), at: rect)
    }

    /// `rect` is on the page, from its top left. The bar goes by it, in the desk.
    private func showHighlightBar(_ mode: HighlightBar.Mode, at rect: CGRect) {
        guard let book = session?.book else { return }
        let target = CGRect(
            x: book.frame.minX + rect.minX,
            y: book.frame.minY + book.bounds.height - rect.maxY,
            width: rect.width, height: rect.height)
        highlightBar.setTheme(theme)
        highlightBar.show(mode)
        highlightBar.frame = HighlightBar.frame(for: target, in: desk.bounds, mode: mode)
        highlightBar.isHidden = false
        barShownAt = .now
    }

    private func hideHighlightBar() {
        highlightBar.isHidden = true
        selection = nil
        targetedHighlight = nil
        barShownAt = nil
    }

    private func pressedBar(_ action: HighlightBar.Action) {
        if action == .quote { return showQuote() }
        guard let cfi = targetedHighlight else {
            guard case let .color(color) = action, let info = selection else { return }
            return addHighlight(from: info, in: color)
        }
        guard let highlight = bookHighlights.first(where: { $0.cfi == cfi }) else { return hideHighlightBar() }
        switch action {
        case let .color(color):
            recolor(highlight, to: color)
        case .remove:
            remove(highlight)
        case .quote:
            break
        }
    }

    // MARK: Quote pictures

    /// The sheet that makes a picture of the highlight the bar is over, or of the words selected.
    private func showQuote() {
        guard let window, window.attachedSheet == nil, let bookID = session?.bookID else { return }
        let highlight = targetedHighlight.flatMap { cfi in bookHighlights.first { $0.cfi == cfi } }
        guard let text = highlight?.text ?? selection?.text else { return hideHighlightBar() }
        hideHighlightBar()
        // The library's own record, as the session's is from before any edit to its details.
        let record = library?.books.first { $0.id == bookID }
        let model = QuoteModel(
            quote: Quote(
                passage: text, title: record?.title ?? window.title, author: record?.author, color: highlight?.color),
            theme: theme, font: settings.font)
        QuoteExport.emptyFolder()
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: QuoteSheet(
            model: model,
            onCopy: { [weak self] in self?.copyQuote() },
            onSave: { [weak self] in self?.saveQuote() },
            onShare: { [weak self] button in self?.shareQuote(from: button) },
            onDone: { [weak self] in self?.closeQuote() })))
        sheet.styleMask = [.titled]
        quoteModel = model
        window.beginSheet(sheet) { [weak self] _ in self?.quoteModel = nil }
    }

    func closeQuote() {
        guard quoteModel != nil, let window, let sheet = window.attachedSheet else { return }
        quoteModel = nil
        window.endSheet(sheet)
    }

    private static let quoteFailed = "The picture couldn’t be made."

    private func copyQuote() {
        guard let model = quoteModel else { return }
        guard let png = model.png else { return model.note = Self.quoteFailed }
        model.note = QuoteExport.copy(png) ? "Copied" : "The picture couldn’t be copied."
    }

    private func saveQuote() {
        guard let model = quoteModel, let sheet = window?.attachedSheet, sheet.attachedSheet == nil else { return }
        guard let png = model.png else { return model.note = Self.quoteFailed }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = QuotePicture.fileName(for: model.quote.title)
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: sheet) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                model.note = "Saved"
            } catch {
                model.note = error.localizedDescription
            }
        }
    }

    private func shareQuote(from button: NSView) {
        guard let model = quoteModel else { return }
        guard let png = model.png else { return model.note = Self.quoteFailed }
        do {
            let file = try QuoteExport.shareFile(png, title: model.quote.title)
            NSSharingServicePicker(items: [file]).show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } catch {
            model.note = error.localizedDescription
        }
    }

    private func addHighlight(from info: BookWebView.SelectionInfo, in color: HighlightColor) {
        guard let session, let bookID = session.bookID, let store = highlightStore else { return }
        hideHighlightBar()
        let highlight = Highlight(
            cfi: info.cfi, text: info.text, chapterTitle: info.chapterTitle, fraction: info.fraction,
            color: color)
        let theme = theme
        Task { [weak self] in
            await store.add(highlight, bookID: bookID)
            await session.book.addHighlight(info.cfi, text: info.text, color: color.hex(self?.theme ?? theme))
            await session.book.clearSelection()
            await self?.highlightsChanged(bookID: bookID, in: session.book)
        }
    }

    /// Its own colour only puts the bar away.
    private func recolor(_ highlight: Highlight, to color: HighlightColor) {
        guard let session, let bookID = session.bookID, let store = highlightStore else { return }
        hideHighlightBar()
        guard color != highlight.color else { return }
        let theme = theme
        Task { [weak self] in
            await store.recolor(id: highlight.id, to: color, bookID: bookID)
            await session.book.addHighlight(highlight.cfi, text: highlight.text, color: color.hex(self?.theme ?? theme))
            await session.book.clearSelection()
            await self?.highlightsChanged(bookID: bookID, in: session.book)
        }
    }

    private func remove(_ highlight: Highlight) {
        guard let session, let bookID = session.bookID, let store = highlightStore else { return }
        hideHighlightBar()
        Task { [weak self] in
            await store.remove(id: highlight.id, bookID: bookID)
            await session.book.removeHighlight(highlight.cfi)
            await self?.highlightsChanged(bookID: bookID, in: session.book)
        }
    }

    /// Each highlight's words, by CFI, so the page can find one again by them.
    static func texts(of marks: [Highlight]) -> [String: String] {
        Dictionary(marks.map { ($0.cfi, $0.text) }, uniquingKeysWith: { first, _ in first })
    }

    /// Each highlight's shade on the theme's page, by CFI.
    static func colors(of marks: [Highlight], theme: Theme) -> [String: String] {
        Dictionary(marks.map { ($0.cfi, $0.color.hex(theme)) }, uniquingKeysWith: { first, _ in first })
    }

    /// The page found a highlight's words away from its CFI and drew it there: that's kept.
    private func highlightMoved(from: String, to: String, bookID: String, in book: BookWebView) {
        guard let store = highlightStore else { return }
        if let place = bookHighlights.firstIndex(where: { $0.cfi == from }) { bookHighlights[place].cfi = to }
        Task { [weak self] in
            await store.move(from: from, to: to, bookID: bookID)
            await self?.highlightsChanged(bookID: bookID, in: book)
        }
    }

    /// Reads the book's highlights again, and has the curl's pictures redrawn with them.
    private func highlightsChanged(bookID: String, in book: BookWebView) async {
        guard let store = highlightStore else { return }
        let marks = await store.highlights(bookID: bookID)
        guard session?.book === book else { return }
        bookHighlights = marks
        if isHighlightsShown { highlightsPanel.show(marks) }
        if let here = book.currentLocation { await session?.cache.refresh(around: here) }
        rememberSpread()
        // The theme may have changed while one was being marked.
        recolorHighlights()
    }

    /// The reader changed theme: the highlights are redrawn in its shades, unless they're in them.
    private func recolorHighlights() {
        guard let book = session?.book, book.isBookOpen, !bookHighlights.isEmpty else { return }
        let colors = Self.colors(of: bookHighlights, theme: theme)
        guard colors != book.highlightColors else { return }
        Task { [weak self] in
            await book.setHighlights(book.highlightCFIs, texts: book.highlightTexts, colors: colors)
            guard let self, self.session?.book === book, let here = book.currentLocation else { return }
            await self.session?.cache.refresh(around: here)
        }
    }

    /// Goes to the highlight.
    func choose(_ highlight: Highlight) {
        jump { await $0.go(toCFI: highlight.cfi) }
    }

    private func toggleHighlights() {
        if isHighlightsShown {
            closeHighlights()
            return
        }
        guard let session, session.book.isBookOpen, let bookID = session.bookID, let store = highlightStore else { return }
        Task { [weak self] in
            let marks = await store.highlights(bookID: bookID)
            guard let self, self.session?.book === session.book else { return }
            self.bookHighlights = marks
            self.openHighlights(marks)
        }
    }

    private func openHighlights(_ marks: [Highlight]) {
        closePageField()
        closeSearch()
        closeContents()
        hideHighlightBar()
        isHighlightsShown = true
        highlightsPanel.setTheme(theme)
        highlightsPanel.show(marks)
        highlightsPanel.frame = contentsFrame(shown: false)
        highlightsPanel.isHidden = false
        contentsScrim.frame = desk.bounds
        contentsScrim.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            highlightsPanel.animator().frame = contentsFrame(shown: true)
        }
        highlightsPanel.focus()
    }

    private func closeHighlights() {
        guard isHighlightsShown else { return }
        isHighlightsShown = false
        contentsScrim.isHidden = true
        if highlightsPanel.hasFocus { window?.makeFirstResponder(nil) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            highlightsPanel.animator().frame = contentsFrame(shown: false)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isHighlightsShown else { return }
                self.highlightsPanel.isHidden = true
            }
        })
    }

    // MARK: Reading marker

    /// The ribbon's colour: a muted red on the paper and sepia pages, softer on the night page.
    static func ribbonColor(_ theme: Theme) -> NSColor {
        switch theme {
        case .paper: NSColor(srgbRed: 0.69, green: 0.23, blue: 0.20, alpha: 1)
        case .sepia: NSColor(srgbRed: 0.62, green: 0.24, blue: 0.18, alpha: 1)
        case .night: NSColor(srgbRed: 0.62, green: 0.34, blue: 0.32, alpha: 1)
        }
    }

    private func setBookMarker(_ marker: Marker?) {
        bookMarker = marker
        onMarkerChange?(marker != nil)
    }

    /// Marks the spread on show, moving the marker if it was elsewhere, or takes it away if this is
    /// the spread that holds it.
    private func toggleMarker() {
        guard let session, session.book.isBookOpen, let bookID = session.bookID, let store = library?.markers,
              let here = session.book.currentLocation
        else { return }
        let book = session.book
        let previous = marking
        marking = Task { [weak self] in
            await previous?.value
            await session.turns.landed()
            guard let self, self.session?.book === book else { return }
            if book.currentLocation?.isMarked == true {
                await store.remove(bookID: bookID)
                await book.setMarker(nil)
                guard self.session?.book === book else { return }
                self.setBookMarker(nil)
                self.showNotice("Marker removed")
            } else {
                let at = book.currentLocation ?? here
                let place = await book.place() ?? at.cfi
                guard let cfi = await book.setMarker(place) else { return }
                let marker = Marker(cfi: cfi, fraction: at.fraction, page: at.page, chapterTitle: at.chapterTitle)
                await store.set(marker, bookID: bookID)
                guard self.session?.book === book else { return }
                self.setBookMarker(marker)
                self.showNotice("Marked page \(self.printedNumber(ofPage: at.page))")
            }
            if let here = book.currentLocation { self.show(here) }
            self.updateRibbon(animated: true)
        }
    }

    /// A page is about to turn: the ribbon leaves it until the turn has landed.
    private func turnBegan() {
        turnWatch?.cancel()
        isTurning = true
        updateRibbon(animated: false)
        dropSelection()
    }

    /// Words selected and not marked aren't carried to another page, however the page turns, and the
    /// highlight bar goes with them.
    private func dropSelection() {
        guard !highlightBar.isHidden || selection != nil else { return }
        let wasSelected = selection != nil
        hideHighlightBar()
        guard wasSelected, let book = session?.book else { return }
        Task { await book.clearSelection() }
    }

    /// Shows the ribbon again, if the spread it lands on holds the marker, once every turn has landed.
    private func watchTurnLanding() {
        guard let turns = session?.turns else { return }
        turnWatch?.cancel()
        turnWatch = Task { [weak self] in
            await turns.landed()
            guard !Task.isCancelled, let self else { return }
            self.isTurning = false
            self.updateRibbon(animated: true)
        }
    }

    private func updateRibbon(animated: Bool) {
        let on = !isTurning && session?.book.isBookOpen == true && session?.book.currentLocation?.isMarked == true
        toolbarModel.isMarked = session?.book.currentLocation?.isMarked == true
        guard on != isRibbonOn else { return }
        isRibbonOn = on
        fade(ribbon, to: on ? 1 : 0, animated: animated)
    }

    // MARK: For tests

    var location: ReaderLocation? { session?.book.currentLocation }
    var deskView: NSView { desk }
    /// The curl's images around the place, once the cache has made them.
    func spreadImages() async -> [CGImage] {
        guard let session else { return [] }
        await session.cache.neighboursReady()
        return [SpreadSlot.current, .next, .previous].compactMap { session.cache.image(for: $0) }
    }
    /// How many times a book has begun loading.
    private(set) var loadsStarted = 0
    var book: BookWebView? { session?.book }
    var layoutColumns: Int { layout.columns }
    /// Where the book lies on the desk. For tests.
    var bookFrameRect: CGRect { layout.frame }
    /// Whether the app's own spine is drawn down the middle of the book. For tests.
    var isSpineShown: Bool { !spine.isHidden }
    var isShowingContents: Bool { isContentsShown }
    var isShowingPageField: Bool { isPageFieldShown }
    var isShowingHighlights: Bool { isHighlightsShown }
    var highlightsShown: [Highlight] { highlightsPanel.highlights }
    var highlightFilter: HighlightColor? { highlightsPanel.filter }
    func filterHighlights(by color: HighlightColor?) { highlightsPanel.choose(filter: color) }
    func pressHighlightBar(_ action: HighlightBar.Action = .color(.yellow)) { highlightBar.press(action) }
    var highlightBarMode: HighlightBar.Mode? { highlightBar.isHidden ? nil : highlightBar.mode }
    var contentsEntries: [TOCEntry] { contents.entries }
    var marker: Marker? { bookMarker }
    var isRibbonShown: Bool { isRibbonOn }
    var noticeText: String { notice.stringValue }
    var searchBoxFrame: NSRect { searchBox.frame }
    /// Where a row of the search box's list is, in the window's coordinates.
    func searchRowPoint(_ row: Int) -> NSPoint { searchBox.convert(searchBox.rowCenter(row), to: nil) }

    /// Returns once the contents have been read and the restyles and jumps under way are done.
    func settled() async {
        await resizeSettling?.value
        await contentsLoading?.value
        await restyling?.value
        await jumping?.value
        await restyling?.value
        await marking?.value
    }

    // MARK: Settings and layout

    func change(_ changed: ReaderSettings) {
        guard changed != settings else { return }
        settings = changed
        settings.save(defaults)
        if toolbarModel.settings != settings { toolbarModel.settings = settings }
        restyle(animated: true)
    }

    /// Where the reader is, or the spread shown before anything's known.
    private var place: String? {
        places.place(showing: session?.book.currentLocation?.cfi)
    }

    var theme: Theme {
        let isDark = desk.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return settings.resolvedTheme(systemIsDark: isDark)
    }

    private func css() -> String {
        ReadingCSS.css(settings, theme: theme, fullscreen: isFullscreen)
    }

    /// Lays the book out for the settings, theme and window as they are now, then refreshes the
    /// curl's images. `animated` crossfades from the old look over 200 ms.
    /// `returningTo` is a place captured earlier, as a resize or fullscreen does when it starts.
    /// Otherwise it's where the book is now.
    private func restyle(animated: Bool, returningTo capture: PlaceKeeper.Capture? = nil) {
        restyleWanted = true
        restyleAnimated = restyleAnimated || animated
        restyleCapture = restyleCapture ?? capture ?? places.capture(place)
        guard restyling == nil else { return }
        restyling = Task { [weak self] in
            while let self, self.restyleWanted {
                self.restyleWanted = false
                let animated = self.restyleAnimated
                let capture = self.restyleCapture
                self.restyleAnimated = false
                self.restyleCapture = nil
                await self.applyLayout(animated: animated, returningTo: capture)
            }
            self?.restyling = nil
        }
    }

    private func applyLayout(animated: Bool, returningTo capture: PlaceKeeper.Capture?) async {
        layout = bookFrame()
        let css = css()
        guard let session, session.book.isBookOpen else {
            placeViews()
            applyColors(animated: animated)
            return
        }
        let book = session.book
        let restyles = book.css != css || book.columns != layout.columns || book.columnWidth != layout.columnWidth
        if restyles && animated { await coverBook(session) }
        placeViews()
        if restyles {
            await book.applyStyles(css: css, columns: layout.columns, columnWidth: layout.columnWidth, theme: theme)
        }
        // Read after the restyle, so a page turned meanwhile is kept.
        if let cfi = places.target(capture), book.currentLocation?.cfi != cfi {
            _ = await book.go(toCFI: cfi)
        }
        await zoomAgain(book)
        if restyles && animated {
            await book.settle()
            await painted(book)
        }
        applyColors(animated: animated)
        uncoverBook()
        // A book opened meanwhile has its own place to show.
        if self.session?.book === book, let here = book.currentLocation {
            show(here)
            // A page turned while the layout changed is where the reader now is.
            if places.hasTurned(since: capture) { keep(here, in: book) }
            await session.cache.refresh(around: here)
            rememberSpread()
        }
    }

    /// Lays the old look over the book, so the new one can arrive behind it and fade in.
    private func coverBook(_ session: Session) async {
        session.curl.end()
        let here = session.book.currentLocation
        var image = here.flatMap { session.cache.imagesBelong(to: $0) ? session.cache.image(for: .current) : nil }
        if image == nil { image = await snapshot(of: session.book) }
        guard let image else { return }
        isCovered = true
        cover.frame = session.book.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.layer?.contents = image
        cover.layer?.opacity = 1
        cover.isHidden = false
        CATransaction.commit()
    }

    private func uncoverBook() {
        guard isCovered else { return }
        isCovered = false
        let layer = cover.layer
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isCovered else { return }
            self.cover.isHidden = true
            self.cover.layer?.contents = nil
        }
        animate(layer, "opacity", to: Float(0))
        CATransaction.commit()
    }

    /// Returns once the web view has what it's been given on screen, or soon after if it can't say.
    private func painted(_ book: BookWebView) async {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        configuration.snapshotWidth = 1
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let wait = OneShot(continuation)
            book.webView.takeSnapshot(with: configuration) { _, _ in wait.finish() }
            Task {
                try? await Task.sleep(for: Self.paintTimeout)
                wait.finish()
            }
        }
    }

    private func snapshot(of book: BookWebView) async -> CGImage? {
        await withCheckedContinuation { continuation in
            book.webView.takeSnapshot(with: nil) { image, _ in
                continuation.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }

    /// A zoomed book's pages pan and draw their own fold, which pans with them; the spine would stay
    /// put. Zooming can leave the book's frame as it was (a spread that already fills the desk's
    /// width), so this follows the zoom as well as the layout.
    private func showOrHideSpine() {
        spine.isHidden = layout.columns != 2 || fillsDesk || (session == nil && placeholderBookID == nil)
    }

    /// Puts the book, its curl and the spine where the layout says, at once.
    private func placeViews() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        desk.bookFrame = layout.frame
        if let session {
            session.book.frame = layout.frame
            session.curl.frame = layout.frame
        }
        spine.frame = layout.frame
        ribbon.frame = MarkerRibbon.frame(in: layout.frame)
        showOrHideSpine()
        placeholder.frame = layout.frame
        if isContentsShown {
            contents.frame = contentsFrame(shown: true)
            contentsScrim.frame = desk.bounds
        }
        if isHighlightsShown {
            highlightsPanel.frame = contentsFrame(shown: true)
            contentsScrim.frame = desk.bounds
        }
        hideHighlightBar()
        // Below the toolbar, where it would be if it were awake.
        if isSearchShown { placeSearchBox() }
        if isShortcutsShown { placeShortcuts() }
        pageField.frame = NSRect(
            x: ((desk.bounds.width - GoToPageField.size.width) / 2).rounded(),
            y: desk.bounds.height - 52 - GoToPageField.size.height,
            width: GoToPageField.size.width, height: GoToPageField.size.height)
        notice.frame.origin = NSPoint(
            x: ((desk.bounds.width - notice.frame.width) / 2).rounded(), y: max(8, (layout.frame.minY - notice.frame.height) / 2).rounded())
        hint.sizeToFit()
        hint.frame.origin = NSPoint(
            x: ((desk.bounds.width - hint.frame.width) / 2).rounded(),
            y: ((desk.bounds.height - hint.frame.height) / 2).rounded())
        if let location = session?.book.currentLocation {
            placeProgress(location, animated: false)
        } else {
            progressBar.frame = NSRect(x: 0, y: 0, width: 0, height: 1)
        }
        CATransaction.commit()
    }

    /// The hairline runs along the bottom of the desk, full at the end of the book.
    private func placeProgress(_ location: ReaderLocation, animated: Bool) {
        let share = location.isAtEnd ? 1 : min(1, max(0, location.fraction))
        let width = (desk.bounds.width * share).rounded()
        let target = NSRect(x: 0, y: 0, width: width, height: 1)
        guard animated else {
            progressBar.frame = target
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.motion
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            progressBar.animator().frame = target
        }
    }

    /// The desk, spine, hairline, toolbar and back of a single turning page take the theme's colours.
    private func applyColors(animated: Bool) {
        let theme = theme
        let colors = ReadingCSS.colors(theme)
        toolbarModel.theme = theme
        contents.setTheme(theme)
        highlightsPanel.setTheme(theme)
        highlightBar.setTheme(theme)
        recolorHighlights()
        pageField.setTheme(theme)
        searchBox.setTheme(theme)
        ribbon.color = Self.ribbonColor(theme)
        session?.turns.pageColor = colors.page.cgColor
        session?.curl.spineColor = layout.columns == 2 ? colors.spine.cgColor : nil
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            animate(desk.layer, "backgroundColor", to: colors.desk.cgColor)
            animate(progressBar.layer, "backgroundColor", to: colors.soft.cgColor)
        } else {
            desk.layer?.backgroundColor = colors.desk.cgColor
            progressBar.layer?.backgroundColor = colors.soft.cgColor
        }
        spine.setColor(colors.spine.cgColor, animated: animated)
        CATransaction.commit()
    }

    /// Changes a layer property with the app's ease-out over 200 ms.
    private func animate(_ layer: CALayer?, _ keyPath: String, to value: Any) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        animation.toValue = value
        animation.duration = Self.motion
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.setValue(value, forKeyPath: keyPath)
        layer.add(animation, forKey: keyPath)
    }

    // MARK: Window

    func windowDidResize(_ notification: Notification) {
        // The page under an edge click's turn still waiting is being laid out again.
        desk.cancelEdgeTurn()
        // A resize nobody's dragging, such as zooming, is a layout change too, and the book's landings
        // during it aren't the reader's moves.
        if !places.isChangingLayout {
            places.beginLayoutChange(at: place)
            isResizeOwnChange = true
        }
        let wanted = bookFrame()
        // A change in the number of pages can't wait for the window to stop, or two columns would
        // squeeze onto one page.
        // Restyles during a live resize or fullscreen transition go back to where it began.
        if wanted.columns != layout.columns {
            restyle(animated: false, returningTo: places.layoutChangeCapture)
        } else {
            layout = wanted
            placeViews()
        }
        resizeSettling?.cancel()
        isResizeSettling = true
        resizeSettling = Task { [weak self] in
            try? await Task.sleep(for: Self.resizeQuiet)
            guard !Task.isCancelled, let self else { return }
            self.isResizeSettling = false
            if self.isResizeOwnChange {
                self.endLayoutChange()
            } else {
                self.restyle(animated: false, returningTo: self.places.layoutChangeCapture)
            }
        }
    }

    /// A live resize or fullscreen transition takes over a resize that's still settling, and its place.
    private func beginLayoutChange() {
        places.beginLayoutChange(at: place)
        isResizeOwnChange = false
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        beginLayoutChange()
    }

    /// The change is over, whether or not the size changed, so its place is used now or never.
    func windowDidEndLiveResize(_ notification: Notification) {
        endLayoutChange()
    }

    private func endLayoutChange() {
        isResizeOwnChange = false
        guard places.isChangingLayout else { return }
        resizeSettling?.cancel()
        isResizeSettling = false
        restyle(animated: false, returningTo: places.endLayoutChange())
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        beginLayoutChange()
        isFullscreen = true
        toolbarModel.isFullscreen = true
        showTrafficLights(true, animated: false)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        defaults.set(true, forKey: Self.fullscreenKey)
        endLayoutChange()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        beginLayoutChange()
        isFullscreen = false
        toolbarModel.isFullscreen = false
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        defaults.set(false, forKey: Self.fullscreenKey)
        endLayoutChange()
        showTrafficLights(isShowingLibrary, animated: true)
    }

    /// A transition that doesn't happen leaves the window as it was, and its text size with it.
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isFullscreen = false
        toolbarModel.isFullscreen = false
        endLayoutChange()
        showTrafficLights(isShowingLibrary, animated: true)
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        isFullscreen = true
        toolbarModel.isFullscreen = true
        endLayoutChange()
    }

    /// Monitors would keep acting for a window that's gone. `show` puts them back.
    func windowWillClose(_ notification: Notification) {
        desk.cancelEdgeTurn()
        for monitor in [keyMonitor, scrollMonitor, clickMonitor, magnifyMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        keyMonitor = nil
        scrollMonitor = nil
        magnifyMonitor = nil
        clickMonitor = nil
    }

    /// The end of a gesture may never reach a window that's lost the keyboard, and no page should stay
    /// held up for that.
    func windowDidResignKey(_ notification: Notification) {
        // No page turns behind the reader's back once they've gone to another window.
        desk.cancelEdgeTurn()
        desk.abandonSwipe()
        abandonPinch()
        sleep()
    }

    /// The monitor leaves a pinch alone while a sheet's up, so one under way wouldn't hear its end.
    func windowWillBeginSheet(_ notification: Notification) {
        abandonPinch()
    }

    // MARK: Waking and sleeping

    private func wake() {
        let now = ProcessInfo.processInfo.systemUptime
        idle.activity(at: now)
        setAwake(true)
        idleCheck?.cancel()
        idleCheck = Task { [weak self, idle] in
            try? await Task.sleep(for: .seconds(idle.delay))
            guard !Task.isCancelled, let self else { return }
            if self.isOverToolbar {
                self.wake()
            } else if !self.idle.isAwake(at: ProcessInfo.processInfo.systemUptime) {
                self.setAwake(false)
            }
        }
    }

    private func sleep() {
        idle.sleep()
        idleCheck?.cancel()
        setAwake(false)
    }

    private func setAwake(_ awake: Bool) {
        guard toolbarModel.isAwake != awake else { return }
        toolbarModel.isAwake = awake
        if !awake && isFullscreen { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    /// True if a pointer at `point` on the desk is over the title bar's strip along its top.
    /// In fullscreen they're the system's, shown in its reveal bar, so they're always left visible.
    static func showsTrafficLights(
        at point: NSPoint, in bounds: NSRect, titleBarHeight: CGFloat, isFullscreen: Bool = false
    ) -> Bool {
        if isFullscreen { return true }
        return titleBarHeight > 0 && bounds.contains(point) && point.y >= bounds.maxY - titleBarHeight
    }

    private func followPointer(to point: NSPoint) {
        guard let window else { return }
        let titleBar = desk.bounds.height - window.contentLayoutRect.height
        let visible = Self.showsTrafficLights(
            at: point, in: desk.bounds, titleBarHeight: titleBar, isFullscreen: isFullscreen)
        showTrafficLights(visible, animated: true)
    }

    /// The close, minimise and zoom buttons show only while the pointer's in the title bar's strip.
    private func showTrafficLights(_ visible: Bool, animated: Bool) {
        guard visible != areTrafficLightsShown,
              let buttons = window?.standardWindowButton(.closeButton)?.superview
        else { return }
        areTrafficLightsShown = visible
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? Self.motion : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            buttons.animator().alphaValue = visible ? 1 : 0
        }
    }
}

/// Lies over the desk while the contents are open, so a click beside them closes them and turns no page.
private final class ContentsScrim: NSView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

/// A plain layer-backed view that never takes the mouse.
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
