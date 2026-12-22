import AppKit
import Combine
import Foundation
import Testing
@testable import Readme

/// Putting a badly labelled book's title and author right.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct BookDetailsTests {
    private func messy(_ id: String = "whale") -> Book {
        Book(
            id: id, title: "moby_dick_FINAL_v2", author: "unknown", fileName: "\(id).epub", hasCover: false,
            addedAt: Date(timeIntervalSince1970: 1), lastReadAt: Date(timeIntervalSince1970: 5), chapterTitle: "Loomings",
            chapterMinutesLeft: 12, pinnedAt: Date(timeIntervalSince1970: 3), progress: 0.4,
            finishedAt: Date(timeIntervalSince1970: 4))
    }

    @Test func detailsAreTrimmedAndNeedATitle() {
        #expect(EditedDetails(title: "  Moby-Dick ", author: " Herman Melville\n")?.title == "Moby-Dick")
        #expect(EditedDetails(title: "  Moby-Dick ", author: " Herman Melville\n")?.author == "Herman Melville")
        let noAuthor = EditedDetails(title: "Moby-Dick", author: "  ")
        #expect(noAuthor != nil)
        #expect(noAuthor?.author == nil)
        #expect(EditedDetails(title: " \n", author: "Herman Melville") == nil)
    }

    @Test func editingChangesOnlyTheTitleAndAuthor() async throws {
        let folder = try libraryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        let sea = try #require(store.createCollection(name: "The Sea"))
        var book = messy()
        book.collectionIDs = [sea.id]
        store.add(book)
        #expect(store.editDetails(id: book.id, title: " Moby-Dick ", author: "Herman Melville"))
        var expected = book
        expected.title = "Moby-Dick"
        expected.author = "Herman Melville"
        #expect(store.book(id: book.id) == expected)
        await store.saved()
        #expect(LibraryStore(directory: folder).book(id: book.id) == expected)
        #expect(store.editDetails(id: book.id, title: "Moby-Dick", author: " "))
        #expect(store.book(id: book.id)?.author == nil)
    }

    @Test func anEmptyTitleOrAnUnknownBookChangesNothing() throws {
        let folder = try libraryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        let book = messy()
        store.add(book)
        #expect(!store.editDetails(id: "whale", title: "  ", author: "Herman Melville"))
        #expect(!store.editDetails(id: "gone", title: "Moby-Dick", author: ""))
        #expect(store.books == [book])
    }

    @Test func savingTheSameDetailsChangesNothing() throws {
        let folder = try libraryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        store.add(messy())
        var changes = 0
        let watching = store.$books.dropFirst().sink { _ in changes += 1 }
        defer { watching.cancel() }
        #expect(store.editDetails(id: "whale", title: "moby_dick_FINAL_v2 ", author: "unknown"))
        #expect(changes == 0)
    }

    /// The window's title is what the Window menu and Mission Control call it.
    @Test func theOpenBooksWindowTakesTheNewTitle() async throws {
        let folder = try libraryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "BookDetailsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let positions = PositionStore(directory: folder.appendingPathComponent("Positions", isDirectory: true))
        let library = LibraryStore(directory: folder, positions: positions)
        let open = try await shelve("no-cover.epub", in: library)
        let other = try await shelve("long.epub", in: library)
        let reader = ReaderWindowController(defaults: defaults, positions: positions, library: library)
        defer { reader.window?.close() }
        reader.window?.setFrameAutosaveName("")
        await reader.open(open)
        await reader.settled()
        #expect(reader.window?.title == "no-cover.epub")
        reader.showLibrary(animated: false)
        library.editDetails(id: open.id, title: "Walden", author: "Henry David Thoreau")
        #expect(reader.window?.title == "Walden")
        library.editDetails(id: other.id, title: "Emma", author: "Jane Austen")
        #expect(reader.window?.title == "Walden")
    }
}
