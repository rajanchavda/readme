import AppKit
import Testing
@testable import Readme

/// What a quote picture says and where each part of it goes.
@MainActor
@Suite struct QuotePictureTests {
    private func quote(_ passage: String, title: String = "Moby-Dick", author: String? = "Herman Melville") -> Quote {
        Quote(passage: passage, title: title, author: author, color: nil)
    }

    private func words(_ count: Int) -> String {
        let some = ["Some", "years", "ago", "never", "mind", "how", "long", "precisely", "having", "little"]
        return (0..<count).map { some[$0 % some.count] }.joined(separator: " ")
    }

    private func width(_ line: String, _ font: NSFont) -> CGFloat {
        (line as NSString).size(withAttributes: [.font: font]).width
    }

    @Test func shapesHaveTheirSizes() {
        #expect(QuoteShape.allCases.map(\.pixels) == [
            CGSize(width: 1080, height: 1080), CGSize(width: 1080, height: 1350), CGSize(width: 1920, height: 1080),
        ])
        #expect(QuoteShape.wide.unit == 3.75)
        #expect(QuoteShape.square.sizeLine == "1080 × 1080 pixels")
        #expect(QuoteShape.allCases.map(\.name) == ["Square", "Tall", "Wide"])
    }

    @Test func textIsTidied() {
        #expect(quote("  Call me\n\n  Ishmael. ").text == "Call me Ishmael.")
        #expect(quote("a", author: " ").author == nil)
        #expect(quote("a", title: " Moby\nDick ").title == "Moby Dick")
    }

    @Test func aShortPassageIsSetLarge() {
        let layout = QuotePicture.layout(quote("Call me Ishmael."), shape: .square, font: .ebGaramond)
        #expect(layout.passage.size == 36 * QuoteShape.square.unit)
        #expect(layout.passage.lines == ["Call me Ishmael."])
        #expect(!layout.isCut)
    }

    @Test func aLongerPassageIsSmaller() {
        let text = words(90)
        let unit = QuoteShape.square.unit
        let layout = QuotePicture.layout(quote(text), shape: .square, font: .ebGaramond)
        #expect(layout.passage.size > 14 * unit && layout.passage.size < 36 * unit)
        #expect(layout.passage.lines.joined(separator: " ") == text)
        #expect(!layout.isCut)
    }

    @Test func aPassageTooLongEndsAfterAWord() {
        let text = String(repeating: "whale ", count: 4_000)
        let started = ContinuousClock.now
        let layout = QuotePicture.layout(quote(text), shape: .square, font: .ebGaramond)
        #expect(started.duration(to: .now) < .milliseconds(500))
        #expect(layout.passage.size == 14 * QuoteShape.square.unit)
        #expect(layout.isCut)
        #expect(layout.passage.lines.last?.hasSuffix("whale…") == true)
    }

    @Test func aCutAfterAFullStopHasOnlyTheEllipsis() {
        for mark in [".", ",", ";", "。"] {
            let text = String(repeating: "whale\(mark) ", count: 1_000)
            let layout = QuotePicture.layout(quote(text), shape: .square, font: .ebGaramond)
            #expect(layout.isCut)
            #expect(layout.passage.lines.last?.hasSuffix("whale…") == true)
        }
    }

    @Test func aChosenSizeIsUsedIfItFits() {
        let unit = QuoteShape.square.unit
        func size(_ text: String, _ chosen: CGFloat) -> CGFloat {
            QuotePicture.layout(quote(text), shape: .square, font: .ebGaramond, size: chosen).passage.size / unit
        }
        #expect(abs(size("Call me Ishmael.", 20) - 20) < 0.001)
        #expect(abs(size("Call me Ishmael.", 60) - 60) < 0.001)
        // Outside the slider's ends.
        #expect(abs(size("Call me Ishmael.", 5) - 14) < 0.001)
        #expect(abs(size("Go.", 500) - 72) < 0.001)
        let long = QuotePicture.layout(quote(words(90)), shape: .square, font: .ebGaramond, size: 60)
        #expect(!long.isCut && long.passage.size < 60 * unit)
    }

    @Test func theLargestSizeIsTheLargestThatFits() {
        #expect(abs(QuotePicture.largest(quote("Go."), shape: .square, font: .ebGaramond) - 72) < 0.001)
        #expect(abs(QuotePicture.largest(quote(words(4_000)), shape: .square, font: .ebGaramond) - 14) < 0.001)
        let some = quote(words(90))
        let largest = QuotePicture.largest(some, shape: .square, font: .ebGaramond)
        #expect(largest > 14 && largest < 36)
        for size in stride(from: 14, through: largest, by: 0.5) {
            #expect(!QuotePicture.layout(some, shape: .square, font: .ebGaramond, size: size).isCut)
        }
    }

    @Test func everythingIsInsideTheMargins() {
        for shape in QuoteShape.allCases {
            for font in BookFont.allCases {
                for count in [3, 60, 4_000] {
                    let unit = shape.unit
                    let layout = QuotePicture.layout(quote(words(count)), shape: shape, font: font)
                    let face = QuotePicture.font(font, .passage, size: layout.passage.size)
                    for line in layout.passage.lines {
                        #expect(width(line, face) <= shape.pixels.width - 76 * unit + 0.5)
                    }
                    let height = CGFloat(layout.passage.lines.count) * layout.passage.size * QuotePicture.lineHeight
                    #expect(layout.passageTop >= 38 * unit - 0.5)
                    #expect(layout.passageTop + height <= layout.titleTop - 16 * unit + 0.5)
                    #expect(abs(layout.authorTop + 15 * 1.3 * unit - (shape.pixels.height - 38 * unit)) < 0.01)
                }
            }
        }
    }

    @Test func theFooterIsAtTheBottom() {
        let layout = QuotePicture.layout(quote("Call me Ishmael."), shape: .square, font: .ebGaramond)
        #expect(layout.title == "Moby-Dick" && layout.author == "Herman Melville")
        #expect(abs(layout.titleTop - 886.70) < 0.01)
        #expect(abs(layout.authorTop - 938.86) < 0.01)
    }

    @Test func noAuthorLeavesNoGap() {
        let with = QuotePicture.layout(quote("Call me Ishmael."), shape: .square, font: .ebGaramond)
        let without = QuotePicture.layout(quote("Call me Ishmael.", author: nil), shape: .square, font: .ebGaramond)
        #expect(without.author == nil)
        #expect(abs(without.titleTop - with.titleTop - 15 * 1.3 * QuoteShape.square.unit) < 0.01)
    }

    @Test func aWideTitleEndsInAnEllipsis() {
        for title in [words(60), String(repeating: "W", count: 300)] {
            let layout = QuotePicture.layout(quote("Call me Ishmael.", title: title), shape: .square, font: .literata)
            let unit = QuoteShape.square.unit
            #expect(layout.title.hasSuffix("…"))
            #expect(width(layout.title, QuotePicture.font(.literata, .title, size: 17 * unit)) <= 364 * unit)
        }
    }

    @Test func emojiAndChineseAreNotSplit() {
        let family = "👩‍👩‍👧"
        let emoji = QuotePicture.layout(quote(String(repeating: family, count: 3_000)), shape: .square, font: .ebGaramond)
        #expect(emoji.isCut)
        #expect(emoji.passage.lines.joined().allSatisfy { String($0) == family || $0 == "…" })
        let chinese = QuotePicture.layout(quote(String(repeating: "鲸", count: 6_000)), shape: .square, font: .ebGaramond)
        #expect(chinese.isCut)
        #expect(chinese.passage.lines.last?.hasSuffix("鲸…") == true)
    }

    /// The last line is where two paragraphs met, so there's one space in it.
    @Test func aCutChineseLineKeepsWhatFits() {
        for first in 360...392 {
            let text = String(repeating: "鲸", count: first) + " " + String(repeating: "海", count: 2_000)
            let layout = QuotePicture.layout(quote(text), shape: .square, font: .literata)
            let counts = layout.passage.lines.map(\.count)
            #expect(layout.isCut)
            #expect(counts.last! >= counts.max()! - 3)
        }
    }

    /// Two paragraphs become one with a space in it. The space must not make each a word too wide to break.
    @Test func chineseInParagraphsIsStillSetLarge() {
        let paragraph = String(repeating: "鲸", count: 17) + "，海。"
        let layout = QuotePicture.layout(quote(paragraph + "\n" + paragraph), shape: .square, font: .ebGaramond)
        #expect(layout.passage.size > 20 * QuoteShape.square.unit)
        #expect(!layout.isCut)
        #expect(layout.passage.lines.allSatisfy { !$0.hasPrefix("，") && !$0.hasPrefix("。") })
    }

    @Test func fileNames() {
        #expect(QuotePicture.fileName(for: "Moby-Dick") == "Moby-Dick quote.png")
        #expect(QuotePicture.fileName(for: "Who/What: Why?") == "Who What Why quote.png")
        #expect(QuotePicture.fileName(for: "///") == "Quote.png")
        #expect(QuotePicture.fileName(for: ".hidden") == "hidden quote.png")
        let long = QuotePicture.fileName(for: String(repeating: "鲸", count: 300))
        // Short enough that Windows' whole path to it is one its share menu takes.
        #expect(long.utf8.count <= 130 && long.hasSuffix("鲸 quote.png"))
        // The joiners inside a character or a word aren't spaces.
        #expect(QuotePicture.fileName(for: "👩‍👩‍👧 می‌خواهم") == "👩‍👩‍👧 می‌خواهم quote.png")
    }

    @Test func coversAreUnchanged() {
        for text in ["Pride and Prejudice", words(80), String(repeating: "吾輩は猫である", count: 20)] {
            let lines = GeneratedCover.fit(text, width: 123, height: 120, start: 20, smallest: 10, font: CoverFonts.title)
            let spelled = GeneratedCover.fit(
                text, width: 123, height: 120, start: 20, smallest: 10, lineHeight: 1.08, isProse: false,
                font: CoverFonts.title)
            #expect(lines == spelled)
        }
    }
}
