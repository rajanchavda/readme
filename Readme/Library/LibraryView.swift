import SwiftUI

/// The bookshelf: the current book on its own shelf, the rest below, and a drop target for new ones.
struct LibraryView: View {
    @ObservedObject var library: LibraryStore
    let importer: BookImporter
    let onOpen: (Book) -> Void
    /// The books picked out on the shelf, and what exporting them does.
    @ObservedObject var selection: ShelfSelection
    let onExport: ([Book]) -> Void
    /// Library bundles dropped on the shelf, which are imported rather than added as books.
    let onBundles: ([URL]) -> Void
    /// What's being looked for on the shelf.
    @ObservedObject var search: ShelfSearch
    /// Which collection the shelf shows.
    @ObservedObject var collections: ShelfCollections

    @StateObject private var drops: ShelfDrops
    @State private var targeted = false
    @State private var scrollerWidth = Self.reservedScrollerWidth()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(library: LibraryStore, importer: BookImporter, onOpen: @escaping (Book) -> Void) {
        self.init(library: library, importer: importer, onOpen: onOpen, previewing: [])
    }

    /// With notices the app can add to, as it does when a book on the shelf won't open.
    init(
        library: LibraryStore, importer: BookImporter, drops: ShelfDrops, selection: ShelfSelection = ShelfSelection(),
        search: ShelfSearch = ShelfSearch(), collections: ShelfCollections = ShelfCollections(),
        onOpen: @escaping (Book) -> Void, onExport: @escaping ([Book]) -> Void = { _ in },
        onBundles: @escaping ([URL]) -> Void = { _ in }
    ) {
        self.library = library
        self.importer = importer
        self.onOpen = onOpen
        self.selection = selection
        self.onExport = onExport
        self.onBundles = onBundles
        self.search = search
        self.collections = collections
        _drops = StateObject(wrappedValue: drops)
    }

    /// Where a failure message can be put on the shelf to see how it looks.
    init(library: LibraryStore, importer: BookImporter, onOpen: @escaping (Book) -> Void, previewing: [ImportError]) {
        self.library = library
        self.importer = importer
        self.onOpen = onOpen
        selection = ShelfSelection()
        onExport = { _ in }
        onBundles = { _ in }
        search = ShelfSearch()
        collections = ShelfCollections()
        let drops = ShelfDrops(importAll: { await importer.importAll($0) })
        if !previewing.isEmpty { drops.showForPreview(previewing) }
        _drops = StateObject(wrappedValue: drops)
    }

