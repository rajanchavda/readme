# PDF Support and Format Layer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Work one phase at a time, in order, and stop for review at the end of each phase.

**Goal:** Read PDF books in Readme on Mac and Windows, with the shelf, covers, spreads, page curl, contents, Go to Page, marker, zoom, Night, selection, highlights and search. Do it through a format layer, so EPUB is the first format adapter, PDF the second, and a later format (MOBI, FB2, CBZ, TXT) is one adapter plus one registry entry.

**Architecture:** One format manifest (`Readme/Formats/formats.json`) that tests check against each platform's registry and the three static file-association files. A native adapter per format on each side (`BookFormat` on Mac, `IBookFormat` on Windows) owns sniffing, DRM and password checks, title cleanup, stored file name and bundle entry. A web adapter per format (`Readme/Web/formats/<id>.js`) owns opening, preparing, place rules, search and settling. Two renderer adapters (`renderers/reflowable.js` around foliate's `paginator.js`, `renderers/fixed.js` around `fixed-layout.js`) give `bridge.js` one interface. `bookInfo()` returns the format id and capabilities, and the UI reads capabilities, never the format name. PDF renders through foliate-js's own `pdf.js` adapter and the legacy build of PDF.js 5.5.207.

**Tech Stack:** Swift 6, SwiftUI hosted in AppKit, Swift Testing (`@Test`, `#expect`), XcodeGen (`project.yml`), macOS 14+. Windows: C#, WinUI, WebView2, `Readme.Core` + `Readme.App`. Shared web reader: `Readme/Web/bridge.js` over vendored foliate-js `78914ae`. Tests: `scripts/test.sh [Suite | Suite/test()]` on Mac, `dotnet test windows/Readme.Core.Tests/Readme.Core.Tests.csproj` and the self-checks in `windows/Readme.App/Shell/SelfChecks.cs` on Windows.

**Design doc:** the "Readme PDF support build plan" Claude Doc (same content, with the review notes). This file is the working copy for Claude Code.

**Labels:** **[code]** = read in this repo at `ab06cf5`, in foliate-js `78914ae` or in the PDF.js 5.5.207 files. **[guess]** = judgement, to confirm while building. Nothing here has been run.

## Global Constraints

- No user-visible change in Phase 1. Every existing Mac test, Windows test, self-check and golden bundle passes unchanged before Phase 2 starts.
- Pin PDF.js 5.5.207, **legacy build** (`pdfjs-dist/legacy/build/`). The modern build calls `Map.prototype.getOrInsertComputed`, `Promise.withResolvers` and `Uint8Array.fromBase64` with no fallback in both `pdf.mjs` and `pdf.worker.mjs` **[code]**, and Readme supports macOS 14.0 (`project.yml` `deploymentTarget`) **[code]**, whose WebKit can lack them **[guess]**. Do not upgrade to PDF.js 6 in this work.
- Ship no `.map` files. Ship `wasm/` (`openjpeg.wasm`, `qcms_bg.wasm`, fallback JS) and pass `wasmUrl` and `iccUrl`; foliate's own copy has no `wasm/` **[code]**.
- `isEvalSupported: false` stays. The CSP gains only `'wasm-unsafe-eval'` in `script-src` and `worker-src 'self' blob:`.
- Ranged reads use a query on the book URL (`?from=a&to=b`), not a `Range` header. `BookScheme` matches the book by path alone **[code]**, so the query reaches the same file.
- Stored data stays format-neutral. `Book.fileName` is `<id>.<ext>`. The `cfi` field in positions, markers and highlights is an opaque locator owned by the format adapter. Existing libraries need no migration.
- `.readmelibrary`: `books/<id>/book.<ext>`. `formatVersion` stays 1 for EPUB-only bundles and is 2 once a bundle holds any other format. Readme 1.8 already refuses 2 with "This library was made by a newer Readme. Update Readme to import it." **[code]**
- PDFs register as an Alternate handler (Mac `LSHandlerRank: Alternate`, Windows Open With only). Readme never takes PDFs over from the default viewer.
- User-password PDFs are refused at import in v1. Adobe ADEPT (`/Filter /EBX_HANDLER`) and any handler but `/Standard` count as copy-protected. Owner-password-only PDFs open normally.
- Every patch to vendored foliate files is marked `// Readme:` as in `paginator.js`, and listed in `THIRD_PARTY_NOTICES.md`.
- Mac and Windows stay at parity inside every phase.
- Out of scope: password entry, OCR, form filling, writing into the PDF, continuous scroll, reflow, per-book zoom memory, right-to-left page order, any third format.

## Review Focus

