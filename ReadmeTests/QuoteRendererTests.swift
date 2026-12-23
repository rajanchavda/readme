import AppKit
import Testing
@testable import Readme

/// The picture itself, read back pixel by pixel.
@MainActor
@Suite struct QuoteRendererTests {
    private struct Pixels {
        var width, height: Int
        var bytes: [UInt8]

        init(_ image: CGImage) {
            (width, height) = (image.width, image.height)
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        /// From the top left.
        func at(_ x: Int, _ y: Int) -> [Int] {
            let i = (y * width + x) * 4
            return bytes[i..<i + 3].map(Int.init)
        }

        func places(near color: [Int], within: Int = 3) -> [(x: Int, y: Int)] {
            var found: [(Int, Int)] = []
            for y in stride(from: 0, to: height, by: 2) {
                for x in stride(from: 0, to: width, by: 2) where QuoteRendererTests.close(at(x, y), color, within) { found.append((x, y)) }
            }
            return found
        }
    }

    nonisolated private static func close(_ a: [Int], _ b: [Int], _ within: Int) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) <= within }
    }

    private static func channels(_ color: NSColor) -> [Int] {
        let c = color.usingColorSpace(.sRGB)!
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    private func quote(_ passage: String = "Call me Ishmael. Some years ago", color: HighlightColor? = nil) -> Quote {
        Quote(passage: passage, title: "Moby-Dick", author: "Herman Melville", color: color)
    }

    private func look(
        _ theme: Theme = .paper, _ shape: QuoteShape = .square, showsColor: Bool = true
    ) -> QuoteLook {
        QuoteLook(theme: theme, shape: shape, showsColor: showsColor, font: .ebGaramond)
    }

    @Test func thePictureIsExactlyItsSize() throws {
        for shape in QuoteShape.allCases {
            let image = try #require(QuoteRenderer.image(quote(), look: look(.paper, shape)))
            #expect(CGSize(width: image.width, height: image.height) == shape.pixels)
            let png = try #require(QuoteRenderer.png(image))
            let read = try #require(NSBitmapImageRep(data: png))
            #expect(CGSize(width: read.pixelsWide, height: read.pixelsHigh) == shape.pixels)
        }
    }

    @Test func cornersAreThePageColour() throws {
        for theme in [Theme.paper, .sepia, .night] {
            let pixels = Pixels(try #require(QuoteRenderer.image(quote(color: .pink), look: look(theme))))
            let page = Self.channels(ReadingCSS.colors(theme).page)
            for (x, y) in [(0, 0), (1079, 0), (0, 1079), (1079, 1079)] {
                #expect(Self.close(pixels.at(x, y), page, 2))
            }
        }
    }

    @Test func theWashIsBehindWordsOnly() throws {
        let passage = String(repeating: "never mind how long precisely ", count: 5)
        let quote = quote(passage, color: .pink)
        let pixels = Pixels(try #require(QuoteRenderer.image(quote, look: look())))
        // Paper's #f8f5ee under 30% of #e8618c.
        let wash = pixels.places(near: [243, 201, 209])
        let unit = QuoteShape.square.unit
        let layout = QuotePicture.layout(quote, shape: .square, font: .ebGaramond)
        #expect(wash.count > 5_000)
        #expect(wash.allSatisfy { Double($0.x) > 30 * unit && Double($0.x) < 1080 - 30 * unit })
        #expect(wash.allSatisfy { Double($0.y) < layout.titleTop && Double($0.y) >= layout.passageTop - 1 })
        // Lines that overlapped would show twice the wash between them.
        #expect(pixels.places(near: [240, 157, 180]).count < 20)
    }

    @Test func hidingTheColourRemovesIt() throws {
        let hidden = try #require(QuoteRenderer.image(quote(color: .green), look: look(showsColor: false)))
        let none = try #require(QuoteRenderer.image(quote(), look: look()))
        let shown = try #require(QuoteRenderer.image(quote(color: .green), look: look()))
        #expect(QuoteRenderer.png(hidden) == QuoteRenderer.png(none))
        #expect(QuoteRenderer.png(shown) != QuoteRenderer.png(none))
    }

    @Test func arabicIsSetFromTheRight() throws {
        let image = try #require(QuoteRenderer.image(quote("مرحبا بكم"), look: look()))
        let layout = QuotePicture.layout(quote("مرحبا بكم"), shape: .square, font: .ebGaramond)
        let ink = Pixels(image).places(near: Self.channels(ReadingCSS.colors(.paper).ink), within: 20)
            .filter { Double($0.y) < layout.titleTop - 10 }
        #expect(!ink.isEmpty)
        #expect(ink.allSatisfy { $0.x > 270 })
        #expect(ink.contains { $0.x > 940 })
    }

    @Test func chineseIsDrawn() throws {
        let whale = try #require(QuoteRenderer.image(quote("白鲸"), look: look()))
        let missing = try #require(QuoteRenderer.image(quote("\u{10FFFF}\u{10FFFF}"), look: look()))
        #expect(QuoteRenderer.png(whale) != QuoteRenderer.png(missing))
    }

    /// Lines sit where the layout says, right way up: the title's ink is near the bottom left.
    @Test func theTitleIsAtTheBottomLeft() throws {
        let pixels = Pixels(try #require(QuoteRenderer.image(quote("Call me"), look: look())))
        let ink = pixels.places(near: Self.channels(ReadingCSS.colors(.paper).ink), within: 20)
        let title = ink.filter { $0.y > 880 }
        #expect(!title.isEmpty)
        #expect(title.allSatisfy { $0.y < 940 && $0.x >= 90 && $0.x < 400 })
    }
}
