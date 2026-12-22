import Foundation
import Testing
@testable import Readme

/// What the book URL's query asks for: PDF.js reads a PDF in ranges, through `?from=a&to=b`.
@Suite struct BookSchemeTests {
    private func read(_ query: String) -> BookScheme.BookRead {
        BookScheme.bookRead(for: URL(string: "readme-book://app/book/ABC\(query)")!)
    }

    @Test func noQueryReadsTheWholeBook() {
        #expect(read("") == .whole)
        #expect(read("?") == .whole)
    }

    @Test func lengthAsksForTheSize() {
        #expect(read("?length") == .length)
    }

    @Test func rangeIsHalfOpenLikeBlobSlice() {
        #expect(read("?from=2&to=7") == .range(2..<7))
        #expect(read("?to=7&from=2") == .range(2..<7))
        #expect(read("?from=0&to=0") == .range(0..<0))
    }

    @Test func badRangesAreRefused() {
        #expect(read("?from=7&to=2") == .invalid)
        #expect(read("?from=2") == .invalid)
        #expect(read("?to=2") == .invalid)
        #expect(read("?from=-1&to=2") == .invalid)
        #expect(read("?from=a&to=2") == .invalid)
        #expect(read("?from=1.5&to=2") == .invalid)
        #expect(read("?nonsense=1") == .invalid)
    }

    @Test func rangeIsClampedToTheFile() {
        #expect(BookScheme.clamp(2..<7, toLength: 100) == 2..<7)
        #expect(BookScheme.clamp(90..<200, toLength: 100) == 90..<100)
        #expect(BookScheme.clamp(150..<200, toLength: 100) == 100..<100)
    }

    @Test func pdfjsFilesGetTheirTypes() {
        let root = URL(fileURLWithPath: "/w")
        #expect(BookScheme.mimeType(for: root.appendingPathComponent("pdf.mjs")) == "text/javascript; charset=utf-8")
        #expect(BookScheme.mimeType(for: root.appendingPathComponent("openjpeg.wasm")) == "application/wasm")
        #expect(BookScheme.mimeType(for: root.appendingPathComponent("bridge.js")) == "text/javascript; charset=utf-8")
        #expect(BookScheme.mimeType(for: root.appendingPathComponent("x.bcmap")) == "application/octet-stream")
    }
}
