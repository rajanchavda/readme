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

    private func marks(_ colors: [HighlightColor]) -> [Highlight] {
        colors.enumerated().map { place, color in
            Highlight(cfi: "epubcfi(/6/\(place * 2 + 2)!/4,/1:0,/1:4)", text: "words \(place)", chapterTitle: "Loomings",
                      fraction: Double(place) / 10, color: color)
        }
    }

    private func sidebar(showing marks: [Highlight]) -> HighlightsSidebar {
        let sidebar = HighlightsSidebar(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        sidebar.show(marks)
        return sidebar
    }

    @Test func theFilterOffersOnlyColoursInUse() {
        #expect(HighlightFilter.used(in: marks([.pink, .yellow, .pink])) == [.yellow, .pink])
        let sidebar = sidebar(showing: marks([.pink, .yellow, .pink]))
        #expect(sidebar.isFilterShown)
        #expect(sidebar.filterColors == [.yellow, .pink])
    }

    @Test func oneColourNeedsNoFilter() {
        #expect(!sidebar(showing: marks([.yellow, .yellow])).isFilterShown)
        #expect(!sidebar(showing: []).isFilterShown)
    }

    @Test func aColourShowsOnlyItsRows() {
        let all = marks([.yellow, .pink, .green, .pink])
        let sidebar = sidebar(showing: all)
        var chosen: Highlight?
        var removed: Highlight?
        sidebar.onChoose = { chosen = $0 }
        sidebar.onRemove = { removed = $0 }
        sidebar.choose(filter: .pink)
        #expect(sidebar.highlights == [all[1], all[3]])
        sidebar.choose(row: 0)
        sidebar.remove(row: 0)
        #expect(chosen == all[1])
        #expect(removed == all[1])
        sidebar.choose(filter: nil)
        #expect(sidebar.highlights == all)
    }

    /// Review focus 5 of the highlight colours plan.
    @Test func losingTheLastOfAColourShowsAll() {
        let all = marks([.yellow, .pink, .green])
        let sidebar = sidebar(showing: all)
        sidebar.choose(filter: .pink)
        sidebar.show([all[0], all[2]])
        #expect(sidebar.filter == nil)
        #expect(sidebar.highlights == [all[0], all[2]])
    }

    @Test func theFilterStaysWhenTheListChanges() {
        let sidebar = sidebar(showing: marks([.yellow, .pink]))
        sidebar.choose(filter: .pink)
        let more = marks([.yellow, .pink, .pink])
        sidebar.show(more)
        #expect(sidebar.filter == .pink)
        #expect(sidebar.highlights == [more[1], more[2]])
        // Only pink is left: there's nothing to filter, and nothing hidden.
        sidebar.show(marks([.pink]))
        #expect(!sidebar.isFilterShown)
        #expect(sidebar.filter == nil)
        #expect(sidebar.highlights.count == 1)
    }

    @Test func aNewFilterStartsAtTheTopOfTheList() {
        let many = marks((0..<60).map { $0.isMultiple(of: 2) ? .yellow : .pink })
        let sidebar = sidebar(showing: many)
        sidebar.scroll(toRow: 55)
        #expect(!sidebar.isAtTop)
        sidebar.choose(filter: .pink)
        #expect(sidebar.isAtTop)
        sidebar.scroll(toRow: 25)
        sidebar.choose(filter: nil)
        #expect(sidebar.isAtTop)
    }

    @Test func theListStartsAtTheTopWhenTheFilterComesOrGoes() {
        let mixed = marks((0..<40).map { $0 == 0 ? .pink : .yellow })
        let sidebar = sidebar(showing: mixed)
        #expect(sidebar.isAtTop)
        sidebar.show(Array(mixed.dropFirst()))
        #expect(!sidebar.isFilterShown)
        #expect(sidebar.isAtTop)
        sidebar.show(mixed)
        #expect(sidebar.isFilterShown)
        #expect(sidebar.isAtTop)
    }

    @Test func aChangedListStaysWhereItWasScrolled() {
        let many = marks((0..<60).map { $0.isMultiple(of: 2) ? .yellow : .pink })
        let sidebar = sidebar(showing: many)
        sidebar.scroll(toRow: 40)
        sidebar.show(Array(many.dropLast()))
        #expect(!sidebar.isAtTop)
    }

    @Test func aRowSaysItsColour() {
        let sidebar = sidebar(showing: marks([.pink]))
        #expect(sidebar.rowLabel(0) == "Pink highlight, words 0, Loomings")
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

    // MARK: Colours

    /// Runs `body` with a reader open on the long book, keeping the reader's settings as they were.
    private func withReader(
        _ body: @MainActor (ReaderWindowController, BookWebView, HighlightStore, _ bookID: String) async throws -> Void
    ) async throws {
        let saved = ReaderSettings.store.data(forKey: ReaderSettings.key)
        defer { ReaderSettings.store.set(saved, forKey: ReaderSettings.key) }
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(directory: folder)
        let url = try fixture("long.epub")
        let reader = ReaderWindowController(
            positions: PositionStore(directory: folder.appendingPathComponent("Positions")), library: library)
        defer { reader.window?.close() }
        await reader.open(url, at: nil)
        await reader.settled()
        use(.paper, in: reader)
        await reader.settled()
        try await body(reader, try #require(reader.book), library.highlights, try await BookID.of(url))
    }

    private func use(_ theme: ThemeChoice, in reader: ReaderWindowController) {
        var settings = reader.settings
        settings.theme = theme
        reader.change(settings)
    }

    private func select(_ start: Int, _ end: Int, in reader: ReaderWindowController) async throws {
        _ = try await reader.book?.call("""
            const doc = document.querySelector('foliate-view').renderer.getContents()[0].doc
            const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
            let node = walker.nextNode()
            while (node && node.textContent.trim().length < 30) node = walker.nextNode()
            const range = doc.createRange(); range.setStart(node, start); range.setEnd(node, end)
            const selection = doc.getSelection(); selection.removeAllRanges(); selection.addRange(range)
            doc.dispatchEvent(new Event('pointerup'))
            return true
            """, arguments: ["start": start, "end": end], as: Bool.self)
        await waitFor { reader.highlightBarMode != nil }
    }

    private func fills(_ book: BookWebView) async throws -> [String] {
        try await book.call("""
            const { overlayer } = document.querySelector('foliate-view').renderer.getContents()[0]
            return [...overlayer.element.querySelectorAll('g')].map(g => g.getAttribute('fill')).sort()
            """, as: [String].self) ?? []
    }

    /// Marks words in `color` and waits until the window knows.
    private func mark(
        _ color: HighlightColor, in reader: ReaderWindowController, _ store: HighlightStore, _ bookID: String
    ) async throws -> Highlight {
        try await select(0, 20, in: reader)
        #expect(reader.highlightBarMode == .add)
        reader.pressHighlightBar(.color(color))
        await waitFor { reader.bookHighlights.count == 1 }
        return try #require(await store.highlights(bookID: bookID).first)
    }

    private let spot = CGRect(x: 200, y: 200, width: 80, height: 20)

    @Test func aSelectionIsMarkedInTheColourPressed() async throws {
        try await withReader { reader, book, store, bookID in
            let kept = try await mark(.green, in: reader, store, bookID)
            #expect(kept.color == .green)
            #expect(book.highlightColors == [kept.cfi: HighlightColor.green.hex(.paper)])
            #expect(try await fills(book) == [HighlightColor.green.hex(.paper)])
        }
    }

    @Test func aHighlightChangesColour() async throws {
        try await withReader { reader, book, store, bookID in
            let first = try await mark(.green, in: reader, store, bookID)
            book.onHighlightClicked?(first.cfi, spot)
            #expect(reader.highlightBarMode == .edit(.green))
            reader.pressHighlightBar(.color(.pink))
            #expect(reader.highlightBarMode == nil)
            await waitFor { reader.bookHighlights.first?.color == .pink }
            let kept = await store.highlights(bookID: bookID)
            #expect(kept.map(\.id) == [first.id])
            #expect(kept.map(\.color) == [.pink])
            #expect(try await fills(book) == [HighlightColor.pink.hex(.paper)])
            // Selecting exactly its words is the same as clicking it.
            try await select(0, 20, in: reader)
            #expect(reader.highlightBarMode == .edit(.pink))
            reader.pressHighlightBar(.remove)
            await waitFor { reader.bookHighlights.isEmpty }
            #expect(await store.highlights(bookID: bookID).isEmpty)
            #expect(book.highlightColors.isEmpty)
        }
    }

    @Test func pressingItsOwnColourOnlyClosesTheBar() async throws {
        try await withReader { reader, book, store, bookID in
            let first = try await mark(.blue, in: reader, store, bookID)
            book.onHighlightClicked?(first.cfi, spot)
            reader.pressHighlightBar(.color(.blue))
            #expect(reader.highlightBarMode == nil)
            await reader.settled()
            #expect(await store.highlights(bookID: bookID) == [first])
        }
    }

    /// Review focus 2 of the highlight colours plan.
    @Test func aThemeChangeRightAfterMarkingUsesTheNewShade() async throws {
        try await withReader { reader, book, store, bookID in
            try await select(0, 20, in: reader)
            reader.pressHighlightBar(.color(.yellow))
            use(.sepia, in: reader)
            await waitFor { reader.bookHighlights.count == 1 && book.highlightColors.values.first == "#e39a00" }
            await reader.settled()
            #expect(Array(book.highlightColors.values) == [HighlightColor.yellow.hex(.sepia)])
            #expect(try await fills(book) == [HighlightColor.yellow.hex(.sepia)])
        }
    }

    @Test func anotherBookStartsAtAll() async throws {
        try await withReader { reader, book, store, bookID in
            let first = try await mark(.pink, in: reader, store, bookID)
            await store.add(Highlight(cfi: "epubcfi(/6/8!/4,/1:0,/1:4)", text: "more", fraction: 0.5, color: .blue),
                            bookID: bookID)
            reader.perform(.toggleHighlights)
            await waitFor { reader.highlightsShown.count == 2 }
            reader.filterHighlights(by: .pink)
            #expect(reader.highlightsShown.map(\.id) == [first.id])
            // Closing and showing it again keeps the choice.
            reader.perform(.toggleHighlights)
            reader.perform(.toggleHighlights)
            await waitFor { reader.isShowingHighlights }
            await reader.settled()
            #expect(reader.highlightFilter == .pink)
            await reader.open(try fixture("search.epub"), at: nil)
            await reader.settled()
            #expect(reader.highlightFilter == nil)
        }
    }

    /// A key picks a colour while the bar shows, and nothing once it's gone.
    @Test func aNumberKeyPicksAColour() async throws {
        try await withReader { reader, book, store, bookID in
            @MainActor func press(_ key: String, code: UInt16, isRepeat: Bool = false) throws -> Bool {
                let window = try #require(reader.window)
                return reader.handle(try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: isRepeat, keyCode: code)))
            }
            #expect(try !press("3", code: 20))
            try await select(0, 20, in: reader)
            #expect(try press("3", code: 20, isRepeat: true))
            #expect(reader.highlightBarMode == .add)
            #expect(try press("3", code: 20))
            await waitFor { reader.bookHighlights.count == 1 }
            #expect(await store.highlights(bookID: bookID).map(\.color) == [.blue])
        }
    }

    // MARK: Quote pictures

    @Test func selectedWordsMakeAPicture() async throws {
        try await withReader { reader, book, store, bookID in
            try await select(0, 20, in: reader)
            reader.pressHighlightBar(.quote)
            let model = try #require(reader.quoteModel)
            #expect(reader.window?.attachedSheet != nil)
            #expect(model.quote.text == "sail turned that men")
            #expect(model.quote.color == nil)
            #expect(reader.highlightBarMode == nil)
            // A second press can't put a second sheet up.
            reader.pressHighlightBar(.quote)
            #expect(reader.quoteModel === model)
            reader.closeQuote()
            #expect(reader.quoteModel == nil)
            #expect(reader.window?.attachedSheet == nil)
            #expect(await store.highlights(bookID: bookID).isEmpty)
        }
    }

    @Test func aHighlightMakesAPictureInTheReadersThemeAndFont() async throws {
        try await withReader { reader, book, store, bookID in
            let kept = try await mark(.green, in: reader, store, bookID)
            var settings = reader.settings
            settings.theme = .sepia
            settings.font = .literata
            reader.change(settings)
            await reader.settled()
            book.onHighlightClicked?(kept.cfi, spot)
            reader.pressHighlightBar(.quote)
            let model = try #require(reader.quoteModel)
            #expect(model.quote.text == kept.text)
            #expect(model.quote.color == .green)
            #expect(model.look == QuoteLook(theme: .sepia, shape: .square, showsColor: true, font: .literata))
            // The sheet's theme is its own.
            model.look.theme = .night
            #expect(reader.theme == .sepia)
            reader.closeQuote()
            #expect(await store.highlights(bookID: bookID).map(\.color) == [.green])
        }
    }

    /// Review focus 3 of the Quote Picture plan.
    @Test func keysStayInTheQuoteSheet() async throws {
        try await withReader { reader, book, store, bookID in
            try await select(0, 20, in: reader)
            reader.pressHighlightBar(.quote)
            let sheet = try #require(reader.window?.attachedSheet)
            let page = reader.location?.fraction
            for (key, code) in [("\u{F703}", UInt16(124)), (" ", 49), ("2", 19)] {
                for window in [try #require(reader.window), sheet] {
                    let event = try #require(NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: key,
                        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                    #expect(!reader.handle(event))
                }
            }
            // Nor does the menu bar reach the book.
            reader.perform(.toggleTOC)
            #expect(!reader.isShowingContents)
            await reader.settled()
            #expect(reader.location?.fraction == page)
            #expect(await store.highlights(bookID: bookID).isEmpty)
            reader.closeQuote()
        }
    }

    /// An import that has a question to ask isn't dropped because the sheet is up.
    @Test func anImportsQuestionTakesTheSheetsPlace() async throws {
        try await withReader { reader, book, store, bookID in
            try await select(0, 20, in: reader)
            reader.pressHighlightBar(.quote)
            let sheet = try #require(reader.window?.attachedSheet)
            let asking = Task { await reader.askImportChoice(existing: 1, total: 2) }
            await waitFor { reader.window?.attachedSheet.map { $0 !== sheet } ?? false }
            #expect(reader.quoteModel == nil)
            let question = try #require(reader.window?.attachedSheet)
            #expect(question !== sheet)
            if question === sheet { reader.closeQuote() }
            else { reader.window?.endSheet(question, returnCode: .alertFirstButtonReturn) }
            #expect(await asking.value == .keepMine)
        }
    }

    @Test func thePictureUsesEditedDetails() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(directory: folder)
        let url = try fixture("long.epub")
        let id = try await BookID.of(url)
        library.add(Book(
            id: id, title: "lng", author: nil, fileName: "\(id).epub", hasCover: false, addedAt: Date(),
            lastReadAt: nil, chapterTitle: nil, chapterMinutesLeft: nil))
        let reader = ReaderWindowController(
            positions: PositionStore(directory: folder.appendingPathComponent("Positions")), library: library)
        defer { reader.window?.close() }
        await reader.open(url, at: nil)
        await reader.settled()
        #expect(library.editDetails(id: id, title: "The Long Book", author: "A. Writer"))
        try await select(0, 20, in: reader)
        reader.pressHighlightBar(.quote)
        #expect(reader.quoteModel?.quote.title == "The Long Book")
        #expect(reader.quoteModel?.quote.author == "A. Writer")
        reader.closeQuote()
    }
}
