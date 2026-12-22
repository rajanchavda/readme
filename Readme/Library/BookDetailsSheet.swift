import SwiftUI

/// Putting a book's title and author right. Only what the library calls it changes, never the file.
struct BookDetailsSheet: View {
    let book: Book
    let library: LibraryStore

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var author: String
    @FocusState private var titleFocused: Bool

    init(book: Book, library: LibraryStore) {
        self.book = book
        self.library = library
        _title = State(initialValue: book.title)
        _author = State(initialValue: book.author ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit Details")
                .font(ShelfStyle.title(26))
                .foregroundStyle(ShelfStyle.text)
            field("Title", text: $title)
                .focused($titleFocused)
            field("Author", text: $author)
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(ChipStyle(isActive: false))
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(ChipStyle(isActive: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.4)
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 400)
        .background(ShelfStyle.top)
        .environment(\.colorScheme, .dark)
        .onAppear { titleFocused = true }
    }

    private func field(_ name: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .font(ShelfStyle.body(14))
                .foregroundStyle(ShelfStyle.muted)
                .accessibilityHidden(true)
            TextField("", text: text)
                .shelfField()
                .onSubmit(save)
                .accessibilityLabel(name)
        }
    }

    private var canSave: Bool { EditedDetails(title: title, author: author) != nil }

    private func save() {
        if library.editDetails(id: book.id, title: title, author: author) { dismiss() }
    }
}

extension View {
    /// A sheet's text field on the shelf's dark ground.
    func shelfField() -> some View {
        textFieldStyle(.plain)
            .font(ShelfStyle.body(17))
            .foregroundStyle(ShelfStyle.text)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(ShelfStyle.field))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ShelfStyle.text.opacity(0.12)))
    }
}
