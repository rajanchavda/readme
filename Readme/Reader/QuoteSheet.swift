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
            if look.shape != oldValue.shape || look.font != oldValue.font { measure() }
            draw()
        }
    }
    private(set) var image: CGImage?
    /// The passage doesn't all fit.
    private(set) var isCut = false
    /// What the text size can be: up to the largest that fits, so sizing it never cuts it off.
    private(set) var sizes = QuotePicture.smallest...QuotePicture.smallest
    private var shownSize = QuotePicture.smallest
    /// What came of the last button, such as "Copied".
    var note: String?

    init(quote: Quote, theme: Theme, font: BookFont) {
        self.quote = quote
        look = QuoteLook(theme: theme, shape: .square, showsColor: true, font: font)
        measure()
        draw()
    }

    var offersColor: Bool { quote.color != nil }
    var png: Data? { image.flatMap(QuoteRenderer.png) }

    /// The passage's size as it's drawn, which is what the slider shows.
    var textSize: CGFloat {
        get { shownSize }
        set { look.size = newValue }
    }

    /// Whether there's more than one size it fits at.
    var canResize: Bool { sizes.upperBound - sizes.lowerBound >= 1 }

    private func measure() {
        let largest = QuotePicture.largest(quote, shape: look.shape, font: look.font)
        sizes = QuotePicture.smallest...max(largest, QuotePicture.smallest)
    }

    private func draw() {
        image = QuoteRenderer.image(quote, look: look)
        let layout = QuotePicture.layout(quote, shape: look.shape, font: look.font, size: look.size)
        isCut = layout.isCut
        shownSize = min(max(layout.passage.size / look.shape.unit, sizes.lowerBound), sizes.upperBound)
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
                choice(
                    "Shape", QuoteShape.allCases.map { ($0.name, $0) }, $model.look.shape,
                    detail: model.look.shape.sizeLine)
                fontMenu
                sizeSlider
                if model.offersColor {
                    choice("Highlight colour", [("Show", true), ("Hide", false)], $model.look.showsColor)
                }
                if model.isCut {
                    Text("This passage is too long to fit, so the picture ends early.")
                        .font(ShelfStyle.body(15))
                        .foregroundStyle(ShelfStyle.soft)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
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
        .onChange(of: model.note) { _, note in
            if let note { AccessibilityNotification.Announcement(note).post() }
        }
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
        _ name: String, _ options: [(String, Value)], _ value: Binding<Value>, detail: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                label(name)
                Spacer()
                if let detail {
                    Text(detail)
                        .font(ShelfStyle.body(14, italic: true))
                        .foregroundStyle(ShelfStyle.muted)
                }
            }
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
        .padding(.top, 15)
    }

    private func label(_ name: String) -> some View {
        Text(name)
            .font(ShelfStyle.body(14))
            .foregroundStyle(ShelfStyle.muted)
    }

    private var fontMenu: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Font").accessibilityHidden(true)
            Picker("Font", selection: $model.look.font) {
                ForEach(BookFont.allCases, id: \.self) { Text(ReaderToolbar.name(of: $0)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(ShelfStyle.soft)
            .frame(height: CollectionChips.height)
        }
        .padding(.top, 15)
    }

    private var sizeSlider: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Text size").accessibilityHidden(true)
            HStack(spacing: 10) {
                Text("A").font(ShelfStyle.body(13))
                // A range with nothing in it isn't one a slider takes.
                Slider(value: $model.textSize, in: model.canResize ? model.sizes : 0...QuotePicture.most)
                    .tint(ShelfStyle.soft)
                    .accessibilityLabel("Text size")
                    .accessibilityValue("\(Int(model.textSize.rounded()))")
                Text("A").font(ShelfStyle.body(22))
            }
            .foregroundStyle(ShelfStyle.soft)
            .frame(height: CollectionChips.height)
            .disabled(!model.canResize)
            .opacity(model.canResize ? 1 : 0.4)
        }
        .padding(.top, 15)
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