    var body: some View {
        GeometryReader { geometry in
            // A legacy scroller keeps its width even when hidden, which would leave the shelves short of
            // the window's edge. The scroll view is made that much wider and the excess is clipped away.
            ScrollView(.vertical) {
                Shelves(
                    library: library, query: search.query, filter: filter, size: geometry.size, animation: settle,
                    selection: selection,
                    onOpen: onOpen,
                    onRemove: { library.remove(id: $0.id) }, onExport: onExport
                )
                // Clear of the chip row, when there is one, with room for the first cover to lift.
                .padding(.top, ShelfCollections.showsChipRow(library) ? 36 : 0)
                .frame(minHeight: geometry.size.height, alignment: .top)
                // A click on the shelf itself, not on a book, puts the selection down.
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { selection.clear() })
            }
            .scrollIndicators(.hidden)
            .frame(width: geometry.size.width + scrollerWidth, alignment: .leading)
            .frame(width: geometry.size.width, alignment: .leading)
            .clipped()
        }
        .background(LinearGradient(colors: [ShelfStyle.top, ShelfStyle.bottom], startPoint: .top, endPoint: .bottom))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(ShelfStyle.text.opacity(targeted ? 0.45 : 0), lineWidth: 2)
                .padding(8)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.15), value: targeted)
        }
        .overlay(alignment: .top) {
            if let line = emptyLine {
                Text(line)
                    .font(ShelfStyle.body(16, italic: true))
                    .foregroundStyle(ShelfStyle.text)
                    .multilineTextAlignment(.center)
                    .padding(.top, 80)
                    .padding(.horizontal, 40)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if ShelfCollections.showsChipRow(library) {
                GeometryReader { geometry in
                    CollectionChips(library: library, collections: collections, available: chipRoom(geometry.size.width))
                        .padding(.top, 12)
                        .padding(.leading, ChipRowLayout.leading)
                }
                .animation(reduceMotion ? nil : ShelfStyle.lift, value: search.isOpen)
            }
        }
        .overlay(alignment: .topTrailing) {
            ShelfSearchField(search: search) {
                let found = Shelves.found(library, query: search.query, filter: filter)
                if found.count == 1 { onOpen(found[0]) }
            }
            .padding(.top, 12)
            .padding(.trailing, 20)
        }
        .overlay(alignment: .bottom) {
            NoticeView(lines: drops.lines, adding: drops.adding, working: drops.working)
                .padding(.bottom, 40)
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.25), value: drops.lines)
        .animation(.easeOut(duration: 0.25), value: drops.adding)
        .animation(.easeOut(duration: 0.25), value: drops.working)
        .environment(\.colorScheme, .dark)
        .onChange(of: filter) { collections.settle(in: library) }
        .environmentObject(collections)
        .sheet(item: $collections.sheet) { sheet in
            CollectionNameSheet(sheet: sheet, library: library)
        }
        .sheet(item: $collections.editing) { book in
            BookDetailsSheet(book: book, library: library)
        }
        .alert(
            deleteText?.title ?? "", isPresented: confirmingDelete, presenting: collections.confirmingDelete
        ) { id in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { collections.delete(id, from: library) }
        } message: { _ in
            Text(deleteText?.message ?? "")
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            let (books, bundles) = Self.split(files)
            if !bundles.isEmpty { onBundles(bundles) }
            if !books.isEmpty { Task { await drops.add(books) } }
            return true
        } isTargeted: { targeted = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerWidth = Self.reservedScrollerWidth()
        }
    }

    /// Library bundles apart from everything else, which is taken for books.
    static func split(_ urls: [URL]) -> (books: [URL], bundles: [URL]) {
        let isBundle = { (url: URL) in url.pathExtension.lowercased() == "readmelibrary" }
        return (urls.filter { !isBundle($0) }, urls.filter(isBundle))
    }

    private var settle: Animation? { reduceMotion ? nil : ShelfStyle.settle }

    /// The room the chip row has in a window `width` wide: up to the search, open or folded.
    private func chipRoom(_ width: CGFloat) -> CGFloat {
        width - ChipRowLayout.leading - (search.isOpen ? 240 : 28) - 20 - ChipRowLayout.searchGap
    }

    private var confirmingDelete: Binding<Bool> {
        Binding(
            get: { collections.confirmingDelete != nil },
            set: { if !$0 { collections.confirmingDelete = nil } })
    }

    /// "Delete Self-Help?", with how many books stay, for the collection waiting on it.
    private var deleteText: (title: String, message: String)? {
        guard let collection = collections.confirmingDelete.flatMap(library.collection(id:)) else { return nil }
        return ShelfCollections.deleteText(
            name: collection.name, count: ShelfCollections.shown(library.books, in: collection.id).count)
    }

    /// The chip showing, or All when its collection has gone or its built-in chip has emptied.
    private var filter: ShelfFilter { collections.filter(in: library) }

    /// The quiet line in place of books: nothing matches the search, or the collection showing is empty.
    private var emptyLine: String? {
        if search.isActive {
            let found = Shelves.found(library, query: search.query, filter: filter)
            return found.isEmpty
                ? "No books match \u{201C}\(search.query.trimmingCharacters(in: .whitespaces))\u{201D}" : nil
        }
        if let active = collections.active(in: library), ShelfCollections.shown(library.books, in: active.id).isEmpty {
            return ShelfCollections.emptyLine(name: active.name)
        }
        return nil
    }

    private static func reservedScrollerWidth() -> CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
}

