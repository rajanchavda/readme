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

    /// On a page turned by /Rotate, a highlight of a line covers that line as drawn: the words to
    /// select are turned with the drawing, not left lying across it (Phase 6.1's rotated fixture).
    @Test func aHighlightOnARotatedPageCoversItsDrawnWords() async throws {
        _ = try await open("pdf-rotated.pdf")
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        _ = try await view.call("""
            \(Self.page)
            const title = textOf(spans.find(span => span.textContent.startsWith('Sheet 1, turned')))
            const range = doc.createRange()
            range.setStart(title, 0)
            range.setEnd(title, title.data.length)
            doc.getSelection().removeAllRanges()
            doc.getSelection().addRange(range)
            doc.dispatchEvent(new Event('pointerup'))
            return true
            """, as: Bool.self)
        await waitFor { heard != nil }
        let info = try #require(heard)
        #expect(info.text.hasPrefix("Sheet 1, turned upright"))
        await view.addHighlight(info.cfi)
        // The share of the highlight's area that is ink on the canvas beneath it: the title's
        // letters fill a good part of their box; the blank page beside them none.
        let ink = try #require(try await view.call("""
            \(Self.page)
            const canvas = doc.querySelector('#canvas canvas')
            const shown = canvas.getBoundingClientRect()
            const sx = canvas.width / shown.width, sy = canvas.height / shown.height
            const context = canvas.getContext('2d')
            let dark = 0, all = 0
            for (const rect of overlayer.element.querySelectorAll('rect')) {
                const { x, y, width, height } = rect.getBBox()
                const left = Math.max(0, Math.round((x - shown.left) * sx)), top = Math.max(0, Math.round((y - shown.top) * sy))
                const w = Math.min(canvas.width - left, Math.round(width * sx)), h = Math.min(canvas.height - top, Math.round(height * sy))
                if (w <= 0 || h <= 0) continue
                const data = context.getImageData(left, top, w, h).data
                for (let i = 0; i < data.length; i += 4) { all++; if (data[i] < 128) dark++ }
            }
            return all ? dark / all : 0
            """, as: Double.self))
        #expect(ink > 0.05)
    }

    // MARK: Re-anchoring (Task 5.3)

    /// The CFI of `words` on the line of the page on show that starts "Line `line` of sheet".
    private func cfi(line: Int, words: String) async throws -> String {
        try #require(try await view.call("""
            \(Self.page)
            const node = textOf(spans.find(span => span.textContent.startsWith(`Line ${line} of sheet`)))
            const range = doc.createRange()
            range.setStart(node, node.data.indexOf(words))
            range.setEnd(node, node.data.indexOf(words) + words.length)
            return document.querySelector('foliate-view').getCFI(index, range)
            """, arguments: ["line": line, "words": words], as: String.self))
    }

    private func moves() -> () -> [(from: String, to: String)] {
        var heard: [(from: String, to: String)] = []
        view.onHighlightMoved = { heard.append(($0, $1)) }
        return { heard }
    }

    @Test func aHighlightOnOtherWordsIsFoundByItsText() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)")
        let info = try await selected()
        await view.clearSelection()
        let elsewhere = try await cfi(line: 4, words: "Line 4")
        let heard = moves()
        await view.setHighlights([elsewhere], texts: [elsewhere: info.text], color: "#f2c744")
        await waitFor { !heard().isEmpty }
        let moved = try #require(heard().first)
        #expect(moved.from == elsewhere)
        let drawn = try await marks(moved.to)
        #expect(drawn.groups == 1)
        #expect(drawn.onWords)
        #expect(drawn.text.filter { !$0.isWhitespace } == info.text.filter { !$0.isWhitespace })
        #expect(view.highlightCFIs == [moved.to])
    }

    @Test func aHighlightWhosePlaceIsGoneIsFoundByItsText() async throws {
        _ = try await open("pdf-book.pdf")
        let text = "came in slowly"
        let real = try await cfi(line: 3, words: text)
        // The same page, but a span past the last.
        let gone = real.replacingOccurrences(
            of: #"!/4/4/\d+"#, with: "!/4/4/900", options: .regularExpression)
        #expect(gone != real)
        let heard = moves()
        await view.setHighlights([gone], texts: [gone: text], color: "#f2c744")
        await waitFor { !heard().isEmpty }
        let moved = try #require(heard().first)
        #expect(moved.from == gone)
        let drawn = try await marks(moved.to)
        #expect(drawn.onWords)
        #expect(drawn.text == text)
    }

    /// The colours of the marks on the page on show, sorted.
    private func fills() async throws -> [String] {
        try await view.call("""
            \(Self.page)
            return [...overlayer.element.querySelectorAll('g')].map(g => g.getAttribute('fill')).sort()
            """, as: [String].self) ?? []
    }

    @Test func aPDFHighlightFoundElsewhereKeepsItsColour() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)")
        let info = try await selected()
        await view.clearSelection()
        let elsewhere = try await cfi(line: 4, words: "Line 4")
        let heard = moves()
        await view.setHighlights([elsewhere], texts: [elsewhere: info.text], colors: [elsewhere: "#e8618c"])
        await waitFor { !heard().isEmpty }
        let to = try #require(heard().first).to
        #expect(try await fills() == ["#e8618c"])
        #expect(view.highlightColors == [to: "#e8618c"])
    }

    @Test func aPDFHighlightFoundOnAMarkedPassageLeavesItsColour() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)")
        let info = try await selected()
        await view.clearSelection()
        let elsewhere = try await cfi(line: 4, words: "Line 4")
        // Where its words are found, as the page writes it.
        let first = moves()
        await view.setHighlights([elsewhere], texts: [elsewhere: info.text], colors: [elsewhere: "#e8618c"])
        await waitFor { !first().isEmpty }
        let to = try #require(first().first).to
        let heard = moves()
        await view.setHighlights(
            [elsewhere, to], texts: [elsewhere: info.text, to: info.text],
            colors: [elsewhere: "#e8618c", to: "#4fb36a"])
        await waitFor { !heard().isEmpty }
        #expect(try #require(heard().first).to == to)
        #expect(try await fills() == ["#4fb36a"])
        #expect(view.highlightCFIs == [to])
        #expect(view.highlightColors == [to: "#4fb36a"])
    }

    @Test func aHighlightOnItsWordsStaysPut() async throws {
        _ = try await open("pdf-book.pdf")
        let info = try await selected()
        await view.clearSelection()
        let heard = moves()
        await view.setHighlights([info.cfi], texts: [info.cfi: info.text], color: "#f2c744")
        try await zoom("2")
        #expect(heard().isEmpty)
        #expect(try await marks(info.cfi).onWords)
    }

    @Test func aHighlightWhoseWordsAreNotOnThePageStaysPut() async throws {
        _ = try await open("pdf-book.pdf")
        let elsewhere = try await cfi(line: 2, words: "Line 2")
        let heard = moves()
        await view.setHighlights([elsewhere], texts: [elsewhere: "words from another book"], color: "#f2c744")
        try await zoom("2")
        #expect(heard().isEmpty)
        #expect(try await marks(elsewhere).groups == 1)
    }

    /// Review focus 4 of the PDF plan.
    @Test func aHighlightMadeAtFitIsOnItsWordsAtTwiceInNight() async throws {
        _ = try await open("pdf-book.pdf")
        let info = try await selected()
        await view.clearSelection()
        await view.setHighlights([info.cfi], texts: [info.cfi: info.text], color: "#3a6ea5")
        _ = try await open("pdf-book.pdf", theme: .night)
        try await zoom("2")
        let drawn = try await marks(info.cfi)
        #expect(drawn.groups == 1)
        #expect(drawn.onWords)
        let fill = try await view.call(
            "\(Self.page)\nreturn overlayer.element.querySelector('g')?.getAttribute('fill') ?? ''", as: String.self)
        #expect(fill == "#3a6ea5")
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

    // MARK: Search (Task 5.4)

    @Test func searchFindsEveryMatchOnItsPage() async throws {
        _ = try await open("pdf-book.pdf")
        let outcome = try #require(await view.search("TIDE", limit: 500))
        #expect(!outcome.isCapped)
        // Four lines on each of the 12 sheets.
        #expect(outcome.matches.count == 48)
        #expect(outcome.matches.map(\.page) == (1...12).flatMap { Array(repeating: $0, count: 4) })
        #expect(outcome.matches.allSatisfy { $0.match == "tide" })
        #expect(outcome.matches.allSatisfy { $0.pre.hasSuffix("The ") && $0.post.hasPrefix(" came in") })
        #expect(Set(outcome.matches.map(\.cfi)).count == 48)
        #expect(outcome.matches[0].chapter == "Front Matter")
        // Sheet 6 is Section 1.1's.
        #expect(outcome.matches[20].chapter == "Section 1.1")
    }

    @Test func searchFindsWordsAcrossALineBreak() async throws {
        _ = try await open("pdf-book.pdf")
        let outcome = try #require(await view.search("flats. Line 2 of sheet 9", limit: 500))
        #expect(outcome.matches.map(\.page) == [9])
    }

    @Test func searchStopsAtTheLimit() async throws {
        _ = try await open("pdf-book.pdf")
        let outcome = try #require(await view.search("tide", limit: 10))
        #expect(outcome.isCapped)
        #expect(outcome.matches.count == 10)
    }

    @Test func goingToAMatchFlashesItsWords() async throws {
        _ = try await open("pdf-book.pdf")
        let outcome = try #require(await view.search("tide", limit: 500))
        try #require(outcome.matches.count > 26)
        // The third line of sheet 7.
        let match = outcome.matches[26]
        #expect(match.page == 7)
        _ = await view.go(toCFI: match.cfi)
        await view.flash(match.cfi, color: "#4aa3df")
        let flashing = try #require(try await view.call("return readmeBridge.flashing()", as: String.self))
        let drawn = try await marks(flashing)
        #expect(drawn.text == "tide")
        #expect(drawn.onWords)
        let line = try await view.call("""
            \(Self.page)
            const range = document.querySelector('foliate-view').resolveNavigation(cfi).anchor(doc)
            return range.startContainer.parentElement.textContent
            """, arguments: ["cfi": flashing], as: String.self)
        #expect(line?.hasPrefix("Line 3 of sheet 7.") == true)
        #expect(try await view.call("return readmeBridge.flashDrawn()?.fill ?? ''", as: String.self) == "#4aa3df")
    }

    // MARK: Scans (Task 5.5)

    @Test func aScanHasNoText() async throws {
        _ = try await open("pdf-scan.pdf")
        #expect(await view.hasText() == false)
        _ = try await open("pdf-book.pdf")
        #expect(await view.hasText() == true)
        _ = try await open("pdf-scan-ocr.pdf")
        #expect(await view.hasText() == true)
    }

    @Test func anEPUBHasText() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        #expect(await view.hasText() == true)
    }

    /// Review finding: the book's details, which the window lays the book out by, don't wait on
    /// reading its text.
    @Test func theDetailsDoNotWaitForTheText() async throws {
        _ = try await open("pdf-book.pdf")
        let answer = try await view.call("""
            document.querySelector('foliate-view').book.pageText = () => new Promise(() => {})
            return await Promise.race([
                Promise.resolve(readmeBridge.bookInfo()).then(() => 'answered'),
                new Promise(resolve => setTimeout(() => resolve('waited'), 1000)),
            ])
            """, as: String.self)
        #expect(answer == "answered")
    }

    /// Review finding: text that couldn't be read isn't taken for no text, so a text PDF never says
    /// it's scanned pages.
    @Test func textThatCantBeReadIsNotNoText() async throws {
        _ = try await open("pdf-book.pdf")
        _ = try await view.call(
            "document.querySelector('foliate-view').book.pageText = async () => { throw new Error('slow') }; return true",
            as: Bool.self)
        #expect(await view.hasText() == nil)
    }

    @Test func aReadScanIsSearchedAndHighlighted() async throws {
        _ = try await open("pdf-scan-ocr.pdf")
        let outcome = try #require(await view.search("harbour lights", limit: 500))
        #expect(outcome.matches.map(\.page) == [1, 2, 3, 4, 5, 6])
        let cfi = try #require(try await view.call("""
            \(Self.page)
            const node = textOf(spans.find(span => span.textContent.startsWith('Scanned sheet 1.')))
            const range = doc.createRange()
            range.setStart(node, node.data.indexOf('harbour'))
            range.setEnd(node, node.data.indexOf('harbour') + 'harbour lights'.length)
            return document.querySelector('foliate-view').getCFI(index, range)
            """, as: String.self))
        await view.addHighlight(cfi, text: "harbour lights")
        let drawn = try await marks(cfi)
        #expect(drawn.onWords)
        #expect(drawn.text == "harbour lights")
    }

    // MARK: Review fixes

    /// Review finding: a match after characters beyond the Basic Multilingual Plane (math letters,
    /// which take two UTF-16 units each) glows on its own words.
    @Test func aMatchAfterLettersBeyondTheBasicPlaneFlashesItsWords() async throws {
        _ = try await open("pdf-astral.pdf")
        let outcome = try #require(await view.search("tide", limit: 500))
        let match = try #require(outcome.matches.first)
        _ = await view.go(toCFI: match.cfi)
        await view.flash(match.cfi, color: "#4aa3df")
        let flashing = try #require(try await view.call("return readmeBridge.flashing()", as: String.self))
        #expect(try await marks(flashing).text == "tide")
    }

    /// Review finding: a highlight given while its page's text is drawn again, in parts, isn't moved
    /// to the same words earlier on the page, which are drawn first.
    @Test func aHighlightGivenWhileThePageIsDrawnStaysPut() async throws {
        _ = try await open("pdf-dense.pdf")
        let text = "The tide came in"
        let cfi = try #require(try await view.call("""
            \(Self.page)
            const node = textOf(spans.find(span => span.textContent.startsWith('Row 140.')))
            const range = doc.createRange()
            range.setStart(node, node.data.indexOf(text))
            range.setEnd(node, node.data.indexOf(text) + text.length)
            return document.querySelector('foliate-view').getCFI(index, range)
            """, arguments: ["text": text], as: String.self))
        let seen = try await view.call("""
            \(Self.page)
            const full = spans.length
            return await new Promise(resolve => {
                const observer = new MutationObserver(() => {
                    const drawn = layer.querySelectorAll('span').length
                    if (drawn === 0 || drawn >= full) return
                    observer.disconnect()
                    readmeBridge.addHighlight(cfi, text).then(() => resolve(drawn))
                })
                observer.observe(layer, { childList: true, subtree: true })
                fxl.setAttribute('zoom', '2')
                setTimeout(() => resolve(-1), 5000)
            })
            """, arguments: ["cfi": cfi, "text": text], as: Int.self)
        // The page was caught part drawn.
        #expect((seen ?? -1) > 0)
        _ = try await view.call("await document.querySelector('foliate-view').renderer.rendered; return true", as: Bool.self)
        try? await Task.sleep(for: .milliseconds(100))
        // Drawn where its CFI says, not moved to row 1.
        let drawn = try await marks(cfi)
        #expect(drawn.groups == 1)
        #expect(drawn.onWords)
    }

    /// Review finding: a drawing a newer one cancels, as two quick zooms do, leaves a page part drawn.
    /// A highlight isn't looked for in it, as the same words earlier on the page are drawn first.
    @Test func aHighlightStaysPutWhenADrawingIsCancelledPartWay() async throws {
        _ = try await open("pdf-dense.pdf")
        let text = "The tide came in"
        let cfi = try #require(try await view.call("""
            \(Self.page)
            const node = textOf(spans.find(span => span.textContent.startsWith('Row 140.')))
            const range = doc.createRange()
            range.setStart(node, node.data.indexOf(text))
            range.setEnd(node, node.data.indexOf(text) + text.length)
            return document.querySelector('foliate-view').getCFI(index, range)
            """, arguments: ["text": text], as: String.self))
        await view.setHighlights([cfi], texts: [cfi: text], color: "#f2c744")
        let heard = moves()
        let seen = try await view.call("""
            \(Self.page)
            const full = spans.length
            return await new Promise(resolve => {
                const observer = new MutationObserver(() => {
                    const drawn = layer.querySelectorAll('span').length
                    if (drawn === 0 || drawn >= full) return
                    observer.disconnect()
                    fxl.setAttribute('zoom', '2.5')
                    resolve(drawn)
                })
                observer.observe(layer, { childList: true, subtree: true })
                fxl.setAttribute('zoom', '2')
                setTimeout(() => resolve(-1), 5000)
            })
            """, as: Int.self)
        #expect((seen ?? -1) > 0)
        _ = try await view.call("await document.querySelector('foliate-view').renderer.rendered; return true", as: Bool.self)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(heard().isEmpty)
        #expect(view.highlightCFIs == [cfi])
        #expect(try await marks(cfi).onWords)
    }

    /// Review finding: a match on a page with a printed number says that number, as the page and Go to
    /// Page do.
    @Test func aMatchSaysItsPrintedPageNumber() async throws {
        _ = try await open("pdf-book.pdf")
        let outcome = try #require(await view.search("Sheet 11, page", limit: 500))
        let match = try #require(outcome.matches.first)
        #expect(match.page == 11)
        #expect(SearchResults.detail(match).hasPrefix("7"))
    }

    /// Second review: one page of a spread finishing its drawing leaves the other page's highlights
    /// alone, as that page's text may still be part drawn and hold the same words earlier on.
    @Test func aPageFinishingLeavesTheOtherPagesHighlightsAlone() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)", columns: 2)
        let text = "came in slowly"
        let right = try #require(try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [left, right] = fxl.getContents()
            const span = [...right.doc.querySelectorAll('.textLayer span')].find(s => s.textContent.startsWith('Line 3 of sheet'))
            const node = right.doc.createTreeWalker(span, NodeFilter.SHOW_TEXT).nextNode()
            const range = right.doc.createRange()
            range.setStart(node, node.data.indexOf(text))
            range.setEnd(node, node.data.indexOf(text) + text.length)
            return { cfi: document.querySelector('foliate-view').getCFI(right.index, range), left: String(left.index) }
            """, arguments: ["text": text], as: [String: String].self))
        let cfi = try #require(right["cfi"]), left = try #require(Int(right["left"] ?? ""))
        await view.setHighlights([cfi], texts: [cfi: text], color: "#f2c744")
        let heard = moves()
        // The right-hand page, part drawn: only its first lines are there yet. Then the left-hand page
        // says it has finished.
        _ = try await view.call("""
            const view = document.querySelector('foliate-view')
            const [, right] = view.renderer.getContents()
            for (const span of right.doc.querySelectorAll('.textLayer span'))
                if (/^Line [2-9] of sheet/.test(span.textContent)) span.remove()
            const waits = []
            view.dispatchEvent(new CustomEvent('create-overlay', { detail: { index: left, waits } }))
            await Promise.allSettled(waits)
            return true
            """, arguments: ["left": left], as: Bool.self)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(heard().isEmpty)
        #expect(view.highlightCFIs == [cfi])
    }

    /// Fourth review: a page taken off show while it was still drawing finishes in its old document
    /// later. The page on show now, the same page drawn anew, may hold only part of its text, so the
    /// old drawing finishing doesn't look for highlights there.
    @Test func anOldCopyOfAPageFinishingLeavesItsHighlightsAlone() async throws {
        _ = try await open("pdf-book.pdf", at: "epubcfi(/6/6)")
        let text = "came in slowly"
        let cfi = try await cfi(line: 3, words: text)
        await view.setHighlights([cfi], texts: [cfi: text], color: "#f2c744")
        _ = try await view.call("await document.querySelector('foliate-view').renderer.rendered; return true", as: Bool.self)
        let heard = moves()
        let ok = try await view.call("""
            const view = document.querySelector('foliate-view')
            const fxl = view.renderer
            const here = fxl.getContents()[0].index
            const section = view.book.sections[here]
            const load = section.load
            let release, held
            const gate = new Promise(resolve => release = resolve)
            // The next drawing of this page waits until the page has been drawn again elsewhere.
            section.load = async () => {
                const value = await load()
                return { ...value, onZoom: async options => {
                    if (held) return value.onZoom(options)
                    // It finishes once let go, as a drawing in the page's old document can.
                    held = gate.then(() => true)
                    return held
                } }
            }
            // Away and back: this copy of the page is the one whose drawing is held. Away and back
            // again: the copy on show now is another.
            await view.goTo(here + 2)
            await view.goTo(here)
            await view.goTo(here + 2)
            await view.goTo(here)
            await fxl.rendered
            section.load = load
            // The page on show now, part drawn: only its first lines are there yet.
            const [now] = fxl.getContents()
            for (const span of now.doc.querySelectorAll('.textLayer span'))
                if (/^Line [2-9] of sheet/.test(span.textContent)) span.remove()
            release()
            await held
            await new Promise(resolve => setTimeout(resolve, 200))
            return true
            """, as: Bool.self)
        #expect(ok == true)
        #expect(heard().isEmpty)
        #expect(view.highlightCFIs == [cfi])
    }

    /// Second review: a PDF in a right-to-left language has each page's document made right to left by
    /// foliate. The page is still drawn from its left edge, whole, not overflowing out of sight.
    @Test func aRightToLeftPDFsPagesAreDrawnWhole() async throws {
        _ = try await open("pdf-rtl.pdf")
        let laidOut = try #require(try await view.call("""
            const view = document.querySelector('foliate-view')
            const fxl = view.renderer
            await fxl.rendered
            const [{ doc }] = fxl.getContents()
            const canvas = doc.querySelector('#canvas canvas').getBoundingClientRect()
            return { language: String(view.language.direction), dir: doc.documentElement.dir,
                left: String(canvas.left), width: String(canvas.width), frame: String(doc.defaultView.innerWidth) }
            """, as: [String: String].self))
        // The fixture really is right to left.
        #expect(laidOut["language"] == "rtl")
        #expect(laidOut["dir"] == "ltr")
        let left = try #require(Double(laidOut["left"] ?? "")), width = try #require(Double(laidOut["width"] ?? ""))
        let frame = try #require(Double(laidOut["frame"] ?? ""))
        #expect(abs(left) < 1)
        #expect(abs(width - frame) < 2)
    }

    /// Second review: a page measured in bigger units (/UserUnit) has its words laid over the drawing
    /// at the drawing's size, so they're selected, highlighted and linked where they're seen.
    @Test func aPageInBiggerUnitsHasItsWordsOverItsDrawing() async throws {
        _ = try await open("pdf-user-unit.pdf")
        let sizes = try #require(try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [{ doc }] = fxl.getContents()
            const canvas = doc.querySelector('#canvas canvas').getBoundingClientRect()
            const layer = doc.querySelector('.textLayer').getBoundingClientRect()
            return [canvas.width, layer.width, canvas.height, layer.height]
            """, as: [Double].self))
        #expect(sizes.count == 4)
        #expect(abs(sizes[0] - sizes[1]) < 2)
        #expect(abs(sizes[2] - sizes[3]) < 2)
    }

    // MARK: Third review

    /// Whether the middle of `cfi`'s words is inside the view, as the reader sees it.
    private func isOnShow(_ cfi: String) async throws -> Bool {
        try #require(try await view.call("""
            const view = document.querySelector('foliate-view'), fxl = view.renderer
            await fxl.rendered
            const { index, anchor } = view.resolveNavigation(cfi)
            const page = fxl.getContents().find(c => c.index === index)
            if (!page) return false
            const inner = anchor(page.doc).getBoundingClientRect()
            const frame = page.doc.defaultView.frameElement
            const outer = frame.getBoundingClientRect()
            const k = outer.width / frame.offsetWidth
            const x = outer.left + (inner.left + inner.width / 2) * k, y = outer.top + (inner.top + inner.height / 2) * k
            const box = fxl.getBoundingClientRect()
            return x >= box.left && x <= box.right && y >= box.top && y <= box.bottom
            """, arguments: ["cfi": cfi], as: Bool.self))
    }

    /// Pans a zoomed page to its bottom right, away from its first lines.
    private func panToTheEnd() async throws {
        _ = try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            fxl.scrollTop = fxl.scrollHeight
            fxl.scrollLeft = fxl.scrollWidth
            return true
            """, as: Bool.self)
    }

    /// Third review: going to a place on zoomed pages pans to it, rather than leaving the view where
    /// it was on the last page.
    @Test func aJumpOnZoomedPagesShowsWhereItGoes() async throws {
        _ = try await open("pdf-book.pdf")
        let cfi = try await cfi(line: 1, words: "Line 1")
        _ = await view.go(toFraction: 0.5)
        _ = await view.setZoom(.factor(4))
        try await panToTheEnd()
        #expect(!(try await isOnShow(cfi)))
        _ = await view.go(toCFI: cfi)
        #expect(try await isOnShow(cfi))
    }

    /// Third review: a search match picked on zoomed pages glows where the reader can see it.
    @Test func aMatchOnZoomedPagesIsOnShow() async throws {
        _ = try await open("pdf-book.pdf")
        _ = await view.setZoom(.factor(4))
        try await panToTheEnd()
        let outcome = try #require(await view.search("Sheet 9, page", limit: 500))
        let match = try #require(outcome.matches.first)
        _ = await view.go(toCFI: match.cfi)
        await view.flash(match.cfi, color: "#4aa3df")
        let flashing = try #require(try await view.call("return readmeBridge.flashing()", as: String.self))
        #expect(try await isOnShow(flashing))
    }

    /// The highlights drawn over `cfi`'s page, or -1 if it isn't on show.
    private func drawnOnPage(of cfi: String) async throws -> Int {
        try #require(try await view.call("""
            const view = document.querySelector('foliate-view'), fxl = view.renderer
            await new Promise(resolve => setTimeout(resolve, 100))
            const { index } = view.resolveNavigation(cfi)
            const page = fxl.getContents().find(c => c.index === index)
            return page?.overlayer ? page.overlayer.element.querySelectorAll('rect').length : -1
            """, arguments: ["cfi": cfi], as: Int.self))
    }

    /// Third review: a fixed-layout EPUB's highlight is drawn again when its page is shown again.
    @Test func aFixedLayoutEPUBsHighlightIsDrawnWhenItsPageComesBack() async throws {
        _ = try await open("fixed-layout.epub")
        let text = "tide came in"
        let cfi = try #require(try await view.call("""
            const view = document.querySelector('foliate-view')
            const [{ doc, index }] = view.renderer.getContents()
            const node = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT, { acceptNode: n => n.data.includes(text) ? 1 : 3 }).nextNode()
            const range = doc.createRange()
            range.setStart(node, node.data.indexOf(text))
            range.setEnd(node, node.data.indexOf(text) + text.length)
            return view.getCFI(index, range)
            """, arguments: ["text": text], as: String.self))
        await view.setHighlights([cfi], texts: [cfi: text], color: "#f2c744")
        #expect(try await drawnOnPage(of: cfi) > 0)
        _ = await view.go(toFraction: 0.9)
        _ = await view.go(toCFI: cfi)
        #expect(try await drawnOnPage(of: cfi) > 0)
    }
}