1. A PDF opened, read to page 40, closed and reopened, after the window was resized: lands on page 40. Test in Task 3.4.
2. Zoom in, resize, zoom out: the text layer holds one copy of each span (foliate's `pdf.js` appends a new `TextLayer` on every redraw today **[code]**). Test in Task 3.2.
3. The curl's offscreen view while hidden: `settled()` waits on `renderer.rendered` and never calls a missing `render()` (today it calls `view.renderer.render()` when hidden, which `foliate-fxl` lacks **[code]**). Test in Task 4.1.
4. A highlight made at 100%, reopened at 200% in Night: same words, same colour. Test in Task 5.3.
5. A 10-page PDF turned to its last spread finishes (fraction there is 0.9, so this needs a real `atEnd` **[code]**). Test in Task 3.4.
6. An EPUB-only export from the new build is still `formatVersion` 1 and imports into 1.8. Test in Task 2.4.

## Why PDFs fail today [code]

1. `bridge.js` `open()` refuses any file without a zip signature ("The file is not an EPUB").
2. foliate's `makeBook` imports `./pdf.js` for `%PDF-`, but Readme bundles neither `foliate/pdf.js` nor `vendor/pdfjs/`.
3. `prepareSections` wraps each section in `guardSection`, which turns any `load()` result that isn't a URL string into the placeholder. PDF pages return `{ src, onZoom }`.
4. `foliate-fxl` has no `atStart`, `atEnd`, public `render()`, `setStyles` or `feet`, and `getContents()` gives no `index` or `overlayer`. `bridge.js` uses all of them.
5. PDF sections have no `createDocument`, so `search()` finds nothing. `tocEntries()` treats the async `resolveHref` as sync, so every entry gets fraction 0.
6. foliate `pdf.js` redraws text and annotation layers into the same divs without clearing them.
7. foliate `pdf.js` keeps every visited page alive through its `onZoom` closure.
8. No `wasm/` folder and no `wasmUrl`, so JPEG 2000 scans fail.
9. Both `BookScheme`s serve `.mjs` and `.wasm` as `application/octet-stream`, type the book `application/epub+zip`, and serve it whole. The CSP has no `'wasm-unsafe-eval'`.
10. EPUB is hard-wired natively: `fileName` `<id>.epub`, `EPUBInspector.check` on every import, `epub`-only pickers (`ReaderWindowController.swift:382`, `AppCoordinator.cs` 139, 185, 407), EPUB-only associations (`project.yml`, `Package.appxmanifest`, `windows/installer/Readme.iss`), and `book.epub` in `.readmelibrary`.
11. `FinishRule` needs `isAtEnd` or 95%; with no `atEnd`, short PDFs never finish.

---

## Phase 0: Spike (2 days)

Throwaway branch. Proves PDF.js runs inside both web views before product work.

### Task 0.1: Vendor PDF.js and the adapter

**Files:**
- Create: `Readme/Web/foliate/vendor/pdfjs/` (legacy build: `pdf.mjs`, `pdf.worker.mjs`, `cmaps/`, `standard_fonts/`, `wasm/`, `text_layer_builder.css`, `annotation_layer_builder.css`)
- Create: `Readme/Web/foliate/pdf.js` (upstream `78914ae`, imports pointed at the vendored files)
- Create: `scripts/vendor_pdfjs.sh`

- [x] Fetch `pdfjs-dist@5.5.207`, copy the legacy build files, drop `.map` files.
- [x] Script records version, tarball SHA-256 and sizes in `Readme/Web/foliate/vendor/pdfjs/VERSION`.
- [x] In `makePDF`, pass `wasmUrl`, `iccUrl`, keep `isEvalSupported: false`.

Done: 6.2 MB vendored (the layer stylesheets come from the PDF.js repo at the tag, as pdfjs-dist lacks them; all of `wasm/` ships, `jbig2.wasm` and licences included). `makePDF` also gets `disableAutoFetch: true`, or PDF.js pulls the whole file in the background and ranged reads gain nothing. Found while proving it: a hidden page gets no animation frames and PDF.js waits for one between drawing chunks, so foliate's `pdf.js` now draws hidden pages without waiting (`// Readme:` patch; the curl's offscreen view and import depend on it).

### Task 0.2: Scheme and CSP

**Files:**
- Modify: `Readme/Reader/BookScheme.swift` (`mimeType(for:)`, `contentSecurityPolicy`, book request handling)
- Modify: `windows/Readme.App/Reader/BookScheme.cs` (`MimeType`, CSP, book request handling)

- [x] `.mjs` → `text/javascript`, `.wasm` → `application/wasm`.
- [x] CSP: add `'wasm-unsafe-eval'` to `script-src`, add `worker-src 'self' blob:`.
- [x] Book URL with `?from=a&to=b`: serve those bytes only.
- [x] Feed PDF.js through `PDFDataRangeTransport` from those reads.

Done: `?from=a&to=b` is half-open like `Blob.slice`, clamped to the file, 400 when malformed; `?length` returns the size as text (no custom header or 206, which WebView2 may treat differently on a custom scheme). Parsing is `BookScheme.bookRead(for:)` on Mac and `Readme.Core.Reader.BookRead` on Windows, with matching tests. `makePDF`'s own transport already reads through `file.size` and `file.slice(a, b).arrayBuffer()`, so the caller passes an object with those over ranged fetches; `formats/pdf.js` (Task 3.1) owns that object.

### Task 0.3: Prove it

