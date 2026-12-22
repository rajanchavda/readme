import AppKit
import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// The sidebar's rows: reading order is the store's, and a row is chosen or removed by its highlight.
@MainActor
@Suite struct HighlightsSidebarTests {
    @Test func choosingAndRemovingARowHandsOverItsHighlight() {
        let sidebar = HighlightsSidebar(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        let one = Highlight(cfi: "epubcfi(/6/2!/4,/1:0,/1:4)", text: "one", fraction: 0.1)
        let two = Highlight(cfi: "epubcfi(/6/4!/4,/1:0,/1:4)", text: "two", fraction: 0.2)
        sidebar.show([one, two])
        var chosen: Highlight?
        var removed: Highlight?
        sidebar.onChoose = { chosen = $0 }
        sidebar.onRemove = { removed = $0 }
        sidebar.choose(row: 1)
        sidebar.remove(row: 0)
        #expect(chosen == two)
        #expect(removed == one)
        sidebar.choose(row: 5)
        #expect(chosen == two)
    }
}

/// Selecting words in the window, highlighting them, and finding them again.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct HighlightWindowTests {
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Words selected and not marked are put away when the page turns, by a key as by a click.
    @Test func aTurnPutsAnUnmarkedSelectionAway() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reader = ReaderWindowController(
            positions: PositionStore(directory: folder.appendingPathComponent("Positions")),
            library: LibraryStore(directory: folder))
        defer { reader.window?.close() }
        await reader.open(try fixture("long.epub"), at: nil)
        await reader.settled()
        let book = try #require(reader.book)
        _ = try await book.call("""
            const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
            let node = walker.nextNode()
            while (node && node.textContent.trim().length < 30) node = walker.nextNode()
            const range = doc.createRange(); range.setStart(node, 0); range.setEnd(node, 20)
            const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range)
            doc.dispatchEvent(new Event('pointerup'))
            return true
            """, as: Bool.self)
        await waitFor { reader.highlightBarMode != nil }
        #expect(reader.highlightBarMode == .add)

        reader.turn(.forward)
        await waitFor { reader.highlightBarMode == nil }
        #expect(reader.highlightBarMode == nil)
        var selected: Bool? = true
        for _ in 0..<100 where selected != false {
            selected = try await book.call("""
                return document.querySelector('foliate-view').renderer.getContents()
                    .some(({ doc }) => doc.getSelection()?.isCollapsed === false)
                """, as: Bool.self)
            if selected != false { try? await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(selected == false)
        #expect(book.highlightCFIs.isEmpty)
    }

    /// A PDF highlight whose CFI leads to other words (Task 5.3 of the PDF plan) is found by its own
    /// words when its page is drawn, and kept there.
    @Test func aPDFHighlightFoundByItsWordsIsSavedThere() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(directory: folder)
        let url = try fixture("pdf-book.pdf")
        let bookID = try await BookID.of(url)
        let cfiOf = """
            const fxl = document.querySelector('foliate-view').renderer
            await fxl.rendered
            const [{ doc, index }] = fxl.getContents()
            const span = [...doc.querySelectorAll('.textLayer span')].find(s => s.textContent.startsWith(line))
            const node = doc.createTreeWalker(span, NodeFilter.SHOW_TEXT).nextNode()
            const range = doc.createRange()
            range.setStart(node, node.data.indexOf(words))
            range.setEnd(node, node.data.indexOf(words) + words.length)
            return document.querySelector('foliate-view').getCFI(index, range)
            """
        var wrong: String?
        var right: String?
        do {
            let reader = ReaderWindowController(
                positions: PositionStore(directory: folder.appendingPathComponent("Positions")), library: library)
            await reader.open(url, at: nil)
            await reader.settled()
            let book = try #require(reader.book)
            wrong = try await book.call(cfiOf, arguments: ["line": "Line 4", "words": "Line 4"], as: String.self)
            right = try await book.call(
                cfiOf, arguments: ["line": "Line 3", "words": "3 of sheet 1. The tide"], as: String.self)
            reader.window?.close()
        }
        let moved = try #require(wrong)
        await library.highlights.add(
            Highlight(cfi: moved, text: "3 of sheet 1. The tide", fraction: 0), bookID: bookID)

        let reader = ReaderWindowController(
            positions: PositionStore(directory: folder.appendingPathComponent("Positions")), library: library)
        defer { reader.window?.close() }
        await reader.open(url, at: nil)
        await reader.settled()
        var kept: [String] = []
        for _ in 0..<100 {
            kept = await library.highlights.highlights(bookID: bookID).map(\.cfi)
            if kept != [moved] { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let found = try #require(right)
        #expect(kept == [found])
        #expect(reader.book?.highlightCFIs == kept)
        reader.perform(.toggleHighlights)
        await waitFor { reader.isShowingHighlights }
        #expect(reader.highlightsShown.map(\.cfi) == kept)
    }

    @Test func highlightingASelectionKeepsItAndListsIt() async throws {
        let saved = ReaderSettings.store.data(forKey: ReaderSettings.key)
        defer { ReaderSettings.store.set(saved, forKey: ReaderSettings.key) }
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(directory: folder)
        let reader = ReaderWindowController(
            positions: PositionStore(directory: folder.appendingPathComponent("Positions")), library: library)
        defer { reader.window?.close() }
        await reader.open(try fixture("long.epub"), at: nil)
        await reader.settled()
        let book = try #require(reader.book)

        _ = try await book.call("""
            const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
            let node = walker.nextNode()
            while (node && node.textContent.trim().length < 30) node = walker.nextNode()
            const range = doc.createRange(); range.setStart(node, 0); range.setEnd(node, 20)
            const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range)
            doc.dispatchEvent(new Event('pointerup'))
            return true
            """, as: Bool.self)
        await waitFor { reader.highlightBarMode != nil }
        #expect(reader.highlightBarMode == .add)

        reader.pressHighlightBar()
        await waitFor { reader.highlightBarMode == nil && !book.highlightCFIs.isEmpty }
        #expect(reader.highlightBarMode == nil)
        #expect(book.highlightCFIs.count == 1)

        reader.perform(.toggleHighlights)
        await waitFor { reader.isShowingHighlights }
        #expect(reader.isShowingHighlights)
        #expect(reader.highlightsShown.count == 1)
        #expect(reader.highlightsShown.first?.text == "sail turned that men")

        // Opening the contents puts the highlights away.
        reader.perform(.toggleTOC)
        await reader.settled()
        #expect(!reader.isShowingHighlights)
    }
}
