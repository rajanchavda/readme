import AppKit
import SwiftUI

/// The shelf's warm, dark palette from the mockup. It is the same in every reader theme.
enum ShelfStyle {
    static let top = Color(red: 0x3A / 255, green: 0x33 / 255, blue: 0x2C / 255)
    static let bottom = Color(red: 0x2F / 255, green: 0x29 / 255, blue: 0x23 / 255)
    static let text = Color(red: 0xF5 / 255, green: 0xEF / 255, blue: 0xE2 / 255)
    static let soft = Color(red: 0xD9 / 255, green: 0xCD / 255, blue: 0xB7 / 255)
    static let muted = Color(red: 0xB8 / 255, green: 0xA9 / 255, blue: 0x8F / 255)
    static let woodTop = Color(red: 0x6B / 255, green: 0x5A / 255, blue: 0x46 / 255)
    static let woodBottom = Color(red: 0x4A / 255, green: 0x3D / 255, blue: 0x2F / 255)
    /// The solid ground of the search field and the chips, which float over the shelves as they scroll.
    static let field = Color(red: 0x24 / 255, green: 0x1F / 255, blue: 0x1A / 255)

    /// The easing of a cover lifting under the pointer.
    static let lift = Animation.easeOut(duration: 0.2)
    /// A book settling onto a shelf, or the shelf closing up.
    static let settle = Animation.spring(response: 0.45, dampingFraction: 0.78)

    static func title(_ size: CGFloat) -> Font {
        // Fraunces is variable; the mockup sets the headline at weight 300.
        let base = NSFont(name: "Fraunces", size: size)
        let light = base.flatMap {
            NSFont(descriptor: $0.fontDescriptor.addingAttributes([.variation: [2_003_265_652: 300]]), size: size)
        }
        return light.map(Font.init) ?? .system(size: size, weight: .light, design: .serif)
    }

    static func body(_ size: CGFloat, italic: Bool = false) -> Font {
        .custom(italic ? "EBGaramond-Italic" : "EB Garamond", size: size)
    }
}

/// One shelf: books standing on a wooden rail that runs the width of the window.
struct ShelfRow<Content: View>: View {
    var height: CGFloat = ShelfLayout.shelfHeight
    var gap: CGFloat = 22
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .bottom, spacing: gap) {
            content
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 54)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .bottomLeading)
        .background(alignment: .bottom) {
            // Below the shelf's own bottom edge, where the books stand.
            Rectangle()
                .fill(LinearGradient(colors: [ShelfStyle.woodTop, ShelfStyle.woodBottom], startPoint: .top, endPoint: .bottom))
                .frame(height: 14)
                .shadow(color: .black.opacity(0.45), radius: 9, x: 0, y: 10)
                .offset(y: 14)
        }
    }
}

/// A cover that lifts a little under the pointer and opens its book when clicked. ⌘- and Shift-clicks
/// pick it out instead, and a picked-out cover has a ring round it. Under it, a bar shows how far
/// through the book the reader is; a finished book has ticks in its corner instead.
struct ShelfBook: View {
    let book: Book
    let width: CGFloat
    let library: LibraryStore
    var extraShadow = false
    /// The ledge's book has none, as its title is written beside it.
    var showsTooltip = true
    @ObservedObject var selection: ShelfSelection
    let onOpen: (Book) -> Void
    let onRemove: (Book) -> Void
    let onExport: ([Book]) -> Void

    @EnvironmentObject private var collections: ShelfCollections
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The books as the shelf shows them.
    private var order: [String] {
        ShelfCollections.shelfOrder(library, filter: collections.filter(in: library))
    }