- [x] Open a PDF through `bridge.js` on a test-only path on Mac, and in `windows/Spike`. (The reader page, not `bridge.js open()`, which can't route PDFs until Phase 1: `ReadmeTests/Fixtures/pdf-spike-harness.js`, run by `PDFSpikeTests` and by `windows/Spike` steps 12–14.)
- [ ] Run on **macOS 14.0 with stock Safari** and on the latest macOS. Run on Windows x64 and ARM. (Latest macOS done: 27.2.1, M4. macOS 14.0 and Windows not run: no such machine here.)
- [x] If the module worker won't load from `readme-book://`: start it from a `blob:` URL and pass `GlobalWorkerOptions.workerPort`. Last resort: main-thread worker. (Not needed on Mac: WebKit gives the page origin `readme-book://app`, PDF.js treats its worker as same-origin and loads it directly. Windows unknown until run.)
- [x] Measure open time and web content memory for a 300-page text PDF and a 100 MB scan. Write the numbers in this file as the Phase 4 budgets.

**Measured** (Mac, M4, macOS 27.2.1, hidden 1000 × 700 view at devicePixelRatio 2, one web view; `scripts/make_fixtures.py --measure DIR`, then `PDFSpikeTests/measure`). Memory is the WebContent process's footprint; "reader" is reader.html with a small EPUB open, before PDF.js loads.

| PDF | Open | Page 1 | Pages 2–10 | Read for open + page 1 | Memory: reader → page 1 → 10 pages |
| --- | --- | --- | --- | --- | --- |
| 300-page text, 1.1 MB | 54 ms | 28 ms | 93 ms | 1.1 MB in 19 reads | 60 → 185 → 269 MB |
| 26-page scan, 97 MB (1700 × 2200 JPEG pages) | 52 ms | 205 ms | 1,749 ms | 3.8 MB in 4 reads | 49 → 238 → 346 MB |

**Phase 4 budgets** (provisional until the macOS 14.0 and Windows runs; re-check on an M1 in Task 6.3): open under 250 ms; first page under 250 ms for text and 750 ms for a scan; a page turn under 100 ms for text and 400 ms for a scan; one view holding a PDF under 300 MB for text and 400 MB for scans after 10 pages, and no growth past the 12-page cache (Task 3.2) over 500 turns. Today's 10-page growth (~10 MB a text page, ~12 MB a scan page) is foliate keeping every visited page.

**Acceptance:** page 1 of the text, CJK and JPEG 2000 fixtures renders on both platforms, on macOS 14.0 too. No fake-worker warning. No CSP violation in the console.

**Status:** met on the latest macOS (`PDFSpikeTests`, 8 tests: the real worker starts; text, CJK through `cmaps/` and JPEG 2000 through `openjpeg.wasm` render and read back the right text and pixels; no fake worker; no CSP violation on the page or in the worker; ranged reads and MIME types checked in the view). Not yet run on macOS 14.0 or on Windows; `windows/Spike` has the same checks ready (steps 12–14), and its C# type-checks against the WinAppSDK references.

---

## Phase 1: Format layer, EPUB as the first adapter (4 days)

Same app, same behaviour. EPUB goes through the format layer on Mac, Windows and the web side.

### Task 1.1: Manifest

**Files:**
- Create: `Readme/Formats/formats.json`
- Create: `docs/formats.md` (what each field means, how to add a format)

- [x] Fields per format: `id`, `name`, `extensions`, `mimeTypes`, `utType`, `magic` (offset + bytes, hex), `storedExtension`, `bundleEntry`, `layout` (`reflowable` | `fixed`), `capabilities` (`search`, `highlights`, `textSettings`, `zoom`, `timeLeft`, `spreads`). Done, plus `handlerRank` (`default` | `alternate`, for Task 2.3's test) and an optional `within` on each magic entry (for PDF's `%PDF-` in the first 1,024 bytes).
- [x] EPUB entry only. Readable from both test targets; not shipped in either app. Done: a resource of `ReadmeTests` (excluded from the app in `project.yml`) and linked into `Readme.Core.Tests`.

### Task 1.2: Mac registry

**Files:**
- Create: `Readme/Formats/BookFormat.swift` (protocol: `id`, `sniff(header:)`, `inspect(_:) throws`, `cleanTitle(_:fileName:)`)
- Create: `Readme/Formats/BookFormats.swift` (`all`, `detect(_:)` magic first then extension, `format(of:)`)
- Create: `Readme/Formats/EPUBFormat.swift` (absorbs `EPUBInspector`)
- Modify: `Readme/Library/BookImporter.swift` (`importBook`, `finish`), `Readme/Reader/BookScheme.swift` (book MIME), `Readme/Reader/ReaderWindowController.swift` (open panel types), `Readme/Library/ShelfDrops.swift`, `Readme/Library/CurrentBookShelf.swift`, `Readme/Library/LibraryBundle.swift`, `Readme/Library/LibraryImporter.swift`, `Readme/Library/LibraryExporter.swift`, `Readme/Library/Book.swift` (computed `format`)
- Delete: `Readme/Library/EPUBInspector.swift` (after its tests move)
- Test: `ReadmeTests/BookFormatsTests.swift`, existing `EPUBInspector` tests moved to `EPUBFormatTests`

- [x] Write failing tests for `detect` (magic beats extension; unknown → nil) and `format(of:)`. Done: `BookFormatsTests`, seen failing first.
- [x] Implement, switch callers, run `scripts/test.sh`. Done. `ZipArchive` moved out of `EPUBInspector.swift` into its own file. `ShelfDrops`, `CurrentBookShelf` and `LibraryExporter` needed no change (only user-facing text, or the bundle field Task 2.4 renames).
- [x] `ImportError.notAnEPUB` stays for now; Phase 2 renames it. So do `BundleItem.epub` and `extractEPUB` (Task 2.4), which existing tests call.

### Task 1.3: Windows registry

**Files:**
- Create: `windows/Readme.Core/Formats/IBookFormat.cs`, `BookFormats.cs`, `EpubFormat.cs`
- Modify: `windows/Readme.Core/Library/BookImporter.cs`, `windows/Readme.Core/Model/Book.cs`, `windows/Readme.App/Reader/BookScheme.cs`, `windows/Readme.App/Shell/AppCoordinator.cs` (filters from the registry), `windows/Readme.Core/Library/LibraryBundle.cs`, `windows/Readme.Core/Library/LibraryImporter.cs`, `windows/Readme.Core/Library/Shelf.cs`, `windows/Readme.App/Library/LibraryView.cs`
- Test: `windows/Readme.Core.Tests/BookFormatsTests.cs`

- [x] Same tests and behaviour as Task 1.2. Paths checked at `ab06cf5`. Done; `EpubInspector` was in `Zip/`, and `ImportError` moved to `Zip/ImportError.cs` in the same namespace. `Readme.App` type-checks on macOS; not run on Windows.

### Task 1.4: Web split

**Files:**
- Create: `Readme/Web/formats/index.js`, `Readme/Web/formats/epub.js`, `Readme/Web/renderers/reflowable.js`, `Readme/Web/renderers/fixed.js` (stub)
- Modify: `Readme/Web/bridge.js`

- [x] Move `prepareSections`, `removeConnectionHints`, the zip check, section search, `SectionProgress` setup and timing into `formats/epub.js`. Done, with contents fractions and selection fractions; `withTimeout`/`finite` went to `Web/util.js`.
- [x] `renderers/reflowable.js` wraps the paginator: `atStart`, `atEnd`, `render()`, page number, overlayer, `rendered` promise. Done (`feet`, `contents()`, `setStyles`, `goTo`, `element` too). `renderers/fixed.js` is a stub that throws.
- [x] `bridge.js` picks the adapter from the first bytes and passes foliate a real file name and type, then talks only to the adapter and renderer. Done; the CFI marker check and column maths stay in `bridge.js` until Phase 3.
- [x] `readmeBridge` API unchanged. `bookInfo()` adds `format` and `capabilities`.

### Task 1.5: Capabilities in the UI

**Files:**
- Modify: `Readme/Reader/BookWebView.swift` (decode capabilities), `Readme/Reader/ReaderToolbar.swift`, reader settings UI, Go to Page and Find entry points
- Modify: `windows/Readme.App/Reader/ReaderView.cs`, `ReaderView.Tools.cs`, `Tools/ReaderToolbar.cs`, `Tools/Panels.cs` (all under `windows/Readme.App/Reader/`)

- [x] Each control that only makes sense for some formats checks a capability. All are on for EPUB. Done for text settings (Aa menu, A−/A+, ⌘+/⌘−), Find, highlights (sidebar and selection bar) and time left, in the toolbar, the window's commands and the Mac menus. `spreads` and `zoom` have no control yet; Phases 3 and 4 use them.

### Task 1.6: Association tests and a test-only format

**Files:**
- Test: `ReadmeTests/FormatManifestTests.swift`, `windows/Readme.Core.Tests/FormatManifestTests.cs`

- [x] Fail when the registry, `project.yml` `CFBundleDocumentTypes`, `Package.appxmanifest` or `windows/installer/Readme.iss` differs from `formats.json`. Done; the Mac test reads the built app's Info.plist (what `project.yml` makes) and also checks the web adapter's capabilities. Seen failing on a changed manifest on both platforms.
- [x] Register a format that exists only in the test targets; prove it imports and opens without edits outside its own files and the manifest. Done: `TestOnlyFormatTests` (Mac: imports and opens; Windows: imports). Its web adapter rides on `BookFormat.webAdapter`.

**Acceptance:** all existing tests and golden bundles pass unchanged. `rg -i epub Readme windows --type swift --type cs` finds EPUB only in `Formats/`, `formats/epub.js`, user-facing strings and tests. The test-only format imports and opens.

**Status (Phase 1, on `feature/pdf-support`):** Mac `scripts/test.sh`: 749 run, only `PageShortcutTests/aPageNumberSurvivesAFontSizeChange()` fails, as it does on `claude/pdf-format-plan`. `Readme.Core.Tests`: 307/307 (run on macOS). The grep finds, besides those places, the Windows self-checks (tests) and exactly the identifiers Phase 2 renames: `notAnEPUB`/`NotAnEpub`, `BundleItem.epub`/`Epub`, `extractEPUB`/`ExtractEpub`. The Windows app and self-checks are not run (no Windows machine here).

---

## Phase 2: Import and library for PDF (2 days)

PDFs on the shelf like EPUBs. All of it is the `pdf` manifest entry plus `PDFFormat` on each side.

### Task 2.1: Manifest entry and inspector

**Files:**
- Modify: `Readme/Formats/formats.json` (`pdf`: `.pdf`, `application/pdf`, `com.adobe.pdf`, magic `%PDF-` within the first 1,024 bytes, `layout: fixed`, capabilities: search, highlights, zoom, spreads; no textSettings, no timeLeft)
- Create: `Readme/Formats/PDFFormat.swift`, `windows/Readme.Core/Formats/PdfFormat.cs`
- Create: `Readme/Formats/PDFTitle.swift`, `windows/Readme.Core/Formats/PdfTitle.cs`
- Test: `PDFFormatTests`, `PDFTitleTests` on both platforms

- [x] `inspect`: scan first and last 1 MB for `/Encrypt`; `/Filter` other than `/Standard` → copy-protected.
- [x] `PDFTitle.clean`: drop empty, "untitled", names ending `.doc`/`.docx`/`.pdf`, the "Microsoft Word - " prefix; fall back to the file name **[guess]** rules.

### Task 2.2: Passwords and errors

**Files:**
- Modify: `Readme/Web/formats/pdf.js` (reject with a fixed code on `PasswordException`), `Readme/Reader/BookWebView.swift`, `Readme/Library/BookImporter.swift` (`ImportError`), `Readme/Library/ShelfDrops.swift`, Windows equivalents and `Shelf.cs`

- [x] `.notAnEPUB` → `.notABook`: "This file isn't an EPUB or PDF book."
- [x] New `.passwordProtected`: "This PDF needs a password, so it can't be opened here."
- [x] Cover: patch foliate `pdf.js` `getCover` to render page 1 with its long side at 1,200 px (`CoverImage.maxSide`) **[code]**.

### Task 2.3: Associations and pickers

**Files:**
- Modify: `project.yml` (`CFBundleDocumentTypes` "PDF Document", `com.adobe.pdf`, `LSHandlerRank: Alternate`), `windows/Readme.App/Package.appxmanifest`, `windows/installer/Readme.iss` (`Readme.pdf` ProgID, `.pdf\OpenWithProgids`, `SupportedTypes`, `Capabilities\FileAssociations`), `Readme/Library/CurrentBookShelf.swift` ("Any EPUB or PDF will do."), `LibraryView.cs` empty-shelf line

- [x] Association tests from Task 1.6 go green.

### Task 2.4: Bundles

**Files:**
- Modify: `LibraryBundle`, `LibraryImporter`, `LibraryExporter` on both platforms, `docs/readmelibrary-format.md`
- Create: golden bundles holding a PDF, from each app, in `ReadmeTests/Fixtures/Golden`

- [x] Write `book.<ext>`, read any registered entry, rename `extractEPUB` → `extractBook`.
- [x] `formatVersion` 2 only when a bundle holds a non-EPUB book.

**Acceptance:** a dropped text PDF gets title, author and cover. The same PDF twice is one book. Password, ADEPT and renamed-text fixtures give their own messages. Readme is in Open With for PDFs on both platforms without becoming the default. A PDF goes Mac → Windows → Mac in one bundle. An EPUB-only export is `formatVersion` 1.

**Status (Phase 2, on `feature/pdf-support`):** Mac `scripts/test.sh`: 768 run; besides the old `PageShortcutTests` failure, only curl, swipe and frame-timing tests fail, and they fail the same on the Phase 1 commit on this machine today (its display state), so not this phase. `Readme.Core.Tests`: 339/339. Differs from the plan: import reads a fixed-layout book through `readmeBridge.details` (the adapter alone, no pages laid out), as `renderers/fixed.js` is Phase 3; EPUB import is unchanged. Golden `windows-pdf.readmelibrary` and `mac-pdf.readmelibrary` open on both. Not run: the Windows app, its self-checks, and a real Open With on either platform.

---

## Phase 3: Reading core (4 days)

Read a PDF end to end, without the curl's extras. The web steps land in `formats/pdf.js` and `renderers/fixed.js`; `bridge.js` gains no PDF branches.

### Task 3.1: `formats/pdf.js`

- [x] `open()`: `PDFDataRangeTransport` on the ranged reads.
- [x] Place rules: `page` = index + 1, `pageCount` = page count, `fraction` = index / page count, one location per page, marker comparison by page index, no time left.
- [x] Contents: await `book.resolveHref(href)`; fraction = index / page count.
- [x] Expose `pdf.getPageLabels()` as page labels.

### Task 3.2: Patch foliate `pdf.js`

- [x] Clear canvas, `.textLayer` and `.annotationLayer` before each redraw; cancel the previous `RenderTask`.
- [x] Keep at most 12 pages; revoke their URLs and call `page.cleanup()`; `book.destroy()` from `view.close()`.
- [x] Annotation layer: a real `linkService.goToDestination` through `bridge.js` navigation; external links stay blocked.
- [x] A page that fails to render shows "This page could not be displayed".
- [x] Test: zoom, resize, zoom: one span per text item.

### Task 3.3: Patch `fixed-layout.js` and finish `renderers/fixed.js`

- [x] `atStart`, `atEnd`, public `render()`, a `rendered` promise that resolves when each frame's `onZoom` drawing is done, `getContents()` with `index` and `overlayer`, a `create-overlayer` event per frame, a footer cell for the page number, `setSpread()`.

### Task 3.4: Native reading

**Files:**
- Modify: `Readme/Reader/SpreadLayout.swift` (new `pdfColumns`: two pages when each is at least 60% of the window's height at fit page **[guess]**), `Readme/Reader/ReaderWindowController.swift`, `GoToPageField.swift` (labels such as "iii"), spine shadow over a single centred page (find the file with `rg -l Spine Readme`), Windows `ReaderView.cs` and tools
- Test: `BookWebViewTests`, `PositionStabilityTests` PDF cases

- [x] Page 1 alone on the right, then 2–3, 4–5. One column or a portrait window shows one page.

**Acceptance:** turning by key, click and swipe. Reopen lands on the same page after a resize. Contents and in-PDF links jump. Go to Page reaches 7 and "iii". Go to End finishes the book; the 10-page fixture's last spread finishes too. Marker on page 5 is found. All EPUB tests still pass.

**Status (Phase 3, on `feature/pdf-support`):** met on the latest macOS. `PDFReadingTests` (21: spreads with page 1 alone, one column, ends, Go to End, the 10-page fixture finishing at 0.9, reopen after a resize, labels, contents levels and pages, page, named and web links, the marker by page, zoom–resize–zoom drawing the text once, the 12-page cache, settling hidden), `PDFWindowTests` (5: two pages in a landscape window and one in a portrait one, turning, Go to Page by label, Go to End, reopen after a resize), `BookFrameTests` and `GoToPageTests` cover it. Written after the code, so seen failing by breaking `atEnd` and the text layer's clearing (5 failures). Mac `scripts/test.sh`: 799 run; besides the two `BookFrameTests` width checks since fixed (their comparison, not the frame), fails only the curl, swipe, frame-timing and `PageShortcutTests` tests that fail on this machine before this phase, and a timing test that passes alone. `Readme.Core.Tests`: 344/344; `Readme.App` type-checks. Differs from the plan: the fixtures this phase needs (`pdf-book.pdf`, `pdf-short.pdf`) are made now, by `scripts/make_fixtures.py`; links follow through foliate's own click handler rather than `goToDestination`; a spread of two pages is at its first page; import still reads a PDF through `readmeBridge.details`. Not run: the Windows app and its self-checks (no PDF steps yet, Task 6.2), and a single page that fails to draw (Phase 6's broken fixtures).

---

## Phase 4: Curl, zoom and Night (3 days)

### Task 4.1: Curl

- [x] `settled()` waits on `renderer.rendered` and uses the public `render()` when hidden.
- [x] Check `Readme/Curl/SpreadCache.swift` and `windows/Readme.App/Reader/Curl/BookSpreads.cs` need no change; measure memory with two web views holding the same PDF.

### Task 4.2: Zoom

- [x] `ReaderCommand` bigger/smaller text step zoom 100%–400% when `capabilities.zoom`; ⌘0 / Ctrl+0 back to fit; fit width in the toolbar.
- [x] New `bridge.js` `setZoom()` sets foliate-fxl's `zoom` attribute.
- [x] Past fit: turns without the curl, trackpad pans, Windows `forwardInput` stops cancelling the wheel.

### Task 4.3: Themes and caps

- [x] `setTheme()` filters `foliate-view::part(filter)`: Sepia tint; Night `invert(0.92) hue-rotate(180deg)`. Highlights stay outside the filter **[guess]**.
- [x] Render scale ≤ min(devicePixelRatio, 2) × zoom, each page capped near 16 M pixels.

**Acceptance:** curl shows the real next spread, never blank. At 200% the page pans and arrows turn. Poster fixture renders. 500 turns through the 2,000-page fixture stay inside the Phase 0 budget.

**Status (Phase 4, on `feature/pdf-support`):** met on the latest macOS. `PDFReadingTests` (31: settling waits for slow pages to be drawn; zoom steps 100–400% and back; a zoomed page pans to every edge; fit width; turning while zoomed keeps the zoom and the place on the page; Night and Sepia filter the page alone, not its highlights or number; 400% within 2× the screen and 16 M pixels; the poster whole at fit and 400%), `PDFWindowTests` (8: the text size commands zoom, ⌘0 and ⌘2 fit, a zoomed book fills the desk, turns without the curl and lets the wheel pan, the next book opens at fit, an EPUB doesn't zoom), `SpreadCacheTests/aPDFsLandingsMatchTheirPreviews` (paper and Night), `BookFrameTests`, `BookCapabilitiesTests`, `ReaderCommandsTests`, `ShortcutsHelpTests`. Measured (`PDFBudgetTests`, opt-in): 500 spreads of the 2,000-page fixture at 9 ms a turn and its drawing (p95 15 ms), 12 pages kept, 138 MB once settled (a 357 MB peak straight after 500 turns at ~100 a second is collection catching up); two views on one PDF 122 + 144 MB. Mac `scripts/test.sh`: 815 run, fails only `PageShortcutTests/aPageNumberSurvivesAFontSizeChange`, which failed before this work. `Readme.Core.Tests` 349/349; `Readme.App` type-checks. Differs from the plan: a number for foliate-fxl's `zoom` is a multiple of fit page; zoomed (or at fit width) the book fills the desk, as fit width was otherwise fit page; fit width is ⌘2 / Ctrl+2, as in Acrobat; the zoomed view has no scroll bars; the theme reaches the page as a name beside the CSS. Not run: the Windows app (wheel panning in WebView2 untried), a real trackpad, macOS 14.0. Open time for the 2,000-page fixture is 454–522 ms in a hidden view against "open under 250 ms" (Phase 0 timed `getDocument` alone): for Task 6.3.

---

## Phase 5: Selection, highlights and search (4 days)

### Task 5.1: Selection

- [x] Port PDF.js's own text layer selection handling into foliate `pdf.js`; visible `::selection` over the canvas.

### Task 5.2: Highlights

- [x] With the overlayer from Phase 3, `addAnnotation` draws on PDF pages; redraw after each text layer redraw.

### Task 5.3: Re-anchoring

- [x] `bridge.js` `resolveHighlight(cfi, text)`: if the CFI fails or its words differ, find `text` on that page, use the first match, post `highlight-moved` so `HighlightStore` saves the new CFI.

### Task 5.4: Search

- [x] `formats/pdf.js` `search()`: per page, `getTextContent()`, join items, run `searchMatcher`. Each result keeps page, outline chapter and matched words with context.
- [x] Going to a result renders the page, then finds those words in its text layer to make the range to flash. Keep the generation check and limit.

### Task 5.5: Scans

- [x] No text on the first 5 pages → `hasText: false`; the app says once, "This PDF is scanned pages, so it has no text to search or highlight."

**Acceptance:** on both platforms a sentence across a line break can be highlighted and comes back on the same words after reopen, zoom, resize and theme change. Search finds every match in the text fixture with the right pages. The scan gives the notice; the OCR'd scan searches and highlights.

**Status (Phase 5, on `feature/pdf-support`):** met on the latest macOS. `PDFTextTests` (19: a selection across a line break reports its words, shows over the page, and keeps PDF.js's end-of-content block after the words being stretched; a highlight is on its words, after a zoom and back, after turning away and back, given before open, and made at fit then reopened at 200% in Night in its own colour; one on other words or at a place that's gone is found by its words and the app told, one on its words or whose words aren't on the page stays; search finds all 48 matches with pages and outline entries, across a line break, stops at the limit, and a match glows on its words; a scan has no text, an EPUB and the OCR'd scan do, and the OCR'd scan searches and highlights), `PDFWindowTests` (10: the scan's notice once, none for the OCR'd scan), `HighlightWindowTests/aPDFHighlightFoundByItsWordsIsSavedThere`, `HighlightStoreTests` (move ×2). Mac `scripts/test.sh`: 845 run; fails `PageShortcutTests/aPageNumberSurvivesAFontSizeChange` (failed before this work) and three `CurlViewTests` press-during-curl tests, which fail the same on the Phase 4 commit on this machine today. `Readme.Core.Tests` 355/355 (`HighlightStore.Move`, `ScanNotice`); `Readme.App` type-checks. Differs from the plan: the app gives the page each highlight's words beside its CFI (`setHighlights(cfis, color, texts)`, `addHighlight(cfi, text)`) instead of a `resolveHighlight` call, and only a format with `findsHighlightsByText` (PDF) is re-anchored, as an EPUB selection's text can differ from its range's; a search match's place carries where its words are (`epubcfi(/6/14[readme-words-41-4])`) and `flash()` finds them in the drawn text layer (`matchRange`); "says once" is once per book per launch, and not when the marker's notice is shown; Find and highlights stay on for a scan; the fixtures are `pdf-scan.pdf` and `pdf-scan-ocr.pdf`, made by `scripts/make_fixtures.py` (OCR text as render mode 3, not by ocrmypdf); PDF.js's copy-text normalisation isn't ported. After review: whether a PDF has text is its own call (`readmeBridge.hasText()`, true, false or null when it couldn't be told), asked once the book is laid out, so opening never waits on it; a match's place counts UTF-16 units, so letters beyond the Basic Multilingual Plane don't shift its glow (`pdf-astral.pdf`); highlights the app gives wait for the pages on show to finish drawing before being found by their words, as a page's text is drawn in parts (`pdf-dense.pdf`). Not run: the Windows app and its self-checks, real mouse selection in WebKit and WebView2, macOS 14.0.

---

## Phase 6: Fixtures, hardening and release (3 days)

### Task 6.1: Fixtures

**Files:** `scripts/make_fixtures.py`, `ReadmeTests/Fixtures/`

| Fixture | What it is | Expected | Made by |
| --- | --- | --- | --- |
| `text.pdf` | 12 pages, 3-level outline, labels i–iv then 1–8, links, title, author | full reading | script |
| `short.pdf` | 10 pages | last spread finishes | script |
| `mixed-sizes.pdf` | portrait, landscape, double-width | sensible spreads | script |
| `rotated.pdf` | `/Rotate 90` | upright, cover too | script |
| `no-outline.pdf` | no outline, no metadata | file name as title | script |
| `huge.pdf` | 2,000 pages, not committed | fast open, budget holds | script at test time |
| `big-page.pdf` | 200 × 200 in page | lower resolution, not blank | script |
| `scanned.pdf` | JPEG pages, no text | notice | script |
| `scanned-jpx.pdf` | JPEG 2000 pages | images show | img2pdf, committed |
| `scanned-ocr.pdf` | images + invisible text | search, highlights | ocrmypdf, committed |
| `cjk.pdf` | non-embedded Japanese font | right glyphs | committed |
| `standard-fonts.pdf` | Helvetica, Times not embedded | right glyphs | script |
| `forms.pdf` | AcroForm | read-only | committed |
| `encrypted-user.pdf` | AES-256 user password | password message | qpdf, committed |
| `encrypted-owner.pdf` | owner password only | opens | qpdf, committed |
| `drm-adept.pdf` | `/Filter /EBX_HANDLER` | copy-protected | script |
| `broken-truncated.pdf` | cut halfway | recovers or unreadable, never hangs | script |
| `broken-garbage.pdf` | `%PDF-` then junk | unreadable within the timeout | script |
| `not-a-pdf.pdf` | renamed text | not a book | script |

### Task 6.2: Tests

- [x] Mac: `PDFFormatTests`, `PDFTitleTests`, PDF cases in `BookImporterTests`, `LibraryBundleTests`, `BookWebViewTests`, `SearchBridgeTests`, `HighlightBridgeTests`, `PositionStabilityTests`, `CurlViewTests`. Re-time `scripts/test-timings.json`.
- [x] Windows: format, bundle and importer tests in `Readme.Core.Tests`; PDF steps in `SelfChecks.cs`.

### Task 6.3: Docs and notices

- [x] `THIRD_PARTY_NOTICES.md`: PDF.js (Apache-2.0), Foxit and Liberation fonts, Adobe CMaps (confirm licence **[guess]**).
- [x] README features, `docs/windows-store-listing.md`, release notes, `docs/formats.md`.
- [x] Performance pass against the Phase 0 budgets on an M1 Mac and an ARM Windows PC.

**Status (Phase 6, on `feature/pdf-support`):** met on the latest macOS. Fixtures (`scripts/make_fixtures.py`, the same bytes on every run): the plan's set under the `pdf-*` names the earlier phases gave them, plus `pdf-mixed-sizes`, `pdf-rotated`, `pdf-forms`, `pdf-password-aes` (AES-256, revision 6, through the `openssl` command line; PDFKit opens it with its password), `pdf-lost-page`, `pdf-truncated` and `pdf-garbage`; the standard-fonts case is `spike-text.pdf` (Helvetica and Times, not embedded), the huge one `--measure`'s `text-2000.pdf`. They found two bugs, fixed in foliate's `pdf.js`: a page turned by `/Rotate` had its text layer unturned (PDF.js's rotation rules are in its `pdf_viewer.css`, not bundled), so the words to select, and its links, lay across the drawing; and a form's fields had inputs that could be typed into (now `renderForms: false`, the fields drawn as filled in). Tests: `BookImporterTests` (an AES password, junk and a cut-off file refused within 10 s; a rotated PDF's cover landscape; a form and a lost page import), `PDFReadingTests` (35: rotated upright with its words across it, mixed sizes each in its own shape and order, a form with nothing to type into, a lost last page saying so at the end), `PDFTextTests/aHighlightOnARotatedPageCoversItsDrawnWords` (seen failing without the rotation rules), `PDFFormatTests`, `GoldenFilesTests` (both PDF goldens now hold a place, a highlight and a marker; the Windows one is written by `Readme.Core`), `PDFBudgetTests/openingAndSearchingTwoThousandPages`; Windows `PdfFormatTests` and `GoldenFilesTests`, and `--checks <dir> pdf <fixtures>` in `SelfChecks.cs`. Mac `scripts/test.sh`: 857 run; fails only `PageShortcutTests/aPageNumberSurvivesAFontSizeChange` (before this work), the three `CurlViewTests` press-during-curl tests and `RapidTurnTests/heldKeyStopsOnRelease` (timing on this machine, as in Phase 5). `scripts/test-timings.json` re-timed from that run. `Readme.Core.Tests` 362/362; `Readme.App` type-checks. Performance on an M4 (no M1 or ARM Windows PC here): opening the 2,000-page fixture takes 196–201 ms in a view that has opened a book before and 469 ms in a new one (the reader page and PDF.js starting: 165–269 ms for 12 pages), so Phase 4's 454–522 ms was the first open; a turn and its drawing 10 ms (p95 16 ms); a search reading all 2,000 pages 3.0 s. Differs from the plan: a file cut off halfway with no cross-reference table is refused, as PDF.js won't mend it, in about 0.1 s; a page lost in the middle of a PDF ends the book there, as PDF.js counts pages up to it, so the fixture loses its last; release notes are GitHub's own, and the Store's "What's new" line is drafted in `docs/windows-store-listing.md`. Not run: the Windows app and its self-checks, macOS 14.0, the M1 and ARM Windows timings. After the whole-branch review: a page with a named-action link (LaTeX beamer's Next Page) no longer shows "could not be displayed" (the rest of PDF.js's link service is stubbed, and the link layer fails alone); a destination given by page number leads there, where an outline entry of one stopped the PDF opening; the encryption check skips the strings in the dictionary, so `<<` or `>>` in `/O` or `/U` no longer makes a password-protected PDF read as copy-protected (both platforms); fixture `pdf-actions.pdf`. Mac `scripts/test.sh` 861 run with the same five failures; `Readme.Core.Tests` 363/363. After hand testing: zoomed or at fit width, two pages draw the spine's shadow on their own inner edges (`foliate/fixed-layout.js`, its colours in `renderers/fixed.js`), so it pans with them, where the app's own stays hidden; and a press turns zoomed pages as one sheet across the view, from a picture of it before the move and one once the new place is drawn at the same zoom (`TurnCoordinator` `turnSheet` on both platforms), a crossfade with less motion, while a swipe still pans and a press overtaking one just moves. Tests: `PDFReadingTests` (the spine on zoomed spreads, none one page across, each theme's colour), `CurlViewTests` and Windows `TurnCoordinatorTests` (a zoomed turn forward and back, with less motion, without pictures in the cache, presses in quick succession, past the end, and on Windows a zoomed swipe).

---

## Risks

| Risk | Likelihood | Mitigation |
| --- | --- | --- |
| Module worker or WebAssembly won't run from `readme-book://` | Medium | Phase 0 first; `blob:` worker; main-thread worker last |
| PDF.js needs newer JavaScript than macOS 14's WebKit | High with the modern build | Legacy build; test on macOS 14.0 |
| Selection jumps or over-selects in WebKit and Chromium | High | Port PDF.js's selection handling; accept rough edges in v1 |
| Curl pictures blank | High without the fix | `rendered` promise awaited by `settled()` |
| Memory with visible + offscreen views | Medium | ranged reads, 12-page cache, canvas caps, Phase 0 budgets |
| Highlight CFIs drift on a PDF.js upgrade | Medium | pin; re-anchor by text; run highlight tests before upgrading |
| Format layer changes how EPUBs behave | Medium | Phase 1 has no visible change; all tests and goldens must pass |
| Ranged reads slow | Low–medium | fall back to the whole-Blob read and warn above a size |
| Junk PDF titles | High | `PDFTitle.clean` with file-name fallback |
| Bundles hit the 4 GB cap sooner | Medium | existing "Export fewer books at a time" message **[code]** |

## Effort

| Phase | Days | Confidence |
| --- | --- | --- |
| 0. Spike | 2 | Medium |
| 1. Format layer | 4 | Medium |
| 2. Import and library | 2 | High |
| 3. Reading core | 4 | Medium |
| 4. Curl, zoom and Night | 3 | Medium |
| 5. Selection, highlights and search | 4 | Low |
| 6. Fixtures and release | 3 | High |
| **Total** | **22** | **range 18–28** |

## Adding a format later

A manifest entry, a native adapter on each side, a web adapter and fixtures; the association tests fail until `project.yml`, `Package.appxmanifest` and `windows/installer/Readme.iss` list it.

| Format | How | Effort |
| --- | --- | --- |
| MOBI, AZW3 (DRM-free) | foliate `mobi.js`, reflowable | 3 days **[guess]** |
| FB2, FBZ | foliate `fb2.js`, reflowable | 2 days **[guess]** |
| CBZ | foliate `comic-book.js`, fixed | 3 days **[guess]** |
| CBR | needs a RAR decoder with a fitting licence | 5+ days **[guess]** |
| TXT, Markdown | own adapter building HTML sections | 3–4 days **[guess]** |
| DjVu | no foliate reader; WebAssembly decoder | 8+ days **[guess]** |

foliate `78914ae` already has `mobi.js`, `fb2.js` and `comic-book.js`, and `makeBook` routes to them; Readme bundles none of them **[code]**.

## Open questions for Rajan

1. Page 1 alone on the right like a book (planned), or pair from page 1?
2. Night inverting photos in PDFs: fine for v1?
3. Password PDFs: refuse in v1 (planned), or ask at each open?
