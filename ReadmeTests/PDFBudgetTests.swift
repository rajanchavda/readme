import AppKit
import Foundation
import Testing
@testable import Readme

/// The Phase 4 budgets (docs/superpowers/plans/2026-11-28-pdf-support.md, Task 0.3): 500 turns through
/// a 2,000-page PDF, and the reading view and the curl's offscreen one holding the same PDF. Runs only
/// when `scripts/make_fixtures.py --measure DIR` has made `text-2000.pdf` and it's been copied into
/// the folder this prints when it skips. For memory, run `scratchpad/watch-footprint.sh`-style
/// watcher beside it (see PDFSpikeTests `measure`): the sandbox keeps the app from reading another
/// process's footprint, so it asks through files in that folder.
private final class BudgetToken {}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(10))) struct PDFBudgetTests {
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("readme-measure")
    private static let book = folder.appendingPathComponent("text-2000.pdf")

    private func makeView() -> (NSWindow, BookWebView) {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = BookWebView(frame: frame)
        window.contentView = view
        return (window, view)
    }

    /// The web content process's footprint, or "n/a" with no watcher.
    private func footprint(of view: BookWebView) async -> String {
        guard let pid = (view.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0
        else { return "n/a" }
        let ask = Self.folder.appendingPathComponent("ask")
        let answer = Self.folder.appendingPathComponent("answer")
        try? FileManager.default.removeItem(at: answer)
        try? String(pid).write(to: ask, atomically: true, encoding: .utf8)
        for _ in 0..<50 {
            if let text = try? String(contentsOf: answer, encoding: .utf8), !text.isEmpty {
                try? FileManager.default.removeItem(at: answer)
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? FileManager.default.removeItem(at: ask)
        return "n/a"
    }

    private var hasBook: Bool {
        guard FileManager.default.fileExists(atPath: Self.book.path) else {
            print("budget: skipped, no \(Self.book.path)")
            return false
        }
        return true
    }

    @Test func fiveHundredTurnsThroughTwoThousandPages() async throws {
        guard hasBook else { return }
        let (window, view) = makeView()
        defer { window.close() }
        await view.applyStyles(css: "", columns: 2)
        let opening = ContinuousClock.now
        _ = try await view.open(Self.book, at: nil)
        let openMs = (ContinuousClock.now - opening) / .milliseconds(1)
        for _ in 0..<10 { _ = await view.next() }
        let afterTen = await footprint(of: view)
        // A turn and its drawing, in the renderer: what a reader waits for. The bridge's own turn in
        // this hidden window also waits out a settling timer, as it gets no animation frames.
        let drawn = try #require(try await view.call("""
            const fxl = document.querySelector('foliate-view').renderer
            const times = []
            for (let i = 0; i < 500; i++) {
                const started = performance.now()
                await fxl.next()
                await fxl.rendered
                times.push(performance.now() - started)
            }
            times.sort((a, b) => a - b)
            return { mean: times.reduce((a, b) => a + b, 0) / times.length, p95: times[475], max: times[499] }
            """, as: [String: Double].self, timeout: .seconds(300)))
        let afterFiveHundred = await footprint(of: view)
        // And once it's had a moment to let go of what it no longer holds.
        try await Task.sleep(for: .seconds(5))
        let afterRest = await footprint(of: view)
        let kept = try await view.call(
            "return document.querySelector('foliate-view').book.cachedPages().length", as: Int.self) ?? -1
        let sheet = try await view.call(
            "return document.querySelector('foliate-view').renderer.index + 1", as: Int.self) ?? -1
        var turns: [Double] = []
        for _ in 0..<50 {
            let started = ContinuousClock.now
            _ = await view.next()
            turns.append((ContinuousClock.now - started) / .milliseconds(1))
        }
        let mean = turns.reduce(0, +) / Double(turns.count)
        print("""
            budget: 2,000 pages: open=\(Int(openMs)) ms \
            turn+draw mean=\(Int(drawn["mean"] ?? -1)) ms p95=\(Int(drawn["p95"] ?? -1)) ms max=\(Int(drawn["max"] ?? -1)) ms \
            bridge turn (hidden) mean=\(Int(mean)) ms sheet=\(sheet) kept=\(kept) \
            memory +10 spreads=\(afterTen) +500 more=\(afterFiveHundred) after 5 s=\(afterRest)
            """)
        // Page 1 alone, then 2–3, 4–5: 510 spreads on is the one at sheet 1,020.
        #expect(sheet == 1020)
        #expect(kept <= 12)
        #expect((drawn["mean"] ?? .infinity) < 100)
    }

    /// Phase 6.3's pass: where opening's time goes, a small PDF beside the 2,000-page one (so what's
    /// the reader page and PDF.js starting, and what's the book), and a search that has to read every
    /// page's text, for words on the last page alone, within the search's 120-second timeout.
    @Test func openingAndSearchingTwoThousandPages() async throws {
        guard hasBook else { return }
        let (window, view) = makeView()
        defer { window.close() }
        await view.applyStyles(css: "", columns: 2)
        let small = try #require(Bundle(for: BudgetToken.self).url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("pdf-book.pdf")
        var opens: [String: [Int]] = [:]
        for (name, url) in [("12 pages", small), ("2,000 pages", Self.book), ("12 pages", small), ("2,000 pages", Self.book)] {
            let started = ContinuousClock.now
            _ = try await view.open(url, at: nil)
            opens[name, default: []].append(Int((ContinuousClock.now - started) / .milliseconds(1)))
        }
        let started = ContinuousClock.now
        let outcome = try #require(await view.search("Page 2000", limit: 100))
        let searchMs = Int((ContinuousClock.now - started) / .milliseconds(1))
        print("budget: open \(opens.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value) ms" }.joined(separator: " ")) "
              + "search of all 2,000 pages=\(searchMs) ms matches=\(outcome.matches.count)")
        #expect(outcome.matches.count == 1)
        #expect(searchMs < 120_000)
    }

    /// The reading view and the curl's offscreen one, each holding the same PDF, as while reading.
    @Test func twoViewsHoldingTheSamePDF() async throws {
        guard hasBook else { return }
        let (firstWindow, first) = makeView()
        let (secondWindow, second) = makeView()
        defer {
            firstWindow.close()
            secondWindow.close()
        }
        await first.applyStyles(css: "", columns: 2)
        await second.applyStyles(css: "", columns: 2)
        _ = try await first.open(Self.book, at: nil)
        _ = try await second.open(Self.book, at: nil)
        for _ in 0..<10 {
            _ = await first.next()
            _ = await second.next()
        }
        // The offscreen view runs a spread or two ahead, as the curl's cache keeps it.
        _ = await second.next()
        await second.settle()
        print("budget: two views: reading=\(await footprint(of: first)) offscreen=\(await footprint(of: second))")
    }
}
