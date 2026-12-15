import AppKit
import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// Reading a PDF in the reader page (Phase 3 of the PDF plan): pages, spreads, the ends, places,
/// Go to Page, the contents, links, the marker and the text layer. `pdf-book.pdf` has 12 sheets
/// labelled i–iv then 1–8, an outline and links on sheet 2; `pdf-short.pdf` has 10 plain sheets.
/// Runs in a window that's never shown, as the curl's offscreen view does.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PDFReadingTests {
    let window: NSWindow
    let view: BookWebView

    init() {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = BookWebView(frame: frame)
        window.contentView = view
    }

    private func open(
        _ name: String, at cfi: String? = nil, columns: Int = 2, theme: Theme = .paper
    ) async throws -> ReaderLocation {
        await view.applyStyles(css: "", columns: columns, theme: theme)
        return try await view.open(fixture(name), at: cfi)
    }

    /// The sheet numbers of the pages on show, in order, read from their text layers.
    private func sheetsShown() async throws -> [Int] {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            return fxl.getContents().map(({ doc }) =>
                Number(/Sheet (\\d+),/.exec(doc.querySelector('.textLayer')?.textContent ?? '')?.[1] ?? 0))
            """, as: [Int].self) ?? []
    }

    // MARK: Opening and turning

    @Test func opensOnTheFirstPage() async throws {
        let location = try await open("pdf-book.pdf")
        #expect(location.page == 1)
        #expect(location.pageCount == 12)
        #expect(location.fraction == 0)
        #expect(location.isAtStart)
        #expect(!location.isAtEnd)
        #expect(location.pageLabel == "i")
        #expect(location.chapterTitle == "Front Matter")
        #expect(try await sheetsShown() == [1])
        let info = try #require(await view.info())
        #expect(info.format == "pdf")
        #expect(info.title == "Tides and Flats")
        let aspect = try #require(info.pageAspect)
        #expect(abs(aspect - 612.0 / 792.0) < 0.001)
    }

    @Test func twoPagesASpreadWithTheFirstAlone() async throws {
        _ = try await open("pdf-book.pdf")
        var location = try #require(await view.next())
        #expect(location.page == 2)
        #expect(try await sheetsShown() == [2, 3])
        location = try #require(await view.next())
        #expect(location.page == 4)
        #expect(try await sheetsShown() == [4, 5])
        // Back is the same spread, and the same place, as on.
        location = try #require(await view.previous())
        #expect(location.page == 2)
        location = try #require(await view.previous())
        #expect(location.page == 1)
        #expect(location.isAtStart)
        #expect(await view.previous() == nil)
    }

    @Test func oneColumnShowsOnePage() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        var location = try #require(await view.next())
        #expect(location.page == 2)
        #expect(try await sheetsShown() == [2])
        location = try #require(await view.next())
        #expect(location.page == 3)
        #expect(location.pageLabel == "iii")
        #expect(location.fraction == 2.0 / 12.0)
    }

    @Test func changingColumnsKeepsThePage() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = await view.go(toPage: 7)
        await view.applyStyles(css: "", columns: 2)
        #expect(try await sheetsShown() == [6, 7])
        await view.applyStyles(css: "", columns: 1)
        #expect(try await sheetsShown() == [7])
        #expect(view.currentLocation?.page == 7)
    }

    @Test func theLastSpreadOfAShortPDFIsTheEnd() async throws {
        _ = try await open("pdf-short.pdf")
        var location: ReaderLocation?
        for _ in 0..<5 { location = await view.next() }
        let last = try #require(location)
        // 1 | 2–3 | 4–5 | 6–7 | 8–9 | 10: the last spread starts 90% of the way in.
        #expect(last.page == 10)
        #expect(last.fraction == 0.9)
        #expect(last.isAtEnd)
        #expect(await view.next() == nil)
    }

    @Test func goToEndAndStart() async throws {
        _ = try await open("pdf-short.pdf")
        let end = try #require(await view.goToEnd())
        #expect(end.isAtEnd)
        #expect(end.page == 10)
        let start = try #require(await view.goToStart())
        #expect(start.isAtStart)
        #expect(start.page == 1)
    }

    // MARK: Places

    @Test func reopensOnTheSamePageAfterAResize() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        let seventh = try #require(await view.go(toPage: 7))
        #expect(seventh.page == 7)
        window.setContentSize(NSSize(width: 640, height: 900))
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 900)
        await view.settle()
        let reopened = try await open("pdf-book.pdf", at: seventh.cfi, columns: 1)
        #expect(reopened.page == 7)
        #expect(reopened.cfi == seventh.cfi)
    }

    @Test func aPlaceInTwoPagesIsTheSpreadsFirstPage() async throws {
        _ = try await open("pdf-book.pdf")
        let spread = try #require(await view.go(toPage: 7))
        #expect(spread.page == 6)
        let reopened = try await open("pdf-book.pdf", at: spread.cfi)
        #expect(reopened.page == 6)
        #expect(try await sheetsShown() == [6, 7])
    }

    @Test func aPlaceOutsideTheBookStartsAtTheBeginning() async throws {
        let location = try await open("pdf-book.pdf", at: "epubcfi(/6/400)")
        #expect(location.page == 1)
    }

    // MARK: Go to Page, contents and links

    @Test func goToPageReachesAnyPage() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        #expect(await view.go(toPage: 7)?.page == 7)
        #expect(await view.go(toPage: 12)?.isAtEnd == true)
        #expect(await view.go(toPage: 3)?.pageLabel == "iii")
    }

    @Test func pageLabelsAreThePDFs() async throws {
        _ = try await open("pdf-book.pdf")
        #expect(await view.pageLabels() == ["i", "ii", "iii", "iv", "1", "2", "3", "4", "5", "6", "7", "8"])
        _ = try await open("pdf-short.pdf")
        #expect(await view.pageLabels() == nil)
        #expect(view.currentLocation?.pageLabel == nil)
    }

    @Test func pageNumberShowsTheLabel() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = await view.go(toPage: 6)
        #expect(await view.pageLabel()?.text == "2")
    }

    @Test func contentsHaveLevelsAndPages() async throws {
        _ = try await open("pdf-book.pdf")
        let toc = await view.toc()
        #expect(toc.map(\.title) == ["Front Matter", "Part One", "Chapter 1", "Section 1.1", "Chapter 2"])
        #expect(toc.map(\.level) == [0, 0, 1, 2, 1])
        #expect(toc.map(\.fraction) == [0, 4, 4, 5, 8].map { Double($0) / 12 })
    }

    @Test func contentsJump() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        let toc = await view.toc()
        let chapterTwo = try #require(toc.first { $0.title == "Chapter 2" })
        guard case .went(let location) = await view.go(toHref: chapterTwo.href) else {
            Issue.record("The contents entry led nowhere")
            return
        }
        #expect(location?.page == 9)
        #expect(location?.chapterTitle == "Chapter 2")
    }

    /// Clicks the link on sheet 2 whose text is `text`, as the reader would.
    private func clickLink(_ index: Int) async throws {
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const { doc } = fxl.getContents().find(content => content.index === 1)
            const link = doc.querySelectorAll('.annotationLayer a')[index]
            link.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))
            return true
            """, arguments: ["index": index], as: Bool.self)
    }

    private func pageAfterLink(_ index: Int) async throws -> Int? {
        var landed = false
        view.addLinkListener { if $0 { landed = true } }
        try await clickLink(index)
        for _ in 0..<100 where !landed { try await Task.sleep(for: .milliseconds(30)) }
        return landed ? view.currentLocation?.page : nil
    }

    @Test func aLinkToAPageGoesThere() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = await view.go(toPage: 2)
        #expect(try await pageAfterLink(0) == 7)
    }

    @Test func aLinkToANamedPlaceGoesThere() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = await view.go(toPage: 2)
        #expect(try await pageAfterLink(1) == 9)
    }

    @Test func aWebLinkIsNotFollowed() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = await view.go(toPage: 2)
        let href = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            return fxl.getContents()[0].doc.querySelectorAll('.annotationLayer a')[2]?.getAttribute('href')
            """, as: String.self)
        #expect(href == "https://example.com/harbour")
        #expect(try await pageAfterLink(2) == nil)
        #expect(view.currentLocation?.page == 2)
        await view.settle()
        let location = try await view.call("return document.location.href", as: String.self)
        #expect(location?.hasPrefix("readme-book://") == true)
    }

    // MARK: The marker

    @Test func theMarkerIsOnItsPage() async throws {
        _ = try await open("pdf-book.pdf")
        let fifth = try #require(await view.go(toPage: 5))
        #expect(fifth.page == 4)
        // Page 5's place, which the reader marked from a spread of one page.
        #expect(await view.setMarker("epubcfi(/6/10)") == "epubcfi(/6/10)")
        #expect(await view.go(toPage: 2)?.isMarked == false)
        #expect(await view.go(toPage: 5)?.isMarked == true)
        #expect(await view.next()?.isMarked == false)
        #expect(await view.go(toPage: 4)?.isMarked == true)
    }

    // MARK: Drawing

    /// How many times the text layer of the page on show holds "Line 1 of sheet `sheet`.", and how
    /// many spans it has.
    private func textLayerCounts(sheet: Int) async throws -> [Int] {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const layer = fxl.getContents()[0].doc.querySelector('.textLayer')
            const text = layer.textContent
            const line = `Line 1 of sheet ${sheet}.`
            return [text.split(line).length - 1, layer.querySelectorAll('span').length]
            """, arguments: ["sheet": sheet], as: [Int].self) ?? []
    }

    private func zoom(_ value: String) async throws {
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            fxl.setAttribute('zoom', value)
            await fxl.rendered
            return true
            """, arguments: ["value": value], as: Bool.self)
    }

    @Test func zoomResizeZoomDrawsTheTextOnce() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        let before = try await textLayerCounts(sheet: 1)
        #expect(before.first == 1)
        #expect((before.last ?? 0) > 0)
        try await zoom("2")
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 700)
        _ = try await view.call("return await document.querySelector('foliate-view').renderer.render()", as: Bool.self)
        try await zoom("1.5")
        try await zoom("fit-page")
        #expect(try await textLayerCounts(sheet: 1) == before)
    }

    // MARK: Zoom (Phase 4.2)

    private struct Zoom: Decodable, Equatable {
        var factor: Double
        var pans: Bool
    }

    private func setZoom(_ value: Any) async throws -> Zoom? {
        try await view.call("return await readmeBridge.setZoom(value)", arguments: ["value": value], as: Zoom.self)
    }

    /// Where the page on show sits in the renderer, and how far it scrolls, after scrolling it to
    /// `x`, `y` (`"end"` for as far as it goes).
    private struct Pan: Decodable {
        var left, top, right, bottom, width, height: Double
        var hostLeft, hostTop, hostRight, hostBottom: Double
        var scrollWidth, scrollHeight, clientWidth, clientHeight, scrollTop: Double
    }

    private func pan(x: String = "0", y: String = "0") async throws -> Pan? {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            // "keep" leaves it scrolled as it is.
            const to = (value, now, most) => value === 'keep' ? now : value === 'end' ? most : Number(value)
            fxl.scrollLeft = to(x, fxl.scrollLeft, fxl.scrollWidth)
            fxl.scrollTop = to(y, fxl.scrollTop, fxl.scrollHeight)
            const page = fxl.getContents()[0].doc.defaultView.frameElement.getBoundingClientRect()
            const host = fxl.getBoundingClientRect()
            return {
                left: page.left, top: page.top, right: page.right, bottom: page.bottom,
                width: page.width, height: page.height,
                hostLeft: host.left, hostTop: host.top, hostRight: host.right, hostBottom: host.bottom,
                scrollWidth: fxl.scrollWidth, scrollHeight: fxl.scrollHeight,
                clientWidth: fxl.clientWidth, clientHeight: fxl.clientHeight, scrollTop: fxl.scrollTop,
            }
            """, arguments: ["x": x, "y": y], as: Pan.self)
    }

    @Test func zoomStepsFromFitToFourTimesAndBack() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        var factors: [Double] = []
        for _ in 0..<7 { factors.append(try #require(try await setZoom("in")).factor) }
        #expect(factors.map { ($0 * 100).rounded() } == [125, 150, 200, 250, 300, 400, 400])
        factors = []
        for _ in 0..<7 { factors.append(try #require(try await setZoom("out")).factor) }
        #expect(factors.map { ($0 * 100).rounded() } == [300, 250, 200, 150, 125, 100, 100])
        #expect(try await setZoom("out")?.pans == false)
        _ = try await setZoom(3)
        #expect(try await setZoom("fit-page") == Zoom(factor: 1, pans: false))
    }

    @Test func aZoomedPagePansToEachEdge() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        let fit = try #require(try await pan())
        #expect(try await setZoom(2) == Zoom(factor: 2, pans: true))
        let start = try #require(try await pan())
        #expect(abs(start.width - 2 * fit.width) < 1)
        // Its top left corner is in view, not cut off by centring it.
        #expect(abs(start.left - start.hostLeft) < 1)
        #expect(abs(start.top - start.hostTop) < 1)
        let end = try #require(try await pan(x: "end", y: "end"))
        #expect(abs(end.right - end.hostRight) < 1)
        #expect(abs(end.bottom - end.hostBottom) < 1)
        // Back at fit, it's centred again, with nothing to scroll.
        _ = try await setZoom("fit-page")
        let back = try #require(try await pan())
        #expect(abs(back.width - fit.width) < 1)
        #expect(abs(back.left - fit.left) < 1)
        #expect(back.scrollWidth <= back.clientWidth && back.scrollHeight <= back.clientHeight)
    }

    @Test func fitWidthFillsTheWidthAndPansDown() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        let zoom = try #require(try await setZoom("fit-width"))
        // A portrait page in a landscape window: as wide as the view, so taller than it.
        #expect(zoom.factor > 1)
        #expect(zoom.pans)
        let shown = try #require(try await pan())
        #expect(abs(shown.width - shown.clientWidth) < 1)
        #expect(shown.scrollHeight > shown.clientHeight)
    }

    /// Fit width on a page much narrower than the view is past 400%. Zoom In never makes it smaller.
    @Test func zoomInPastFourTimesStaysPut() async throws {
        view.frame = NSRect(x: 0, y: 0, width: 3000, height: 700)
        window.setContentSize(view.frame.size)
        _ = try await open("pdf-book.pdf", columns: 1)
        let wide = try #require(try await setZoom("fit-width"))
        #expect(wide.factor > 4)
        let after = try #require(try await setZoom("in"))
        #expect(abs(after.factor - wide.factor) < 0.01)
        #expect(try await setZoom("out")?.factor == 4)
    }

    @Test func turningWhileZoomedKeepsTheZoomAndThePlaceOnThePage() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = try await setZoom(2)
        let before = try #require(try await pan(y: "200"))
        #expect(before.scrollTop > 0)
        let location = await view.next()
        #expect(location?.page == 2)
        let after = try #require(try await pan(x: "keep", y: "keep"))
        #expect(abs(after.width - before.width) < 1)
        #expect(after.scrollTop == before.scrollTop)
        #expect(try await sheetsShown() == [2])
    }

    /// The spine's shadow each page on show draws on its own edge: whether it shows, which edge it's
    /// on, and the colour it's drawn in.
    private struct Crease: Decodable {
        var shown: Bool
        var edge: String
        var color: String
    }

    private func creases() async throws -> [Crease] {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            return fxl.getContents().map(({ doc }) => {
                const holder = doc.defaultView.frameElement.parentElement
                const crease = holder.querySelector('[part=crease]')
                if (!crease) return { shown: false, edge: 'none', color: '' }
                const box = crease.getBoundingClientRect(), page = holder.getBoundingClientRect()
                const style = getComputedStyle(crease)
                return {
                    shown: style.display !== 'none' && box.width > 0,
                    edge: Math.abs(box.left - page.left) < 1 ? 'left' : Math.abs(box.right - page.right) < 1 ? 'right' : 'middle',
                    color: style.getPropertyValue('--readme-spine').trim(),
                }
            })
            """, as: [Crease].self) ?? []
    }

    /// The app's spine shadow stays put while zoomed pages pan, so it's hidden then, and the pages
    /// draw it on their own inner edges, where it pans with them.
    @Test func zoomedSpreadsDrawTheSpineOnTheirInnerEdges() async throws {
        _ = try await open("pdf-book.pdf")
        _ = await view.next()
        #expect(try await sheetsShown() == [2, 3])
        #expect(try await creases().map(\.shown) == [false, false])
        _ = try await setZoom("fit-width")
        let wide = try await creases()
        #expect(wide.map(\.shown) == [true, true])
        #expect(wide.map(\.edge) == ["right", "left"])
        _ = try await setZoom(2)
        #expect(try await creases().map(\.shown) == [true, true])
        _ = try await setZoom("fit-page")
        #expect(try await creases().map(\.shown) == [false, false])
    }

    /// A zoomed turn is hinged at the fold, so the app asks where it falls in the view and how much
    /// of the view the two pages cover. Nothing when the fold isn't on show.
    @Test func aZoomedSpreadSaysWhereItsFoldIs() async throws {
        _ = try await open("pdf-book.pdf")
        _ = await view.next()
        #expect(try await view.spreadOnShow() == nil)
        _ = try await setZoom("fit-width")
        let spread = try #require(try await view.spreadOnShow())
        #expect(spread.isFoldOnShow)
        #expect(abs(spread.fold - view.bounds.width / 2) < 2)
        #expect(spread.frame.minX < 2 && spread.frame.maxX > view.bounds.width - 2)
        #expect(spread.frame.minY >= 0 && spread.frame.maxY <= view.bounds.height)
        #expect(spread.frame.height > view.bounds.height / 2)
        // Panned right until the fold has gone off the left of the view.
        _ = try await setZoom(4)
        _ = try await pan(x: "end")
        let panned = try #require(try await view.spreadOnShow())
        #expect(!panned.isFoldOnShow)
        #expect(panned.fold < 0)
    }

    /// Panned over zoomed pages, a turn keeps the reader where they were on them, across and down, so
    /// the new spread lies just where the one the page turned over did.
    @Test func aZoomedTurnKeepsThePan() async throws {
        _ = try await open("pdf-book.pdf")
        _ = await view.next()
        _ = try await setZoom(2)
        struct Scroll: Decodable { var left, top: Double }
        let read = """
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            return { left: fxl.scrollLeft, top: fxl.scrollTop }
            """
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            fxl.scrollLeft = 300
            fxl.scrollTop = 200
            return true
            """, as: Bool.self)
        let before = try #require(try await view.call(read, as: Scroll.self))
        #expect(before.left == 300)
        _ = await view.next()
        let after = try #require(try await view.call(read, as: Scroll.self))
        #expect(after.left == 300)
        #expect(after.top == 200)
    }

    /// A pinch zooms about the point between the fingers: the spot of the page there is found before
    /// the zoom and put back under it after, whatever the zoom and the pan were.
    @Test(arguments: [(1.0, 2.5), (2.0, 3.0), (3.0, 1.5)])
    func aSpotOnThePageCanBeKeptWhereItWasThroughAZoom(from: Double, to: Double) async throws {
        _ = try await open("pdf-book.pdf")
        _ = await view.next()
        _ = try await setZoom(from)
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            fxl.scrollLeft = 900
            fxl.scrollTop = 600
            return true
            """, as: Bool.self)
        // Panned well in, so zooming out about it doesn't need the pages past their edges.
        let point = CGPoint(x: 420, y: 260)
        let spot = try #require(try await view.spot(at: point))
        #expect(spot.x > 0 && spot.x < 1 && spot.y > 0 && spot.y < 1)
        _ = try await setZoom(to)
        try await view.show(spot, at: point)
        let landed = try #require(try await view.spot(at: point))
        // Within a point of the page, at the zoom it's drawn at.
        #expect(abs(landed.x - spot.x) < 0.002)
        #expect(abs(landed.y - spot.y) < 0.002)
    }

    @Test func onePageAtATimeHasNoFoldToTurnOn() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = try await setZoom("fit-width")
        #expect(try await view.spreadOnShow() == nil)
    }

    @Test func onePageAtATimeHasNoSpine() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = try await setZoom("fit-width")
        #expect(try await creases().map(\.shown) == [false])
    }

    @Test(arguments: [Theme.paper, .sepia, .night])
    func theSpineOnZoomedPagesIsTheThemes(theme: Theme) async throws {
        _ = try await open("pdf-book.pdf", theme: theme)
        _ = await view.next()
        _ = try await setZoom("fit-width")
        let spine = ReadingCSS.colors(theme).spine.usingColorSpace(.sRGB)!
        let expected = [spine.redComponent, spine.greenComponent, spine.blueComponent].map { Double(($0 * 255).rounded()) }
            + [Double(spine.alphaComponent)]
        for crease in try await creases() {
            let parts = crease.color.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
            #expect(parts.count == 4)
            #expect(zip(parts, expected).allSatisfy { abs($0 - $1) < 0.01 }, "\(crease.color) for \(theme)")
        }
    }

    // MARK: Themes and the drawing's size (Phase 4.3)

    /// The filters on the page on show, on the box holding it, and on its highlights' layer, and the
    /// page number's colour.
    private struct Filters: Decodable {
        var page, holder, highlights, pageNumber: String
    }

    private func filters() async throws -> Filters? {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [{ doc, overlayer }] = fxl.getContents()
            const frame = doc.defaultView.frameElement
            return {
                page: getComputedStyle(frame).filter,
                holder: getComputedStyle(frame.parentElement).filter,
                highlights: overlayer ? getComputedStyle(overlayer.element).filter : 'no overlayer',
                pageNumber: readmeBridge.pageLabel()?.color ?? '',
            }
            """, as: Filters.self)
    }

    /// The red, green and blue of a CSS colour such as `rgb(1, 2, 3)`, out of 255.
    private func channels(_ color: String) -> [Double] {
        color.split(whereSeparator: { !"0123456789.".contains($0) }).prefix(3).compactMap { Double($0) }
    }

    @Test func nightInvertsThePageButNotItsHighlightsOrNumber() async throws {
        _ = try await open("pdf-book.pdf", columns: 1, theme: .night)
        let night = try #require(try await filters())
        #expect(night.page.contains("invert(0.92)"))
        #expect(night.page.contains("hue-rotate(180deg)"))
        #expect(night.holder == "none")
        #expect(night.highlights == "none")
        // The number sits outside the filter, so it's drawn light on the dark page itself.
        #expect(channels(night.pageNumber).allSatisfy { $0 > 180 })

        await view.applyStyles(css: "", columns: 1, theme: .sepia)
        let sepia = try #require(try await filters())
        #expect(sepia.page.contains("sepia("))
        #expect(sepia.highlights == "none")
        #expect(channels(sepia.pageNumber).allSatisfy { $0 < 80 })

        await view.applyStyles(css: "", columns: 1, theme: .paper)
        #expect(try await filters()?.page == "none")
    }

    /// The page's canvas, as drawn: its pixels, and its width on screen beside the page's.
    private struct Drawing: Decodable {
        var pixels, canvasWidth, shownWidth, pageWidth, devicePixelRatio: Double
        var topBandRed: Double
        var text: String
    }

    private func drawing() async throws -> Drawing? {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [{ doc }] = fxl.getContents()
            const canvas = doc.querySelector('#canvas canvas')
            const frame = doc.defaultView.frameElement
            // A pixel near the middle of the top edge: the poster's dark band, white on a plain page.
            const [topBandRed] = canvas.getContext('2d').getImageData(canvas.width / 2, 4, 1, 1).data
            return {
                pixels: canvas.width * canvas.height, canvasWidth: canvas.width,
                shownWidth: canvas.getBoundingClientRect().width, pageWidth: frame.getBoundingClientRect().width,
                devicePixelRatio, topBandRed, text: doc.querySelector('.textLayer').textContent,
            }
            """, as: Drawing.self)
    }

    @Test func aZoomedPageIsDrawnAtMostTwiceTheScreenAndSixteenMegapixels() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        _ = try await setZoom(4)
        let page = try #require(try await drawing())
        #expect(page.pixels <= 16_800_000)
        #expect(page.canvasWidth <= (page.pageWidth * min(page.devicePixelRatio, 2)).rounded(.up) + 1)
        // Fewer pixels, but the same size on screen, and its text still over it.
        #expect(abs(page.shownWidth - page.pageWidth) < 1)
        #expect(page.text.contains("Line 1 of sheet 1."))
    }

    @Test func aPosterRendersWholeAtAnyZoom() async throws {
        let location = try await open("pdf-poster.pdf", columns: 1)
        #expect(location.pageCount == 1)
        for zoom in [1.0, 4.0] {
            _ = try await setZoom(zoom)
            let poster = try #require(try await drawing())
            #expect(poster.pixels <= 16_800_000)
            #expect(abs(poster.shownWidth - poster.pageWidth) < 1)
            #expect(poster.topBandRed < 120)
            #expect(poster.text.contains("Poster top left"))
            #expect(poster.text.contains("Poster bottom right"))
        }
    }

    @Test func noMoreThanTwelvePagesAreKept() async throws {
        _ = try await open("pdf-book.pdf", columns: 1)
        for _ in 0..<11 { _ = await view.next() }
        let kept = try await view.call(
            "return document.querySelector('foliate-view').book.cachedPages()", as: [Int].self) ?? []
        #expect(kept.count <= 12)
        #expect(kept.contains(11))
    }

    /// A page whose part of the file can't be read (the file moved away, say) shows as a page that
    /// couldn't be displayed, rather than leaving the reader waiting for it for good.
    @Test func aPageThatCantBeReadShowsAsSuch() async throws {
        _ = try await open("pdf-short.pdf")
        let result = try await view.call("""
            const { makePDF } = await import('./foliate/pdf.js')
            // Three pages, each under a page tree node of its own, so opening reads the first and
            // last but never the second, which lies far from both. The fixtures are small enough
            // that PDF.js reads all of them as they open.
            let text = '%PDF-1.7\\n'
            const offsets = []
            const add = (n, body) => { offsets[n] = text.length; text += `${n} 0 obj\\n${body}\\nendobj\\n` }
            const page = parent => `<< /Type /Page /Parent ${parent} 0 R /MediaBox [0 0 612 792] /Contents 9 0 R >>`
            add(1, '<< /Type /Catalog /Pages 2 0 R >>')
            add(2, '<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>')
            for (const n of [3, 4, 5]) add(n, `<< /Type /Pages /Parent 2 0 R /Kids [${n + 3} 0 R] /Count 1 >>`)
            add(9, '<< /Length 0 >>\\nstream\\n\\nendstream')
            add(6, page(3))
            text += `%${'x'.repeat(40000)}\\n`
            add(7, page(4))
            text += `%${'x'.repeat(40000)}\\n`
            add(8, page(5))
            const xref = text.length
            text += 'xref\\n0 10\\n0000000000 65535 f \\n'
                + offsets.slice(1).map(offset => `${String(offset).padStart(10, '0')} 00000 n \\n`).join('')
                + `trailer\\n<< /Size 10 /Root 1 0 R >>\\nstartxref\\n${xref}\\n%%EOF\\n`
            const blob = new Blob([text])
            let failing = false, failed = 0
            const file = {
                size: blob.size,
                slice: (from, to) => ({ arrayBuffer: () => {
                    if (!failing) return blob.slice(from, to).arrayBuffer()
                    failed++
                    return Promise.reject(new Error('The file is gone'))
                } }),
            }
            const book = await makePDF(file, { rangeChunkSize: 1024, pageMs: 500 })
            const pages = book.sections.length
            failing = true
            const { src } = await book.sections[1].load()
            const shown = await (await fetch(src)).text()
            book.destroy()
            return { pages, failed, shownAsSuch: shown.includes('could not be displayed') ? 1 : 0 }
            """, as: [String: Int].self)
        #expect(result?["pages"] == 3)
        #expect((result?["failed"] ?? 0) > 0)
        #expect(result?["shownAsSuch"] == 1)
    }

    // MARK: The rest of the PDF set (Phase 6.1)

    /// What each page on show is: its text, its frame's width over its height, and whether it says
    /// it couldn't be displayed.
    private struct Shown: Decodable, Equatable {
        var text: String
        var aspect: Double
        var error: Bool
    }

    private func shown() async throws -> [Shown] {
        try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            return fxl.getContents().map(({ doc }) => {
                const { width, height } = doc.defaultView.frameElement.getBoundingClientRect()
                return {
                    text: doc.querySelector('.textLayer')?.textContent ?? '',
                    aspect: width / height,
                    error: !!doc.querySelector('.readme-page-error'),
                }
            })
            """, as: [Shown].self) ?? []
    }

    /// `/Rotate 90` turns a portrait page into a landscape one on screen, its words running across.
    @Test func aRotatedPageIsShownUpright() async throws {
        _ = try await open("pdf-rotated.pdf", columns: 1)
        let aspect = try #require(await view.info()?.pageAspect)
        #expect(abs(aspect - 792.0 / 612.0) < 0.001)
        let page = try #require(try await shown().first)
        #expect(abs(page.aspect - 792.0 / 612.0) < 0.01)
        #expect(page.text.contains("Sheet 1, turned upright"))
        // The long line is laid out across the page, as it's read, not up it.
        let line = try await view.call("""
            const [{ doc }] = document.querySelector('foliate-view').renderer.getContents()
            const span = [...doc.querySelectorAll('.textLayer span')].find(span => span.textContent.startsWith('The tide'))
            const { width, height } = span.getBoundingClientRect()
            const layer = doc.querySelector('.textLayer').getBoundingClientRect()
            return [width, height, layer.width / layer.height]
            """, as: [Double].self) ?? []
        #expect(line.count == 3 && line[0] > 5 * line[1])
        // And the layer of words lies over the page as drawn, landscape too.
        #expect(line.count == 3 && abs(line[2] - 792.0 / 612.0) < 0.01)
        // The link over the title is turned with it: its middle is on the title's words.
        let linkOnTitle = try await view.call("""
            const [{ doc }] = document.querySelector('foliate-view').renderer.getContents()
            const link = doc.querySelector('.annotationLayer a').getBoundingClientRect()
            const title = [...doc.querySelectorAll('.textLayer span')].find(span => span.textContent.startsWith('Sheet 1')).getBoundingClientRect()
            const x = link.left + link.width / 2, y = link.top + link.height / 2
            return link.width > link.height && title.left <= x && x <= title.right && title.top <= y && y <= title.bottom
            """, as: Bool.self)
        #expect(linkOnTitle == true)
    }

    /// Portrait, landscape and a double-width page: each keeps its own shape in the spreads, and
    /// every page is shown once, in order.
    @Test func pagesOfDifferentSizesKeepTheirShapes() async throws {
        _ = try await open("pdf-mixed-sizes.pdf")
        var pages: [Shown] = []
        repeat {
            pages += try await shown()
        } while await view.next() != nil
        let sheets = pages.compactMap { $0.text.firstMatch(of: /Sheet (\d+),/).flatMap { Int($0.1) } }
        #expect(sheets == [1, 2, 3, 4, 5, 6])
        let aspects = pages.map(\.aspect)
        let expected = [612.0 / 792, 612.0 / 792, 792.0 / 612, 1224.0 / 792, 612.0 / 792, 612.0 / 792]
        #expect(aspects.count == expected.count)
        for (shown, wanted) in zip(aspects, expected) { #expect(abs(shown - wanted) < 0.01) }
    }

    /// A form's fields show as filled in, drawn on the page, with nothing on it to type into.
    @Test func aFormIsShownButNotEditable() async throws {
        _ = try await open("pdf-forms.pdf", columns: 1)
        struct Form: Decodable { var inputs: Int; var tickRed: Double; var darkestInName: Double }
        let form = try #require(try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [{ doc }] = fxl.getContents()
            const canvas = doc.querySelector('#canvas canvas')
            const scale = canvas.width / 612
            const context = canvas.getContext('2d')
            // The ticked box is filled from (75, 523) to (89, 537), and the name is written from
            // x 76 along the line at y 568, in the page's points from its bottom left.
            const at = (x, y) => context.getImageData(Math.round(x * scale), Math.round((792 - y) * scale), 1, 1).data
            const name = context.getImageData(Math.round(76 * scale), Math.round((792 - 584) * scale),
                Math.round(100 * scale), Math.round(18 * scale)).data
            let darkestInName = 255
            for (let i = 0; i < name.length; i += 4) darkestInName = Math.min(darkestInName, name[i])
            return {
                inputs: doc.querySelectorAll('input, textarea, select, [contenteditable]').length,
                tickRed: at(82, 530)[0], darkestInName,
            }
            """, as: Form.self))
        #expect(form.inputs == 0)
        #expect(form.tickRed < 80)
        #expect(form.darkestInName < 80)
    }

    /// A page with a Next Page button (a named action, as LaTeX beamer puts on every slide) is drawn
    /// as usual, its words and links with it; the button does nothing.
    @Test func aPageWithANamedActionIsDrawn() async throws {
        _ = try await open("pdf-actions.pdf", columns: 1)
        let page = try #require(try await shown().first)
        #expect(!page.error)
        #expect(page.text.contains("Page 1."))
        let links = try await view.call("""
            const [{ doc }] = document.querySelector('foliate-view').renderer.getContents()
            return doc.querySelectorAll('.annotationLayer a').length
            """, as: Int.self)
        #expect(links == 3)
    }

    /// A link and a contents entry that give their page by its number, not its page object, lead
    /// there, as PDF.js's own viewer takes them.
    @Test func aDestinationByPageNumberLeadsThere() async throws {
        _ = try await open("pdf-actions.pdf", columns: 1)
        let toc = await view.toc()
        #expect(toc.map(\.title) == ["Third Sheet"])
        #expect(toc.first?.fraction == 2.0 / 3.0)
        guard case .went(let location) = await view.go(toHref: try #require(toc.first).href) else {
            Issue.record("The contents entry led nowhere")
            return
        }
        #expect(location?.page == 3)
        _ = await view.goToStart()
        var landed = false
        view.addLinkListener { if $0 { landed = true } }
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [{ doc }] = fxl.getContents()
            doc.querySelectorAll('.annotationLayer a')[1].dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))
            return true
            """, as: Bool.self)
        for _ in 0..<100 where !landed { try await Task.sleep(for: .milliseconds(30)) }
        #expect(landed)
        #expect(view.currentLocation?.page == 3)
    }

    /// A page that isn't there says so in its place, and is still the end of the book; the pages
    /// before it read as usual.
    @Test func aLostPageSaysItCouldNotBeDisplayed() async throws {
        let location = try await open("pdf-lost-page.pdf", columns: 1)
        #expect(location.pageCount == 4)
        #expect(try await shown().map(\.error) == [false])
        let third = try #require(await view.go(toPage: 3))
        #expect(third.page == 3)
        #expect(try await shown().first?.text.contains("Page 3.") == true)
        let end = try #require(await view.next())
        #expect(end.page == 4)
        #expect(end.isAtEnd)
        #expect(try await shown().map(\.error) == [true])
    }

    @Test func settlingAHiddenPDFFinishes() async throws {
        _ = try await open("pdf-book.pdf")
        _ = await view.next()
        await view.settle()
        #expect(try await sheetsShown() == [2, 3])
    }

    /// The curl photographs the offscreen view once it has settled, so settling waits for the pages
    /// on show to be drawn, their canvas and their text, however long that takes (Phase 4.1).
    @Test func settlingWaitsForThePagesToBeDrawn() async throws {
        _ = try await open("pdf-book.pdf")
        // Sheets 2 and 3 take 400 ms to draw, longer than any move or settle waits by itself.
        _ = try await view.call("""
            const book = document.querySelector('foliate-view').book
            for (const index of [1, 2]) {
                const page = await book.sections[index].load()
                const draw = page.onZoom
                page.onZoom = async options => {
                    await new Promise(resolve => setTimeout(resolve, 400))
                    return draw(options)
                }
            }
            return true
            """, as: Bool.self)
        _ = await view.next()
        await view.settle()
        let drawn = try await view.call("""
            return document.querySelector('foliate-view').renderer.getContents().map(({ doc }) =>
                !!doc.querySelector('#canvas canvas')
                    && doc.querySelector('.textLayer').textContent.includes('Line 1 of sheet'))
            """, as: [Bool].self)
        #expect(drawn == [true, true])
    }
}
