import AppKit
import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// A PDF in the reading window (Phase 3 of the PDF plan): laid out by its pages' shape, turned,
/// gone to by its printed page labels, and finished at its last spread.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct PDFWindowTests {
    private func reader(width: CGFloat = 1400, height: CGFloat = 900) -> ReaderWindowController {
        let reader = ReaderWindowController()
        reader.window?.setContentSize(NSSize(width: width, height: height))
        return reader
    }

    @Test func aLandscapeWindowShowsTwoPagesAndAPortraitOneOne() async throws {
        let wide = reader()
        defer { wide.window?.close() }
        await wide.open(try fixture("pdf-book.pdf"), at: nil)
        await wide.settled()
        #expect(wide.layoutColumns == 2)
        #expect(wide.capabilities.zoom)
        #expect(!wide.capabilities.textSettings)

        let tall = reader(width: 800, height: 1000)
        defer { tall.window?.close() }
        await tall.open(try fixture("pdf-book.pdf"), at: nil)
        await tall.settled()
        #expect(tall.layoutColumns == 1)
    }

    @Test func turningGoesASpreadAtATime() async throws {
        let reader = reader()
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        #expect(reader.location?.page == 1)
        #expect(try await turn(reader, .forward) == 2)
        #expect(try await turn(reader, .forward) == 4)
        #expect(try await turn(reader, .backward) == 2)
    }

    /// Turns once and answers the page landed on, once the turn has.
    private func turn(_ reader: ReaderWindowController, _ direction: TurnDirection) async throws -> Int? {
        let before = reader.location?.page
        reader.turn(direction)
        for _ in 0..<150 where reader.location?.page == before {
            try await Task.sleep(for: .milliseconds(20))
        }
        await reader.placesKept()
        return reader.location?.page
    }

    @Test func goToPageTakesPrintedLabels() async throws {
        let reader = reader(width: 800, height: 1000)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        #expect(reader.goToPage(typed: "iii"))
        await reader.settled()
        #expect(reader.location?.page == 3)
        #expect(reader.goToPage(typed: "7"))
        await reader.settled()
        #expect(reader.location?.page == 11)
        #expect(!reader.goToPage(typed: "xv"))
    }

    @Test func goToEndFinishesTheBook() async throws {
        let reader = reader()
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-short.pdf"), at: nil)
        await reader.settled()
        reader.perform(.goToEnd)
        await reader.settled()
        #expect(reader.location?.isAtEnd == true)
        #expect(reader.location?.page == 10)
    }

    // MARK: Zoom (Phase 4.2)

    /// ⌘+ and ⌘− zoom a PDF a step at a time, ⌘0 goes back to fit, and fit width is there too.
    @Test func textSizeCommandsZoomAPDF() async throws {
        let reader = reader(width: 800, height: 1000)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        let fontSize = reader.settings.fontSize
        #expect(reader.zoom == .fit)
        let fit = reader.bookFrameRect
        reader.perform(.biggerText)
        await reader.placesKept()
        #expect(reader.zoom.factor == 1.25)
        #expect(reader.zoom.pans)
        // Zoomed, the page has the desk to pan in, not just its own shape.
        #expect(reader.bookFrameRect.width > fit.width)
        #expect(reader.bookFrameRect.height == fit.height)
        reader.perform(.biggerText)
        await reader.placesKept()
        #expect(reader.zoom.factor == 1.5)
        reader.perform(.smallerText)
        await reader.placesKept()
        #expect(reader.zoom.factor == 1.25)
        // The text size is a reflowable book's, and stays as it was.
        #expect(reader.settings.fontSize == fontSize)
        reader.perform(.fitPage)
        await reader.placesKept()
        #expect(reader.zoom == .fit)
        #expect(reader.bookFrameRect == fit)
        reader.perform(.fitWidth)
        await reader.placesKept()
        #expect(reader.zoom.factor > 1)
        #expect(reader.zoom.pans)
    }

    /// Zoomed, the pages draw their own fold, which pans with them, so the app's spine goes: even in
    /// a window the spread already fills the width of, where zooming leaves the book's frame as it was.
    @Test func zoomingHidesTheSpineWhenTheFrameStaysPut() async throws {
        let reader = reader(width: 1000, height: 900)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        #expect(reader.layoutColumns == 2)
        #expect(reader.isSpineShown)
        let fit = reader.bookFrameRect
        reader.perform(.biggerText)
        await reader.placesKept()
        #expect(reader.zoom.pans)
        #expect(reader.bookFrameRect == fit)
        #expect(!reader.isSpineShown)
        reader.perform(.fitPage)
        await reader.placesKept()
        #expect(reader.zoom == .fit)
        #expect(reader.isSpineShown)
    }

    /// Past fit, a press turns the view as one sheet, a swipe pans rather than turns, and the next
    /// book opens at fit again.
    @Test func aZoomedPDFTurnsAsOneSheetAndPans() async throws {
        let reader = reader(width: 800, height: 1000)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        #expect(!reader.turnsAsOneSheet)
        #expect(reader.scrollRoute(isOurWindow: true, hasSheet: false, contents: .closed) == .desk)
        reader.perform(.biggerText)
        await reader.placesKept()
        #expect(reader.turnsAsOneSheet)
        #expect(reader.scrollRoute(isOurWindow: true, hasSheet: false, contents: .closed) == .passOn)
        #expect(try await turn(reader, .forward) == 2)
        #expect(reader.zoom.factor == 1.25)

        await reader.open(try fixture("pdf-short.pdf"), at: nil)
        await reader.settled()
        #expect(reader.zoom == .fit)
        #expect(!reader.turnsAsOneSheet)
    }

    // MARK: Pinch

    /// The point of the book under `point` on the desk, in points from the book's top left.
    private func bookPoint(_ reader: ReaderWindowController, _ point: CGPoint) -> CGPoint {
        let frame = reader.bookFrameRect
        return CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
    }

    /// Pinches on the desk at `point`, the fingers spreading by each of `steps` in turn, and waits
    /// for the zoom the pinch ends on.
    private func pinch(_ reader: ReaderWindowController, at point: CGPoint, _ steps: [CGFloat]) async -> Bool {
        guard reader.pinch(.began, magnification: 0, at: point) else { return false }
        for step in steps { _ = reader.pinch(.changed, magnification: step, at: point) }
        _ = reader.pinch(.ended, magnification: 0, at: point)
        await reader.placesKept()
        return true
    }

    /// A pinch zooms a PDF to wherever the fingers stop, not a step, about the point between them:
    /// the spot of the page there is still under it once the page is drawn at the new size.
    @Test func pinchingZoomsAboutTheFingers() async throws {
        let reader = reader(width: 1000, height: 900)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        let book = try #require(reader.book)
        let fit = reader.bookFrameRect
        let point = CGPoint(x: fit.minX + fit.width * 0.3, y: fit.minY + fit.height * 0.6)
        let spot = try #require(try await book.spot(at: bookPoint(reader, point)))
        #expect(await pinch(reader, at: point, [0.5, 0.2]))
        #expect(abs(reader.zoom.factor - 1.8) < 0.01)
        #expect(reader.zoom.pans)
        #expect(!reader.isSpineShown)
        let landed = try #require(try await book.spot(at: bookPoint(reader, point)))
        #expect(abs(landed.x - spot.x) < 0.01)
        #expect(abs(landed.y - spot.y) < 0.01)
        #expect(!reader.isPinchCoverShown)
    }

    /// Pinched in, a page stops at fit; spread out, at 400%.
    @Test func aPinchStopsAtFitAndAt400Percent() async throws {
        let reader = reader(width: 1000, height: 900)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        let middle = CGPoint(x: reader.bookFrameRect.midX, y: reader.bookFrameRect.midY)
        #expect(await pinch(reader, at: middle, [1, 1, 1]))
        #expect(abs(reader.zoom.factor - 4) < 0.01)
        #expect(await pinch(reader, at: middle, [-0.5, -0.5, -0.5]))
        #expect(reader.zoom == .fit)
        #expect(reader.isSpineShown)
        #expect(!reader.isPinchCoverShown)
    }

    /// A book of flowing text has no zoom, so a pinch is left to the web view, which ignores it.
    @Test func aPinchLeavesAReflowableBookAlone() async throws {
        let reader = reader()
        defer { reader.window?.close() }
        await reader.open(try fixture("long.epub"), at: nil)
        await reader.settled()
        let middle = CGPoint(x: reader.bookFrameRect.midX, y: reader.bookFrameRect.midY)
        #expect(await pinch(reader, at: middle, [1]) == false)
        #expect(reader.zoom == .fit)
    }

    @Test func aReflowableBookDoesNotZoom() async throws {
        let reader = reader()
        defer { reader.window?.close() }
        await reader.open(try fixture("long.epub"), at: nil)
        await reader.settled()
        let fontSize = reader.settings.fontSize
        reader.perform(.biggerText)
        await reader.placesKept()
        #expect(reader.settings.fontSize > fontSize)
        #expect(reader.zoom == .fit)
        reader.perform(.fitWidth)
        await reader.placesKept()
        #expect(reader.zoom == .fit)
    }

    @Test func reopeningAfterAResizeLandsOnTheSamePage() async throws {
        let first = reader(width: 800, height: 1000)
        await first.open(try fixture("pdf-book.pdf"), at: nil)
        await first.settled()
        #expect(first.goToPage(typed: "7"))
        await first.settled()
        let place = try #require(first.location)
        #expect(place.page == 11)
        first.window?.setContentSize(NSSize(width: 1400, height: 900))
        await first.settled()
        first.window?.close()

        let again = reader(width: 800, height: 1000)
        defer { again.window?.close() }
        await again.open(try fixture("pdf-book.pdf"), at: place.cfi)
        await again.settled()
        #expect(again.location?.page == 11)
    }

    /// Task 5.5 of the PDF plan.
    @Test func aScannedPDFSaysItHasNoTextOnce() async throws {
        let reader = reader()
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-scan.pdf"), at: nil)
        await reader.settled()
        #expect(reader.noticeText == "This PDF is scanned pages, so it has no text to search or highlight.")

        reader.showNotice("Something else")
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        await reader.open(try fixture("pdf-scan.pdf"), at: nil)
        await reader.settled()
        #expect(reader.noticeText == "Something else")
    }

    @Test func aPDFWithTextSaysNothing() async throws {
        let reader = reader()
        defer { reader.window?.close() }
        reader.showNotice("Something else")
        await reader.open(try fixture("pdf-scan-ocr.pdf"), at: nil)
        await reader.settled()
        #expect(reader.noticeText == "Something else")
    }

    // MARK: Review fixes

    /// Review finding: at fit width, a taller window can show the whole page, and a shorter one can't,
    /// so whether the page pans is asked again once the window has been resized.
    @Test func resizingAtFitWidthChangesWhetherThePagePans() async throws {
        let reader = reader(width: 800, height: 1000)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        reader.perform(.fitWidth)
        await reader.placesKept()
        #expect(reader.zoom.pans)

        reader.window?.setContentSize(NSSize(width: 500, height: 1000))
        await reader.settled()
        #expect(!reader.zoom.pans)
        #expect(reader.scrollRoute(isOurWindow: true, hasSheet: false, contents: .closed) == .desk)

        reader.window?.setContentSize(NSSize(width: 800, height: 1000))
        await reader.settled()
        #expect(reader.zoom.pans)
        #expect(reader.scrollRoute(isOurWindow: true, hasSheet: false, contents: .closed) == .passOn)
    }

    /// Review finding: a pinch whose end never comes, as the library or another window took over, takes
    /// its picture off the book, and leaves the zoom as it was.
    @Test(arguments: [true, false]) func anInterruptedPinchTakesItsPictureAway(byLibrary: Bool) async throws {
        let reader = reader(width: 1000, height: 900)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-book.pdf"), at: nil)
        await reader.settled()
        let middle = CGPoint(x: reader.bookFrameRect.midX, y: reader.bookFrameRect.midY)
        #expect(reader.pinch(.began, magnification: 0, at: middle))
        _ = reader.pinch(.changed, magnification: 0.5, at: middle)
        for _ in 0..<100 where !reader.isPinchCoverShown { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reader.isPinchCoverShown)
        if byLibrary {
            reader.showLibrary(animated: false)
        } else {
            reader.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        }
        #expect(!reader.isPinchCoverShown)
        // The rest of the gesture, if it does come, does nothing.
        _ = reader.pinch(.changed, magnification: 0.5, at: middle)
        _ = reader.pinch(.ended, magnification: 0, at: middle)
        await reader.placesKept()
        #expect(reader.zoom == .fit)
        #expect(!reader.isPinchCoverShown)
    }

    private func reader(in folder: URL, width: CGFloat, height: CGFloat) -> ReaderWindowController {
        let reader = ReaderWindowController(
            positions: PositionStore(directory: folder.appendingPathComponent("Positions")),
            library: LibraryStore(directory: folder))
        reader.window?.setContentSize(NSSize(width: width, height: height))
        return reader
    }

    /// Review finding: the picture a book opens over is of its pages at fit, as it opens at fit, so none
    /// is kept while it's zoomed.
    @Test func noPictureOfAZoomedSpreadIsKept() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reader = reader(in: folder, width: 1000, height: 900)
        defer { reader.window?.close() }
        let url = try fixture("pdf-book.pdf")
        let file = LibraryStore(directory: folder).spreads.imageURL(bookID: try await BookID.of(url))
        await reader.open(url, at: nil)
        await reader.settled()
        await reader.keepPlace()
        #expect(FileManager.default.fileExists(atPath: file.path))
        reader.perform(.biggerText)
        await reader.keepPlace()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        reader.perform(.fitPage)
        await reader.keepPlace()
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// Review finding: the marker's notices say the page's printed number, as the page itself does.
    @Test func markerNoticesSayThePrintedPageNumber() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try fixture("pdf-book.pdf")
        do {
            let reader = reader(in: folder, width: 800, height: 1000)
            defer { reader.window?.close() }
            await reader.open(url, at: nil)
            await reader.settled()
            #expect(reader.goToPage(typed: "7"))
            await reader.settled()
            reader.perform(.toggleMarker)
            await reader.settled()
            #expect(reader.noticeText == "Marked page 7")
            // Still kept as the sheet it's on.
            #expect(reader.marker?.page == 11)
            #expect(reader.goToPage(typed: "iii"))
            await reader.settled()
            await reader.keepPlace()
        }
        let again = reader(in: folder, width: 800, height: 1000)
        defer { again.window?.close() }
        await again.open(url, at: nil)
        await again.settled()
        #expect(again.noticeText.hasPrefix("Marker on page 7 "))
    }

    /// Third review: at fit width, pages much taller than wide are drawn past 400%. Zooming in, by
    /// pinch or key, leaves them there, rather than taking them down to 400%, and a resize keeps fit
    /// width.
    @Test func zoomingInPast400PercentAtFitWidthStaysPut() async throws {
        let reader = reader(width: 1400, height: 900)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-tall.pdf"), at: nil)
        await reader.settled()
        reader.perform(.fitWidth)
        await reader.placesKept()
        let wide = reader.zoom.factor
        #expect(wide > 4)
        let middle = CGPoint(x: reader.bookFrameRect.midX, y: reader.bookFrameRect.midY)
        #expect(await pinch(reader, at: middle, [0.3]))
        #expect(abs(reader.zoom.factor - wide) < 0.01)
        reader.perform(.biggerText)
        await reader.placesKept()
        #expect(abs(reader.zoom.factor - wide) < 0.01)
        reader.window?.setContentSize(NSSize(width: 1500, height: 900))
        await reader.settled()
        await reader.placesKept()
        #expect(reader.zoom.factor > wide)
    }

    /// Fourth review: at fit width past 400%, a slight pinch inward, as a trackpad often sends, leaves
    /// the page as it is and at fit width, rather than taking it down to 400%.
    @Test func aSlightPinchInPast400PercentAtFitWidthStaysPut() async throws {
        let reader = reader(width: 1400, height: 900)
        defer { reader.window?.close() }
        await reader.open(try fixture("pdf-tall.pdf"), at: nil)
        await reader.settled()
        reader.perform(.fitWidth)
        await reader.placesKept()
        let wide = reader.zoom.factor
        #expect(wide > 4)
        let middle = CGPoint(x: reader.bookFrameRect.midX, y: reader.bookFrameRect.midY)
        _ = await pinch(reader, at: middle, [-0.01])
        await reader.placesKept()
        #expect(abs(reader.zoom.factor - wide) < 0.01)
        reader.window?.setContentSize(NSSize(width: 1500, height: 900))
        await reader.settled()
        await reader.placesKept()
        #expect(reader.zoom.factor > wide)
    }
}
