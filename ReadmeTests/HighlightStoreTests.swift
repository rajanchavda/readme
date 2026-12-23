import AppKit
import Foundation
import Testing
@testable import Readme

private func mark(_ cfi: String, fraction: Double, text: String = "some words",
                  color: HighlightColor = .yellow) -> Highlight {
    Highlight(cfi: cfi, text: text, chapterTitle: "Chapter 1", fraction: fraction, color: color)
}

private final class HighlightFixtures {}

@Suite struct HighlightStoreTests {
    @Test func roundTripInReadingOrder() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        #expect(await store.highlights(bookID: "book").isEmpty)
        let late = mark("epubcfi(/6/8!/4,/1:0,/1:4)", fraction: 0.6)
        let early = mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1)
        await store.add(late, bookID: "book")
        await store.add(early, bookID: "book")
        #expect(await store.highlights(bookID: "book").map(\.cfi) == [early.cfi, late.cfi])
        #expect(await store.highlights(bookID: "other").isEmpty)
    }

    @Test func survivesRestart() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1)
        await HighlightStore(directory: folder).add(one, bookID: "book")
        let loaded = await HighlightStore(directory: folder).highlights(bookID: "book")
        #expect(loaded.map(\.id) == [one.id])
        #expect(loaded.first?.text == "some words")
    }

    @Test func samePassageIsKeptOnce() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1), bookID: "book")
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1), bookID: "book")
        #expect(await store.highlights(bookID: "book").count == 1)
    }

    @Test func aMovedHighlightKeepsItsNewPlace() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        let one = mark("epubcfi(/6/2!/4/4/2,/1:0,/1:4)", fraction: 0.1)
        let two = mark("epubcfi(/6/4!/4/4/2,/1:0,/1:4)", fraction: 0.2)
        await store.add(one, bookID: "book")
        await store.add(two, bookID: "book")
        await store.move(from: one.cfi, to: "epubcfi(/6/2!/4/4/6,/1:0,/1:4)", bookID: "book")
        let kept = await HighlightStore(directory: folder).highlights(bookID: "book")
        #expect(kept.map(\.cfi) == ["epubcfi(/6/2!/4/4/6,/1:0,/1:4)", two.cfi])
        #expect(kept.first?.id == one.id)
        #expect(kept.first?.text == one.text)
    }

    @Test func aHighlightMovedOntoAnotherIsKeptOnce() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        let one = mark("epubcfi(/6/2!/4/4/2,/1:0,/1:4)", fraction: 0.1)
        let two = mark("epubcfi(/6/2!/4/4/6,/1:0,/1:4)", fraction: 0.1)
        await store.add(one, bookID: "book")
        await store.add(two, bookID: "book")
        await store.move(from: one.cfi, to: two.cfi, bookID: "book")
        #expect(await store.highlights(bookID: "book").map(\.id) == [two.id])
    }

    @Test func removeTakesOutOne() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        let one = mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1)
        let two = mark("epubcfi(/6/4!/4,/1:0,/1:4)", fraction: 0.2)
        await store.add(one, bookID: "book")
        await store.add(two, bookID: "book")
        await store.remove(id: one.id, bookID: "book")
        #expect(await store.highlights(bookID: "book").map(\.id) == [two.id])
    }

    @Test func removeBookDeletesItsFile() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1), bookID: "book")
        await store.remove(bookID: "book")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func corruptFileIsIgnored() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1), bookID: "book")
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try Data("not json".utf8).write(to: file)
        }
        #expect(await store.highlights(bookID: "book").isEmpty)
    }

    @Test func aHighlightFromBeforeColoursIsYellow() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try #require(Bundle(for: HighlightFixtures.self).url(forResource: "Fixtures", withExtension: nil))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: root.appendingPathComponent("Golden/highlights.json"), to: folder.appendingPathComponent("book.json"))
        let store = HighlightStore(directory: folder)
        let old = await store.highlights(bookID: "book")
        #expect(old.count == 2)
        #expect(old.allSatisfy { $0.colorName == nil && $0.color == .yellow })
        await store.add(mark("epubcfi(/6/20!/4,/1:0,/1:4)", fraction: 0.9), bookID: "book")
        #expect(await store.highlights(bookID: "book").count == 3)
    }

    @Test func aColourSurvivesARestart() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1, color: .pink)
        await HighlightStore(directory: folder).add(one, bookID: "book")
        #expect(await HighlightStore(directory: folder).highlights(bookID: "book").map(\.color) == [.pink])
        let file = try String(contentsOf: folder.appendingPathComponent("book.json"), encoding: .utf8)
        #expect(file.contains(#""color":"pink""#))
    }

    @Test func anUnknownColourIsKept() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1, color: .pink), bookID: "book")
        let place = folder.appendingPathComponent("book.json")
        try String(contentsOf: place, encoding: .utf8).replacingOccurrences(of: #""pink""#, with: #""purple""#)
            .write(to: place, atomically: true, encoding: .utf8)
        #expect(await store.highlights(bookID: "book").map(\.color) == [.yellow])
        await store.add(mark("epubcfi(/6/4!/4,/1:0,/1:4)", fraction: 0.2), bookID: "book")
        #expect(try String(contentsOf: place, encoding: .utf8).contains(#""color":"purple""#))
    }

    @Test func recolorChangesOnlyThatOne() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1), bookID: "book")
        await store.add(mark("epubcfi(/6/4!/4,/1:0,/1:4)", fraction: 0.2, color: .green), bookID: "book")
        let before = await store.highlights(bookID: "book")
        await store.recolor(id: before[0].id, to: .blue, bookID: "book")
        var expected = before
        expected[0].color = .blue
        let after = await store.highlights(bookID: "book")
        #expect(after == expected)
        #expect(after.map(\.color) == [.blue, .green])
    }

    @Test func mergeKeepsTheColourAlreadyHere() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1, color: .green), bookID: "book")
        let incoming = mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1, color: .pink)
        #expect(await store.merge([incoming], bookID: "book") == 0)
        #expect(await store.highlights(bookID: "book").map(\.color) == [.green])
    }

    @Test func aMoveKeepsTheColour() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HighlightStore(directory: folder)
        let free = "epubcfi(/6/2!/4/4/6,/1:0,/1:4)", taken = "epubcfi(/6/4!/4,/1:0,/1:4)"
        await store.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1, color: .blue), bookID: "book")
        await store.add(mark(taken, fraction: 0.2, color: .pink), bookID: "book")
        await store.move(from: "epubcfi(/6/2!/4,/1:0,/1:4)", to: free, bookID: "book")
        #expect(await store.highlights(bookID: "book").map(\.color) == [.blue, .pink])
        await store.move(from: free, to: taken, bookID: "book")
        #expect(await store.highlights(bookID: "book").map(\.color) == [.pink])
    }

    @Test func everyShadeIsItsOwn() {
        for theme in [Theme.paper, .sepia, .night] {
            #expect(Set(HighlightColor.allCases.map { $0.hex(theme) }).count == 4)
        }
        #expect(HighlightColor.yellow.hex(.sepia) == "#e39a00")
        #expect(HighlightColor.allCases.map(\.title) == ["Yellow", "Green", "Blue", "Pink"])
    }

    @MainActor
    @Test func removingABookDeletesItsHighlights() async throws {
        let folder = try positionsFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(directory: folder)
        library.add(Book(
            id: "book", title: "T", author: "A", fileName: "book.epub", hasCover: false, addedAt: Date(),
            lastReadAt: nil, chapterTitle: nil, chapterMinutesLeft: nil))
        await library.highlights.add(mark("epubcfi(/6/2!/4,/1:0,/1:4)", fraction: 0.1), bookID: "book")
        library.remove(id: "book")
        await library.removed()
        #expect(await library.highlights.highlights(bookID: "book").isEmpty)
    }

    @MainActor
    @Test func barStaysInsideAndAboveTheWords() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        for mode in [HighlightBar.Mode.add, .edit(.green)] {
            func frame(_ x: CGFloat, _ y: CGFloat, width: CGFloat = 100) -> CGRect {
                HighlightBar.frame(for: CGRect(x: x, y: y, width: width, height: 20), in: bounds, mode: mode)
            }
            let above = frame(400, 300)
            #expect(above.size == HighlightBar.size(mode))
            #expect(above.minY > 320)
            #expect(abs(above.midX - 450) < 1)
            #expect(frame(0, 300, width: 10).minX == 8)
            #expect(frame(990, 300, width: 10).maxX == 992)
            #expect(frame(400, 660).maxY <= 660)
        }
        #expect(HighlightBar.size(.add) == NSSize(width: 258, height: 30))
        #expect(HighlightBar.size(.edit(.blue)) == NSSize(width: 330, height: 30))
    }

    @MainActor
    @Test func keysOneToFourPickAColour() {
        #expect(["1", "2", "3", "4"].map { HighlightBar.color(forKey: $0, modifiers: []) }
                == [.yellow, .green, .blue, .pink])
        #expect(HighlightBar.color(forKey: "4", modifiers: [.capsLock, .numericPad]) == .pink)
        #expect(HighlightBar.color(forKey: "5", modifiers: []) == nil)
        #expect(HighlightBar.color(forKey: "0", modifiers: []) == nil)
        #expect(HighlightBar.color(forKey: "", modifiers: []) == nil)
        #expect(HighlightBar.color(forKey: "2", modifiers: [.command]) == nil)
        // On an AZERTY keyboard the top row's digits need Shift.
        #expect(HighlightBar.color(forKey: "2", modifiers: [.shift]) == .green)
        #expect(HighlightBar.color(forKey: "2", modifiers: [.shift, .command]) == nil)
    }

    /// The dots say what they are and which is the highlight's own.
    @MainActor
    @Test func theBarRingsTheHighlightsColour() {
        let bar = HighlightBar(frame: .zero)
        bar.show(.edit(.blue))
        #expect(bar.dots.map(\.isRinged) == [false, false, true, false])
        #expect(bar.dots.map { $0.accessibilityLabel() } == ["Yellow", "Green", "Blue", "Pink"])
        #expect(bar.dots.map(\.toolTip) == ["Yellow", "Green", "Blue", "Pink"])
        #expect(bar.isRemoveShown)
        bar.show(.add)
        #expect(bar.dots.allSatisfy { !$0.isRinged })
        #expect(!bar.isRemoveShown)
    }

    @MainActor
    @Test func bothBarsOfferAQuotePicture() {
        let bar = HighlightBar(frame: .zero)
        var pressed: [HighlightBar.Action] = []
        bar.onPress = { pressed.append($0) }
        for mode in [HighlightBar.Mode.add, .edit(.pink)] {
            bar.show(mode)
            #expect(!bar.quoteButton.isHidden)
            #expect(bar.quoteButton.frame.maxX <= HighlightBar.size(mode).width)
            #expect(bar.quoteButton.intrinsicContentSize.width <= bar.quoteButton.frame.width)
            bar.quoteButton.performClick(nil)
        }
        #expect(pressed == [.quote, .quote])
        #expect(bar.quoteButton.title == "Quote Picture…")
    }
}