/// A shelf's books, identified by the first of them.
private struct ShelfRowBooks: Identifiable {
    let books: [Book]
    var id: String { books[0].id }
    init(_ books: [Book]) { self.books = books }
}

/// The shelves themselves, laid out for a window of `size`.
private struct Shelves: View {
    @ObservedObject var library: LibraryStore
    /// What's typed in the search field; blank shows every book.
    let query: String
    /// The chip showing.
    let filter: ShelfFilter
    let size: CGSize
    let animation: Animation?
    let selection: ShelfSelection
    let onOpen: (Book) -> Void
    let onRemove: (Book) -> Void
    let onExport: ([Book]) -> Void

    var body: some View {
        let others = ShelfSearch.filter(ShelfCollections.shown(library.others, filter: filter), query: query)
        let rows = ShelfLayout.rows(others, width: size.width)
        let empties = max(0, ShelfLayout.emptyRowCount(height: size.height) - rows.count)
        let current = library.current
        // While searching, the current book's shelf stays only if that book is one it finds, and while a
        // chip other than All shows, only if the book is under it.
        let showsCurrent = current.map { Self.shows($0, query: query, filter: filter) }
            ?? (!Self.isSearching(query) && filter == .all)
        LazyVStack(spacing: ShelfLayout.shelfGap) {
            if showsCurrent {
                CurrentBookShelf(
                    book: current, library: library, onOpen: onOpen, onRemove: onRemove, selection: selection,
                    onExport: onExport)
            }
            // Keyed by the book each shelf starts with, so a lazy stack notices shelves that appear or
            // change after it first showed.
            ForEach(rows.map(ShelfRowBooks.init)) { row in
                ShelfRow {
                    ForEach(row.books) { book in
                        ShelfBook(
                            book: book, width: 112, library: library, selection: selection, onOpen: onOpen,
                            onRemove: onRemove, onExport: onExport)
                            .transition(.opacity.combined(with: .offset(y: -14)))
                    }
                }
            }
            ForEach(0..<empties, id: \.self) { _ in
                ShelfRow {}
            }
        }
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity)
        // On the shelf's order too, so a book pinned or unpinned glides to its new place, and on what a
        // search finds, so books step aside and come back as it changes.
        .animation(
            animation,
            value: library.books.map(\.id) + others.map(\.id) + [showsCurrent ? "current" : "", "\(filter)"])
    }

    /// The books a search finds under the chip showing, the current one first, in the shelf's order.
    static func found(_ library: LibraryStore, query: String, filter: ShelfFilter) -> [Book] {
        let current = library.current.map { [$0] } ?? []
        let shown = ShelfCollections.shown(current, filter: filter) + ShelfCollections.shown(library.others, filter: filter)
        return ShelfSearch.filter(shown, query: query)
    }

    private static func shows(_ book: Book, query: String, filter: ShelfFilter) -> Bool {
        ShelfSearch.matches(book, query: query) && !ShelfCollections.shown([book], filter: filter).isEmpty
    }

    private static func isSearching(_ query: String) -> Bool {
        query.contains { !$0.isWhitespace }
    }
}

/// A quiet message that sits on the shelf and goes by itself, and a soft line while books are added.
private struct NoticeView: View {
    let lines: [String]
    let adding: Int
    var working: String?

    var body: some View {
        if !lines.isEmpty || adding > 0 || working != nil {
            VStack(spacing: 4) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(ShelfStyle.body(16, italic: true))
                        .foregroundStyle(ShelfStyle.text)
                }
                if let working {
                    Text(working)
                        .font(ShelfStyle.body(15, italic: true))
                        .foregroundStyle(ShelfStyle.muted)
                } else if adding > 0 {
                    Text(ShelfDrops.progressLine(adding))
                        .font(ShelfStyle.body(15, italic: true))
                        .foregroundStyle(ShelfStyle.muted)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            // Solid, so the rail behind it doesn't show through.
            .background(Color(red: 0x24 / 255, green: 0x1F / 255, blue: 0x1A / 255), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ShelfStyle.text.opacity(0.1)))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }
}
