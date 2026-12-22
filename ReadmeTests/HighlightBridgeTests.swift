import AppKit
import Foundation
import Testing
import WebKit
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// Drives the real page: selects words in the book's own document and sees what the app hears.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct HighlightBridgeTests {
    let window: NSWindow
    let view: BookWebView

    init() {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = BookWebView(frame: frame)
        window.contentView = view
    }

    private static let doc = "document.querySelector('foliate-view').renderer.getContents()[0].doc"

    /// Selects the first twenty characters of the first real text and lets go of the mouse.
    private func selectFirstWords() async throws {
        _ = try await view.call("""
            const doc = \(Self.doc)
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
            let node = walker.nextNode()
            while (node && node.textContent.trim().length < 30) node = walker.nextNode()
            const range = doc.createRange()
            range.setStart(node, 0)
            range.setEnd(node, 20)
            const selection = doc.defaultView.getSelection()
            selection.removeAllRanges()
            selection.addRange(range)
            doc.dispatchEvent(new Event('pointerup'))
            return true
            """, as: Bool.self)
    }

    private func marks() async throws -> Int {
        try await view.call(
            "return \(Self.doc.replacingOccurrences(of: ".doc", with: ".overlayer.element")).querySelectorAll('g').length",
            as: Int.self) ?? -1
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func selectingWordsReportsThem() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        try await selectFirstWords()
        await waitFor { heard != nil }
        let info = try #require(heard)
        #expect(info.cfi.contains(","))
        #expect(!info.text.isEmpty)
        #expect(info.rect.width > 0)
        #expect((0...1).contains(info.fraction))
    }

    /// The colours of the marks on the page, sorted.
    private func fills() async throws -> [String] {
        try await view.call("""
            const overlay = \(Self.doc.replacingOccurrences(of: ".doc", with: ".overlayer.element"))
            return [...overlay.querySelectorAll('g')].map(g => g.getAttribute('fill')).sort()
            """, as: [String].self) ?? []
    }

    /// The CFI of the characters from `start` to `end` of the first real text.
    private func cfi(_ start: Int, _ end: Int) async throws -> String {
        try #require(try await view.call("""
            const view = document.querySelector('foliate-view')
            const { doc, index } = view.renderer.getContents()[0]
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
            let node = walker.nextNode()
            while (node && node.textContent.trim().length < 30) node = walker.nextNode()
            const range = doc.createRange()
            range.setStart(node, start)
            range.setEnd(node, end)
            return view.getCFI(index, range)
            """, arguments: ["start": start, "end": end], as: String.self))
    }

    @Test func eachHighlightIsDrawnInItsOwnColour() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        let one = try await cfi(0, 8), two = try await cfi(12, 20)
        await view.setHighlights([one, two], colors: [one: "#4fb36a", two: "#e8618c"])
        #expect(try await fills() == ["#4fb36a", "#e8618c"])
        #expect(view.highlightColors == [one: "#4fb36a", two: "#e8618c"])
        await view.removeHighlight(one)
        #expect(try await fills() == ["#e8618c"])
        #expect(view.highlightColors == [two: "#e8618c"])
    }

    @Test func addingAMarkedPassageAgainRecoloursIt() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        let one = try await cfi(0, 8)
        await view.addHighlight(one, color: "#f2c744")
        await view.addHighlight(one, color: "#3d8fd1")
        #expect(try await fills() == ["#3d8fd1"])
        #expect(view.highlightCFIs == [one])
    }

    @Test func collapsedSelectionIsReportedAsNone() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        try await selectFirstWords()
        var events: [Bool] = []
        view.onSelection = { events.append($0 != nil) }
        await view.clearSelection()
        await waitFor { events.contains(false) }
        #expect(events.contains(false))
    }

    @Test func addedHighlightIsDrawnAndRemovable() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        try await selectFirstWords()
        await waitFor { heard != nil }
        let cfi = try #require(heard).cfi
        #expect(try await marks() == 0)
        await view.addHighlight(cfi)
        #expect(try await marks() == 1)
        await view.removeHighlight(cfi)
        #expect(try await marks() == 0)
    }

    @Test func highlightsGivenBeforeOpenAreDrawnOnOpen() async throws {
        let url = try fixture("long.epub")
        _ = try await view.open(url, at: nil)
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        try await selectFirstWords()
        await waitFor { heard != nil }
        let cfi = try #require(heard).cfi

        let other = BookWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let second = NSWindow(contentRect: other.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        second.isReleasedWhenClosed = false
        second.contentView = other
        await other.setHighlights([cfi], color: "#f2c744")
        _ = try await other.open(url, at: nil)
        await other.settle()
        let drawn = try await other.call(
            "return document.querySelector('foliate-view').renderer.getContents()[0].overlayer.element.querySelectorAll('g').length",
            as: Int.self)
        #expect(drawn == 1)
    }

    @Test func clickingAHighlightIsReported() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        try await selectFirstWords()
        await waitFor { heard != nil }
        let info = try #require(heard)
        await view.addHighlight(info.cfi)
        var clicked: String?
        view.onHighlightClicked = { cfi, _ in clicked = cfi }
        _ = try await view.call("""
            const doc = \(Self.doc)
            const p = doc.querySelector('p').getBoundingClientRect()
            doc.dispatchEvent(new MouseEvent('click', { clientX: p.left + 2, clientY: p.top + 2, bubbles: true }))
            return true
            """, as: Bool.self)
        await waitFor { clicked != nil }
        #expect(clicked == info.cfi)
    }

    /// An edge click on a highlight shows it, so the app mustn't turn the page for it too.
    @Test func aHighlightTakesItsClick() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        var heard: BookWebView.SelectionInfo?
        view.onSelection = { heard = $0 ?? heard }
        try await selectFirstWords()
        await waitFor { heard != nil }
        let info = try #require(heard)
        let point = { (x: Double, y: Double) in
            NSPoint(x: x, y: self.view.isFlipped ? y : self.view.bounds.height - y)
        }
        let middle = point(info.rect.midX, info.rect.midY)
        let below = point(info.rect.midX, info.rect.maxY + 200)
        // While words are selected, a click anywhere only puts them away.
        #expect(await view.spot(at: below).value == .own)
        await view.clearSelection()
        #expect(await view.spot(at: middle).value == .text)
        await view.addHighlight(info.cfi)
        #expect(await view.spot(at: middle).value == .own)
        #expect(await view.spot(at: below).value != .own)
        // No bridge, a script error or a stray answer leaves the page alone.
        #expect(BookWebView.spot(fromReply: nil) == .own)
        #expect(BookWebView.spot(fromReply: #"{"value":null}"#) == .own)
        #expect(BookWebView.spot(fromReply: #"{"value":"blank"}"#) == .blank)
    }
}
