import AppKit
import SwiftUI
import Testing
@testable import Readme

/// The Quote Picture sheet's choices, and what comes out of it.
@MainActor
@Suite struct QuoteSheetTests {
    private func model(_ passage: String = "Call me Ishmael.", color: HighlightColor? = .pink) -> QuoteModel {
        QuoteModel(
            quote: Quote(passage: passage, title: "Moby-Dick", author: "Herman Melville", color: color),
            theme: .sepia, font: .literata)
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("QuoteSheetTests-\(UUID().uuidString)")
    }

    @Test func itStartsAtTheReadersTheme() {
        #expect(model().look == QuoteLook(theme: .sepia, shape: .square, showsColor: true, font: .literata))
        #expect(model().image != nil)
    }

    @Test func changingAChoiceRedraws() {
        let model = model()
        model.look.shape = .tall
        #expect(model.image?.width == 1080 && model.image?.height == 1350)
    }

    @Test func theSizeStartsAutomaticAndFollowsTheSlider() {
        let model = model()
        #expect(model.look.size == nil)
        #expect(abs(model.textSize - 36) < 0.001)
        #expect(model.sizes.lowerBound == 14 && model.sizes.upperBound > 36)
        #expect(model.canResize)
        let before = model.png
        model.textSize = 22
        #expect(abs(model.textSize - 22) < 0.001)
        #expect(model.png != before)
        // It holds through the other choices.
        model.look.font = .newYork
        model.look.shape = .wide
        #expect(abs(model.textSize - 22) < 0.001)
    }

    @Test func aSizeTooLargeForAnotherShapeComesDown() {
        let model = model(String(repeating: "never mind how long precisely ", count: 14))
        model.look.shape = .tall
        model.textSize = model.sizes.upperBound
        let tall = model.textSize
        model.look.shape = .wide
        #expect(model.textSize < tall)
        #expect(model.textSize <= model.sizes.upperBound)
        #expect(!model.isCut)
    }

    @Test func aPassageTooLongHasNoSizeToChoose() {
        let model = model(String(repeating: "whale ", count: 4_000))
        #expect(!model.canResize)
        #expect(abs(model.textSize - 14) < 0.001)
    }

    @Test func wordsNotHighlightedOfferNoColour() {
        #expect(!model(color: nil).offersColor)
        #expect(model().offersColor)
    }

    @Test func aLongPassageSaysItIsCut() {
        #expect(model(String(repeating: "whale ", count: 4_000)).isCut)
        #expect(!model().isCut)
    }

    @Test func changingAChoiceClearsTheNote() {
        let model = model()
        model.note = "Copied"
        model.look.theme = .night
        #expect(model.note == nil)
    }

    @Test func copyPutsAPNGOnThePasteboard() throws {
        let png = try #require(model().png)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("QuoteSheetTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        #expect(QuoteExport.copy(png, to: pasteboard))
        #expect(pasteboard.data(forType: .png) == png)
    }

    @Test func theShareFileHasTheBooksName() throws {
        let folder = folder(), png = Data([1, 2, 3])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try QuoteExport.shareFile(png, title: "Moby-Dick", in: folder)
        #expect(file.lastPathComponent == "Moby-Dick quote.png")
        #expect(try Data(contentsOf: file) == png)
        // Sharing it again writes over it.
        #expect(try QuoteExport.shareFile(Data([4]), title: "Moby-Dick", in: folder) == file)
        #expect(try Data(contentsOf: file) == Data([4]))
    }

    @Test func theFolderIsEmptied() throws {
        let folder = folder()
        QuoteExport.emptyFolder(folder)
        _ = try QuoteExport.shareFile(Data([1]), title: "One", in: folder)
        _ = try QuoteExport.shareFile(Data([2]), title: "Two", in: folder)
        QuoteExport.emptyFolder(folder)
        let left = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(left?.isEmpty ?? true)
    }

    @Test func theSheetIsItsSize() {
        for model in [model(), model(String(repeating: "whale ", count: 4_000), color: nil)] {
            let view = NSHostingView(rootView: QuoteSheet(model: model, onCopy: {}, onSave: {}, onShare: { _ in }, onDone: {}))
            #expect(view.fittingSize == CGSize(width: 860, height: 560))
        }
    }

    @Test func theButtonsFitTheirColumn() {
        let sheet = QuoteSheet(model: model(), onCopy: {}, onSave: {}, onShare: { _ in }, onDone: {})
        #expect(NSHostingView(rootView: sheet.buttons).fittingSize.width <= QuoteSheet.choicesWidth - 2 * QuoteSheet.padding)
    }
}