    var body: some View {
        Button {
            if selection.click(book.id, modifiers: NSEvent.modifierFlags, order: order) == .open { onOpen(book) }
        } label: {
            VStack(spacing: ProgressBar.gap) {
                cover
                if book.isStarted && !book.isFinished, let progress = book.progress {
                    ProgressBar(progress: progress)
                } else {
                    Color.clear.frame(height: ProgressBar.height)
                }
            }
            .frame(width: width)
        }
        .buttonStyle(.plain)
        .help(showsTooltip ? ReadingMarks.tooltip(for: book) : "")
        .offset(y: hovering ? -8 : 0)
        .animation(reduceMotion ? nil : ShelfStyle.lift, value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { menu }
        .accessibilityLabel(ReadingMarks.accessibilityLabel(for: book))
        .accessibilityHint("Opens the book")
        .accessibilityAction(named: book.pinnedAt == nil ? "Pin to Front" : "Unpin") {
            library.setPinned(ids: [book.id], pinned: book.pinnedAt == nil)
        }
        .accessibilityAction(named: book.isFinished ? "Mark as Not Finished" : "Mark as Finished") {
            library.setFinished(ids: [book.id], finished: !book.isFinished)
        }
        .accessibilityAction(named: "Edit Details", editDetails)
        .accessibilityAction(named: "Remove") { onRemove(book) }
    }

    @ViewBuilder private var menu: some View {
        if let active = collections.active(in: library) {
            Button(ShelfSelection.removeFromTitle(name: active.name)) {
                library.setCollection(active.id, member: false, ids: targetIDs)
            }
            Divider()
        }
        collectionMenu
        detailsButton
        Button(selection.menuTitle(rightClicked: book.id)) {
            onExport(targetIDs.compactMap(library.book(id:)))
        }
        pinButton
        finishButton
        Divider()
        Button("Remove", role: .destructive) { onRemove(book) }
    }

    private var cover: some View {
            BookCoverView(book: book, width: width, library: library)
                .shadow(color: .black.opacity(extraShadow ? 0.3 : 0), radius: 12, x: 0, y: 8)
                .overlay(alignment: .topTrailing) {
                    if book.pinnedAt != nil {
                        let scale = width / 112
                        PinRibbon()
                            .fill(PinRibbon.color)
                            .frame(width: 10 * scale, height: 26 * scale)
                            .padding(.trailing, 10 * scale)
                            .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if book.isFinished {
                        FinishedTicks(width: width)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: book.isFinished)
                .overlay {
                    if selection.ids.contains(book.id) {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
    }

    /// What a right-click here acts on: the selection if this book is in it, else this book.
    private var targetIDs: [String] {
        selection.targets(rightClicked: book.id, order: order)
    }

    /// Every collection, ticked when all the books acted on are in it. Choosing one puts them all in,
    /// unless they're all in already, when it takes them all out, as Pin does.
    private var collectionMenu: some View {
        let targets = targetIDs.compactMap(library.book(id:))
        return Menu("Add to Collection") {
            ForEach(library.collections) { collection in
                let allIn = ShelfSelection.isEveryBook(targets, in: collection.id)
                Toggle(collection.name, isOn: Binding(
                    get: { allIn },
                    set: { _ in library.setCollection(collection.id, member: !allIn, ids: targets.map(\.id)) }))
            }
            if !library.collections.isEmpty { Divider() }
            Button("New Collection…") { collections.sheet = .create(bookIDs: targets.map(\.id)) }
        }
    }

    /// Each book has its own title and author, so it isn't for several.
    private var detailsButton: some View {
        Button("Edit Details…", action: editDetails).disabled(targetIDs.count > 1)
    }

    private func editDetails() { collections.editing = library.book(id: book.id) }

    /// Marks finished, or not, what a right-click here acts on. A mix is marked finished, and the books
    /// finished already keep their dates.
    private var finishButton: some View {
        let targets = targetIDs.compactMap(library.book(id:))
        let allFinished = !targets.isEmpty && targets.allSatisfy(\.isFinished)
        return Button(ShelfSelection.finishMenuTitle(count: targets.count, allFinished: allFinished)) {
            library.setFinished(ids: targets.map(\.id), finished: !allFinished)
        }
    }

    /// Pins or unpins what a right-click here acts on: the selection if this book is in it, else this book.
    private var pinButton: some View {
        let targets = selection.targets(rightClicked: book.id, order: order).compactMap(library.book(id:))
        let allPinned = targets.allSatisfy { $0.pinnedAt != nil }
        return Button(ShelfSelection.pinMenuTitle(count: targets.count, allPinned: allPinned)) {
            library.setPinned(ids: targets.map(\.id), pinned: !allPinned)
        }
    }
}

/// The ribbon on a pinned book's cover: a narrow tab hanging from its top edge with a V cut into its
/// tail, like the reading marker on the page, and in the paper theme's marker colour.
struct PinRibbon: Shape {
    static let color = Color(.sRGB, red: 0.69, green: 0.23, blue: 0.20)

    func path(in rect: CGRect) -> Path {
        let notch = rect.width * 0.45
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - notch))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
