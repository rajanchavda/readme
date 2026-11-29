import AppKit
import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// A PDF's text (Phase 5 of the PDF plan): selecting it, highlighting it, finding a highlight again
/// and searching it. `pdf-book.pdf`'s sheets each have four lines, "Line n of sheet s. The tide came
/// in slowly over the flats.", under a heading "Sheet s, page l".
/// Runs in a window that's never shown, as the curl's offscreen view does.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PDFTextTests {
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
        _ name: String, at cfi: String? = nil, columns: Int = 1, theme: Theme = .paper
    ) async throws -> ReaderLocation {
        await view.applyStyles(css: "", columns: columns, theme: theme)
        return try await view.open(fixture(name), at: cfi)
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// The first page on show and its text layer's spans, once drawn.
    private static let page = """
        const fxl = document.querySelector('foliate-view').renderer
        await fxl.rendered
        const [{ doc, overlayer, index }] = fxl.getContents()
        const layer = doc.querySelector('.textLayer')
        const spans = [...layer.querySelectorAll('span')]
        const textOf = span => doc.createTreeWalker(span, NodeFilter.SHOW_TEXT).nextNode()
        """

    /// Selects from "slowly" on the first line of the page on show to the end of "Line 2" on the
    /// next, across the line break, and lets go of the mouse.
    private func selectAcrossALine() async throws {
        _ = try await view.call("""
            \(Self.page)
            const first = textOf(spans.find(span => span.textContent.startsWith('Line 1 of sheet')))
            const second = textOf(spans.find(span => span.textContent.startsWith('Line 2 of sheet')))
            const range = doc.createRange()
            range.setStart(first, first.data.indexOf('slowly'))
            range.setEnd(second, 'Line 2'.length)
            const selection = doc.getSelection()
            selection.removeAllRanges()
            selection.addRange(range)
            doc.dispatchEvent(new Event('pointerup'))
            return true
            """, as: Bool.self)
    }

    private func selected() async throws -> BookWebView.SelectionInfo {
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        try await selectAcrossALine()
        await waitFor { heard != nil }
        return try #require(heard)
    }

    // MARK: Selection (Task 5.1)

    @Test func selectingAcrossALineReportsTheWords() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)")
        let info = try await selected()
        #expect(info.cfi.contains(","))
        #expect(info.text.hasPrefix("slowly over the flats."))
        #expect(info.text.hasSuffix("Line 2"))
        #expect(info.rect.width > 0)
        // Sheet 3 of 12.
        #expect(abs(info.fraction - 2.0 / 12) < 0.001)
    }

    @Test func theSelectionShowsOverThePage() async throws {
        _ = try await open("pdf-book.pdf")
        let color = try await view.call("""
            \(Self.page)
            return getComputedStyle(spans.find(span => span.textContent.startsWith('Line 1')), '::selection')
                .backgroundColor
            """, as: String.self) ?? ""
        #expect(!color.isEmpty)
        #expect(color != "transparent")
        #expect(color != "rgba(0, 0, 0, 0)")
    }

    /// PDF.js's own fix for a selection that jumps to the end of the page when the pointer leaves the
    /// text: while selecting, the page's end-of-content block sits just after the words the
    /// selection is being stretched in, and goes back to the end when the mouse lets go.
    @Test func whileSelectingTheEndOfContentFollowsTheSelection() async throws {
        _ = try await open("pdf-book.pdf")
        struct Spots: Decodable { var selecting: Bool; var afterAnchor: Bool; var resetSelecting: Bool; var resetAtEnd: Bool }
        let spots = try #require(try await view.call("""
            \(Self.page)
            const anchor = spans.find(span => span.textContent.startsWith('Line 2 of sheet'))
            const node = textOf(anchor)
            layer.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }))
            doc.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }))
            const selection = doc.getSelection()
            selection.removeAllRanges()
            const range = doc.createRange()
            range.setStart(textOf(spans.find(span => span.textContent.startsWith('Line 1 of sheet'))), 0)
            range.setEnd(node, 4)
            selection.addRange(range)
            await new Promise(resolve => setTimeout(resolve, 50))
            const end = layer.querySelector('.endOfContent')
            const selecting = layer.classList.contains('selecting')
            const afterAnchor = end?.previousSibling === anchor
            doc.dispatchEvent(new PointerEvent('pointerup', { bubbles: true }))
            await new Promise(resolve => setTimeout(resolve, 50))
            return {
                selecting, afterAnchor,
                resetSelecting: layer.classList.contains('selecting'),
                resetAtEnd: layer.lastElementChild === layer.querySelector('.endOfContent'),
            }
            """, as: Spots.self))
        #expect(spots.selecting)
        #expect(spots.afterAnchor)
        #expect(!spots.resetSelecting)
        #expect(spots.resetAtEnd)
    }

    // MARK: Highlights (Task 5.2)

    private struct Marks: Decodable {
        var groups: Int
        var rects: Int
        /// Every drawn rectangle's centre is on one of the highlight's words.
        var onWords: Bool
        var text: String
    }

    /// The highlights drawn on the page on show, and whether `cfi`'s are on its words.
    private func marks(_ cfi: String) async throws -> Marks {
        try #require(try await view.call("""
            \(Self.page)
            const foliate = document.querySelector('foliate-view')
            const range = foliate.resolveNavigation(cfi).anchor(doc)
            const words = spans.filter(span => range.intersectsNode(span)).map(span => span.getBoundingClientRect())
            const rects = [...overlayer.element.querySelectorAll('rect')].map(rect => rect.getBBox())
            const onWords = rects.length > 0 && rects.every(({ x, y, width, height }) => {
                const cx = x + width / 2, cy = y + height / 2
                return words.some(w => w.left <= cx && cx <= w.right && w.top <= cy && cy <= w.bottom)
            })
            return {
                groups: overlayer.element.querySelectorAll('g').length, rects: rects.length,
                onWords, text: range.toString(),
            }
            """, arguments: ["cfi": cfi], as: Marks.self))
    }

    private func zoom(_ value: String) async throws {
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            fxl.setAttribute('zoom', value)
            await fxl.rendered
            await new Promise(resolve => setTimeout(resolve, 50))
            return true
            """, arguments: ["value": value], as: Bool.self)
    }

    @Test func aHighlightIsDrawnOnItsWords() async throws {
        _ = try await open("pdf-book.pdf")
        let info = try await selected()
        await view.addHighlight(info.cfi)
        let drawn = try await marks(info.cfi)
        #expect(drawn.groups == 1)
        #expect(drawn.onWords)
        // The selection's text has the line break in it; the range's has none.
        #expect(drawn.text.filter { !$0.isWhitespace } == info.text.filter { !$0.isWhitespace })
        await view.removeHighlight(info.cfi)
        #expect(try await marks(info.cfi).groups == 0)
    }

    @Test func aHighlightIsOnItsWordsAfterTurningAwayAndBack() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)")
        let info = try await selected()
        await view.addHighlight(info.cfi)
        _ = await view.go(toPage: 8)
        _ = await view.go(toCFI: "epubcfi(/6/6)")
        let drawn = try await marks(info.cfi)
        #expect(drawn.groups == 1)
        #expect(drawn.onWords)
    }

    @Test func aHighlightStaysOnItsWordsWhenThePageIsDrawnAgain() async throws {
        _ = try await open("pdf-book.pdf")
        let info = try await selected()
        await view.addHighlight(info.cfi)
        try await zoom("2")
        let zoomed = try await marks(info.cfi)
        #expect(zoomed.groups == 1)
        #expect(zoomed.onWords)
        try await zoom("fit-page")
        let back = try await marks(info.cfi)
        #expect(back.groups == 1)
        #expect(back.onWords)
    }

    @Test func highlightsGivenBeforeOpenAreDrawnOnTheirWords() async throws {
        _ = try await open("pdf-book.pdf")
        let cfi = try await selected().cfi
        await view.setHighlights([cfi], color: "#f2c744")
        _ = try await open("pdf-short.pdf")
        _ = try await open("pdf-book.pdf")
        let drawn = try await marks(cfi)
        #expect(drawn.groups == 1)
        #expect(drawn.onWords)
    }
}
