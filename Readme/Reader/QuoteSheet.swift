import AppKit
import Observation
import SwiftUI

/// What the Quote Picture sheet shows: the choices, and the picture they make.
@MainActor
@Observable
final class QuoteModel {
    let quote: Quote
    var look: QuoteLook {
        didSet {
            guard look != oldValue else { return }
            note = nil
            draw()
        }
    }
    private(set) var image: CGImage?
    /// The passage doesn't all fit.
    private(set) var isCut = false
    /// What came of the last button, such as "Copied".
    var note: String?

    init(quote: Quote, theme: Theme, font: BookFont) {
        self.quote = quote
        look = QuoteLook(theme: theme, shape: .square, showsColor: true, font: font)
        draw()
    }

    var offersColor: Bool { quote.color != nil }
    var png: Data? { image.flatMap(QuoteRenderer.png) }

    private func draw() {
        image = QuoteRenderer.image(quote, look: look)
        isCut = QuotePicture.layout(quote, shape: look.shape, font: look.font).isCut
    }
}

/// The picture at the left, at the size it will be sent, and the choices at the right.
struct QuoteSheet: View {
    @Bindable var model: QuoteModel
    let onCopy: () -> Void
    let onSave: () -> Void
    /// Given the button, for the share menu to open from.
    let onShare: (NSView) -> Void
    let onDone: () -> Void

    static let choicesWidth: CGFloat = 332
    static let padding: CGFloat = 24

    @State private var shareAnchor = NSView()

    var body: some View {
        HStack(spacing: 0) {
            picture
                .padding(20)
                .frame(width: 860 - Self.choicesWidth, height: 560)
                .background(ShelfStyle.field)
            VStack(alignment: .leading, spacing: 0) {
                Text("Quote Picture")
                    .font(ShelfStyle.title(26))
                    .foregroundStyle(ShelfStyle.text)
                choice("Theme", [("Paper", Theme.paper), ("Sepia", .sepia), ("Night", .night)], $model.look.theme)
                choice("Shape", QuoteShape.allCases.map { ($0.name, $0) }, $model.look.shape)
                if model.offersColor {
                    choice("Highlight colour", [("Show", true), ("Hide", false)], $model.look.showsColor)
                }
                Text(model.look.shape.sizeLine)
                    .font(ShelfStyle.body(15, italic: true))
                    .foregroundStyle(ShelfStyle.muted)
                    .padding(.top, 18)
                if model.isCut {
                    Text("This passage is too long to fit, so the picture ends early.")
                        .font(ShelfStyle.body(15))
                        .foregroundStyle(ShelfStyle.soft)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
                Spacer(minLength: 0)
                Text(model.note ?? " ")
                    .font(ShelfStyle.body(15))
                    .foregroundStyle(ShelfStyle.soft)
                    .lineLimit(3)
                    .padding(.bottom, 10)
                buttons
            }
            .padding(Self.padding)
            .frame(width: Self.choicesWidth, height: 560, alignment: .topLeading)
        }
        .frame(width: 860, height: 560)
        .background(ShelfStyle.top)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var picture: some View {
        if let image = model.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel("Picture of the passage, \(model.quote.title)")
        }
    }

    private func choice<Value: Hashable>(
        _ name: String, _ options: [(String, Value)], _ value: Binding<Value>
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(name)
                .font(ShelfStyle.body(14))
                .foregroundStyle(ShelfStyle.muted)
            HStack(spacing: 6) {
                ForEach(options, id: \.1) { option in
                    Button(option.0) { value.wrappedValue = option.1 }
                        .buttonStyle(ChipStyle(isActive: value.wrappedValue == option.1))
                        .accessibilityAddTraits(value.wrappedValue == option.1 ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .padding(.top, 20)
    }

    var buttons: some View {
        HStack(spacing: 6) {
            Button("Done", action: onDone)
                .buttonStyle(ChipStyle(isActive: false))
                .keyboardShortcut(.cancelAction)
            Button("Save…", action: onSave)
                .buttonStyle(ChipStyle(isActive: false))
            Button("Share…") { onShare(shareAnchor) }
                .buttonStyle(ChipStyle(isActive: false))
                .background(Anchor(view: shareAnchor))
            Button("Copy", action: onCopy)
                .buttonStyle(ChipStyle(isActive: true))
                .keyboardShortcut(.defaultAction)
        }
        .lineLimit(1)
        .fixedSize()
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
