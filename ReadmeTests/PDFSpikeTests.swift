import AppKit
import Foundation
import Testing
import WebKit
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// Phase 0 of the PDF plan: proves PDF.js (legacy build), its module worker, its cmaps, standard
/// fonts and WebAssembly decoders run inside the reader's web view, under the reader's own scheme,
/// CSP and remote-load rules. It imports foliate's pdf.js straight into the reader page, as
/// bridge.js doesn't route PDFs until Phase 1.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PDFSpikeTests {
    let window: NSWindow
    let view: BookWebView

    init() {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = BookWebView(frame: frame)
        window.contentView = view
    }

    /// The reader page, loaded the way the app loads it, then a PDF served as the current book.
    private func serve(_ name: String) async throws -> URL {
        _ = try await view.open(fixture("no-cover.epub"), at: nil)
        return view.scheme.serve(book: try fixture(name))
    }

    // MARK: Scheme

    struct Ranges: Decodable {
        var length: Int
        var head: String
        var middle: [Int]
        var past: Int
        var backwards: Int
        var whole: Int
    }

    @Test func bookIsReadInRanges() async throws {
        let file = try fixture("spike-text.pdf")
        let url = try await serve("spike-text.pdf")
        let bytes = try Data(contentsOf: file)
        let ranges = try #require(try await view.call("""
            const bytes = async query => new Uint8Array(await (await fetch(url + query)).arrayBuffer())
            return {
                length: Number(await (await fetch(url + '?length')).text()),
                head: new TextDecoder().decode(await bytes('?from=0&to=5')),
                middle: [...await bytes('?from=100&to=104')],
                past: (await bytes(`?from=${0}&to=999999`)).length,
                backwards: (await fetch(url + '?from=9&to=2')).status,
                whole: (await bytes('')).length,
            }
            """, arguments: ["url": url.absoluteString], as: Ranges.self))
        #expect(ranges.length == bytes.count)
        #expect(ranges.head == "%PDF-")
        #expect(ranges.middle == [UInt8](bytes[100..<104]).map(Int.init))
        #expect(ranges.past == bytes.count)
        #expect(ranges.backwards == 400)
        #expect(ranges.whole == bytes.count)
    }

    struct Types: Decodable {
        var mjs: String
        var wasm: String
    }

    @Test func pdfjsFilesAreServedWithTheirTypes() async throws {
        _ = try await serve("spike-text.pdf")
        let types = try #require(try await view.call("""
            const type = async path => (await fetch(path)).headers.get('Content-Type')
            return {
                mjs: await type('foliate/vendor/pdfjs/pdf.worker.mjs'),
                wasm: await type('foliate/vendor/pdfjs/wasm/openjpeg.wasm'),
            }
            """, as: Types.self))
        #expect(types.mjs == "text/javascript; charset=utf-8")
        #expect(types.wasm == "application/wasm")
    }

    /// Why foliate's pdf.js draws hidden pages without waiting for animation frames: they get none.
    @Test func hiddenPageGetsNoAnimationFrames() async throws {
        _ = try await serve("spike-text.pdf")
        let fired = try await view.call("""
            return await new Promise(resolve => {
                requestAnimationFrame(() => resolve(`frame, hidden=${document.hidden}`))
                setTimeout(() => resolve(`no frame, hidden=${document.hidden}`), 1000)
            })
            """, as: String.self)
        #expect(fired == "no frame, hidden=true")
    }

    // MARK: Rendering

    struct Report: Decodable {
        var origin: String
        var pdfjsThinksSameOrigin: Bool
        var pages: Int
        var title: String?
        var text: String
        var inked: Double
        var left: [Int]
        var right: [Int]
        var logs: [String]
        var workerLogs: [String]
        var violations: [String]
        var resources: [String]
        var openMs: Double
        var renderMs: Double
        var reads: Int
        var bytesRead: Int
        var length: Int
        var png: String?
    }

    /// The harness, shared with windows/Spike. It opens the served PDF with foliate's makePDF over
    /// ranged reads and draws page 1 into a frame, as foliate-fxl does. With `wrapWorker`, the worker
    /// runs inside a blob: module that forwards its console and CSP reports, which the page can't
    /// otherwise see.
    static func harness() throws -> String {
        try String(contentsOf: fixture("pdf-spike-harness.js"), encoding: .utf8)
    }

    private func render(_ name: String, wrapWorker: Bool = true, png: Bool = false) async throws -> Report {
        try await render(served: serve(name), name: name, wrapWorker: wrapWorker, png: png)
    }

    private func render(served url: URL, name: String, wrapWorker: Bool = true, png: Bool = false) async throws -> Report {
        let report: Report
        do {
            report = try #require(try await view.call(
                Self.harness(),
                arguments: ["url": url.absoluteString, "wrapWorker": wrapWorker, "wantPNG": png],
                as: Report.self, timeout: .seconds(30)))
        } catch {
            let state = try? await view.call("return JSON.stringify(globalThis.spike)", as: String.self)
            print("spike: \(name) failed with \(error); state \(state ?? "none")")
            throw error
        }
        if let png = report.png, let comma = png.firstIndex(of: ",") {
            let data = Data(base64Encoded: String(png[png.index(after: comma)...]))
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("readme-spike-\(name).png")
            try data?.write(to: out)
            print("spike: page 1 of \(name) → \(out.path)")
        }
        print("spike: \(name) origin=\(report.origin) sameOrigin=\(report.pdfjsThinksSameOrigin) open=\(Int(report.openMs))ms render=\(Int(report.renderMs))ms reads=\(report.reads) bytes=\(report.bytesRead)/\(report.length) inked=\(report.inked)")
        for line in report.logs { print("spike: page \(line)") }
        for line in report.workerLogs { print("spike: worker \(line)") }
        for line in report.violations { print("spike: csp \(line)") }
        for line in report.resources where !line.contains("/book/") { print("spike: fetched \(line)") }
        return report
    }

    /// `allowing` names warnings a fixture is expected to give.
    private func expectClean(_ report: Report, allowing allowed: [String] = []) {
        let everything = report.logs + report.workerLogs
        #expect(report.workerLogs.contains("spike wrapper running"), "the worker never ran inside the wrapper")
        #expect(!everything.contains { $0.contains("fake worker") })
        #expect(!everything.contains { line in line.contains("Warning") && !allowed.contains { line.contains($0) } })
        #expect(!report.workerLogs.contains { $0.hasPrefix("csp:") })
        #expect(report.violations.isEmpty)
    }

    /// PDF.js's own worker path, unwrapped, as the app will run it.
    @Test func realWorkerStartsWithoutFallingBack() async throws {
        let report = try await render("spike-text.pdf", wrapWorker: false)
        #expect(!report.logs.contains { $0.contains("fake worker") })
        #expect(!report.logs.contains { $0.contains("worker has been disabled") })
        #expect(report.violations.isEmpty)
        #expect(report.inked > 0.001)
    }

    @Test func textPageRenders() async throws {
        let report = try await render("spike-text.pdf", png: true)
        expectClean(report)
        #expect(report.pages == 3)
        #expect(report.title == "Spike Text")
        // No standard_fonts/ here: PDF.js prefers installed fonts, and macOS has Helvetica and Times.
        // That folder loads the way cmaps/ does, which cjkPageRendersWithCMaps proves.
        #expect(report.text.contains("Page 1 of the spike"))
        #expect(report.inked > 0.001)
        // Read through ?from=&to= (a file this small fits in one range).
        #expect(report.reads >= 1 && report.bytesRead == report.length)
    }

    @Test func cjkPageRendersWithCMaps() async throws {
        let report = try await render("spike-cjk.pdf", png: true)
        // The PDF names a font it doesn't embed and this Mac doesn't have; PDF.js draws the right
        // characters in a stand-in and says so.
        expectClean(report, allowing: ["Cannot load system font: KozMinPr6N-Regular"])
        #expect(report.resources.contains { $0.hasSuffix("/cmaps/UniJIS-UCS2-H.bcmap") })
        #expect(report.text.contains("日本語のテキスト"))
        #expect(report.inked > 0.001)
    }

    @Test func jpeg2000DecodesWithWebAssembly() async throws {
        let report = try await render("spike-jpx.pdf", png: true)
        expectClean(report)
        #expect(!report.workerLogs.contains { $0.contains("Jpx") || $0.localizedCaseInsensitiveContains("wasm") })
        #expect(report.resources.contains { $0.hasSuffix("/wasm/openjpeg.wasm") })
        #expect(!report.resources.contains { $0.hasSuffix("openjpeg_nowasm_fallback.js") })
        #expect(report.left[0] > 150 && report.left[2] < 100, "left half should be red, got \(report.left)")
        #expect(report.right[2] > 150 && report.right[0] < 100, "right half should be blue, got \(report.right)")
    }

    // MARK: Budgets

    /// The web content process's memory footprint, as Activity Monitor's Memory column counts it.
    /// The sandbox keeps the app from reading another process's, so this asks a watcher outside it
    /// (see `measure`) through files in the measure folder, and gives up after ten seconds.
    private func footprint() async -> String {
        guard let pid = (view.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0
        else { return "n/a" }
        let ask = Self.measureFolder.appendingPathComponent("ask")
        let answer = Self.measureFolder.appendingPathComponent("answer")
        try? FileManager.default.removeItem(at: answer)
        try? String(pid).write(to: ask, atomically: true, encoding: .utf8)
        for _ in 0..<100 {
            if let text = try? String(contentsOf: answer, encoding: .utf8), !text.isEmpty {
                try? FileManager.default.removeItem(at: answer)
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? FileManager.default.removeItem(at: ask)
        return "n/a"
    }

    private static let measureFolder = FileManager.default.temporaryDirectory.appendingPathComponent("readme-measure")

    /// Times and memory for the Phase 4 budgets. Runs only when the big PDFs, made by
    /// `scripts/make_fixtures.py --measure DIR`, have been copied into the app's temporary folder
    /// (~/Library/Containers/com.rajanchavda.Readme/Data/tmp/readme-measure). For memory, run this
    /// beside the test: while :; do f=$M/ask; [ -f $f ] && { p=$(cat $f); rm $f;
    /// footprint -p $p | grep -o 'Footprint: [0-9.]* [KMG]B' > $M/answer; }; sleep 0.1; done
    @Test(arguments: ["text-300.pdf", "scan-100mb.pdf"])
    func measure(_ name: String) async throws {
        let file = Self.measureFolder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else {
            print("spike: measure skipped, no \(file.path)")
            return
        }
        _ = try await view.open(fixture("no-cover.epub"), at: nil)
        let before = await footprint()
        let url = view.scheme.serve(book: file)
        let report = try await render(served: url, name: name, wrapWorker: false)
        let afterFirst = await footprint()
        let more = try await view.call("""
            const { book, frame } = globalThis.spikeBook
            const started = performance.now()
            for (let i = 1; i < Math.min(10, book.sections.length); i++) {
                const { src, onZoom } = await book.sections[i].load()
                await new Promise(resolve => { frame.onload = resolve; frame.src = src })
                await onZoom({ doc: frame.contentDocument, scale: 1 })
            }
            return { ms: performance.now() - started, dpr: devicePixelRatio }
            """, as: [String: Double].self, timeout: .seconds(120))
        let afterTen = await footprint()
        print("""
            spike: budget \(name): pages=\(report.pages) file=\(report.length / 1_048_576) MB \
            open=\(Int(report.openMs)) ms page1=\(Int(report.renderMs)) ms pages2-10=\(Int(more?["ms"] ?? -1)) ms \
            dpr=\(more?["dpr"] ?? -1) read=\(report.bytesRead / 1024) KB in \(report.reads) reads \
            memory reader=\(before) +page1=\(afterFirst) +10 pages=\(afterTen)
            """)
        #expect(report.inked > 0.001)
        #expect(report.violations.isEmpty)
    }
}
