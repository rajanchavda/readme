# Book formats

Readme reads each kind of book through a format adapter: EPUB and PDF. `Readme/Formats/formats.json` lists every format, and the tests on both platforms fail when an app, its file associations or its web adapters disagree with it. Neither app ships the file: each side holds its own copy of the values, and the manifest is what they are checked against.

## Fields

| Field | Meaning |
| --- | --- |
| `id` | Short lowercase name. The web adapter is `Readme/Web/formats/<id>.js`, and `bookInfo()` reports it as `format`. |
| `name` | What the file type is called in pickers and Open With, such as "EPUB book". |
| `extensions` | File name extensions without the dot, lowercase. Used for pickers, drops, associations and as the fallback when the bytes don't say. |
| `mimeTypes` | The first one types the book when the reader page fetches it, and the Windows association uses it. |
| `utType` | The macOS uniform type identifier, for `CFBundleDocumentTypes` and the open panel. |
| `handlerRank` | `default`: Readme offers to be the default app. `alternate`: Readme only appears in Open With, and never takes the type over (`LSHandlerRank: Alternate` on Mac, Open With only on Windows). |
| `magic` | How to tell the format from its first bytes: a list of `{ offset, bytes }`, bytes in hex. Any entry that matches is enough. With `within: n`, the bytes may start anywhere from `offset` up to `offset + n`. Magic is checked before the extension, so a renamed file is still found. |
| `storedExtension` | The library keeps the book as `<id>.<storedExtension>` in its Books folder. |
| `bundleEntry` | The book's name inside its folder in a `.readmelibrary` file (`books/<id>/<bundleEntry>`). |
| `layout` | `reflowable`: text that flows into pages (foliate's paginator). `fixed`: pages of a set size (foliate's fixed layout). |
| `capabilities` | What the reader offers for the format. The UI reads these, never the format's name. |

### Capabilities

| Capability | Turns on |
| --- | --- |
| `search` | Find in the book. |
| `highlights` | Selecting text to highlight, and the highlights list. |
| `textSettings` | Font, size, line spacing and column width. |
| `zoom` | Zooming the page in and out. |
| `timeLeft` | Minutes left in the chapter, on the shelf and in the reader. |
| `spreads` | Two pages side by side. |

## Where a format lives

| Place | Mac | Windows |
| --- | --- | --- |
| Native adapter (sniffing, DRM and password checks, title cleanup) | `Readme/Formats/<Name>Format.swift`, a `BookFormat` | `windows/Readme.Core/Formats/<Name>Format.cs`, an `IBookFormat` |
| Registry | `BookFormats.standard` in `Readme/Formats/BookFormats.swift` | `BookFormats.Standard` in `windows/Readme.Core/Formats/BookFormats.cs` |
| Web adapter (opening, preparing, places, search) | `Readme/Web/formats/<id>.js`, listed in `Readme/Web/formats/index.js` | the same file |
| Associations | `project.yml` `CFBundleDocumentTypes` | `windows/Readme.App/Package.appxmanifest` and `windows/installer/Readme.iss` |

The web renderers are `Readme/Web/renderers/reflowable.js` and `Readme/Web/renderers/fixed.js`. `bridge.js` talks only to an adapter and a renderer, and has no branches by format.

## Adding a format

1. Add its entry to `formats.json`.
2. Write the native adapter on each side and add it to the registry.
3. Write `Readme/Web/formats/<id>.js` and add it to `formats/index.js`. It exports `id`, `capabilities`, `sniff(bytes)` and `open(file)`; see `formats/epub.js`.
4. Add the associations (`project.yml`, `Package.appxmanifest`, `Readme.iss`).
5. Run the tests. `FormatManifestTests` on each platform says what still disagrees with the manifest.
6. Add its fixtures to `scripts/make_fixtures.py`, made by the script so they're the same on every run, beside the PDF set: what a good book reads like, and each kind of file the format refuses or must survive (locked, copy-protected, cut off, junk, a renamed file of another kind). Both platforms' tests read `ReadmeTests/Fixtures/`.

The PDF set, all `pdf-*.pdf` except the Phase 0 `spike-*.pdf`: a 12-page book with labels, an outline and links (`pdf-book`), a 10-page one (`pdf-short`), mixed page sizes, `/Rotate 90`, a form, links with a named action and page-number destinations (`pdf-actions`), a poster-sized page, a scan and an OCR'd scan, a lost page, the import set (`pdf-text`, a late header, no title, an RC4 user password, an AES-256 user password, an owner password only, Adobe ADEPT, a renamed text file), a page of 150 rows, letters beyond the Basic Multilingual Plane, a file cut off halfway and a header followed by junk. `make_fixtures.py --measure <dir>` makes the large ones the budget tests read (300 and 2,000 pages, a 100 MB scan), which aren't committed.

`ReadmeTests/TestOnlyFormatTests.swift` adds a format that exists only in the tests and imports and opens a book with it, which keeps this list honest (`windows/Readme.Core.Tests/TestOnlyFormatTests.cs` imports it). Its web adapter lives in the test file too: a native format can carry its web adapter's source (`BookFormat.webAdapter`, nil for the app's own formats), and `BookWebView(frame:formats:)` adds it to the reader page before the page's modules load, by pushing it onto `globalThis.readmeFormatQueue`, which `formats/index.js` reads.

## The web adapter

`open(file)` answers with `{ book, …rules }`: `book` is what foliate's `<foliate-view>` opens, and the rules are how places work in the format, which `bridge.js` calls instead of knowing the format:

| Rule | Answers |
| --- | --- |
| `fraction(detail)` | How far through the book the spread starts, 0 to 1, from foliate's `relocate` detail. |
| `page(detail)`, `pageCount(detail)` | The page the spread starts on (from 1), and how many pages there are. |
| `chapterMinutesLeft(detail)` | Minutes left in the chapter, or 0 for a format with no `timeLeft`. |
| `selectionFraction(view, index, range)` | How far into the book a selection in section `index` starts. |
| `tocFraction(href)` | Where a contents entry leads, as a fraction of the book. Throws for a link that leads nowhere. |
| `search(view, query, limit, isCurrent)` | `{ matches, isCapped }`, or null once `isCurrent()` is false. |

A format of fixed pages (PDF) adds these, each optional; `bridge.js` uses its own way where one is missing:

| Rule | Answers |
| --- | --- |
| `pageLabel(detail)` | The printed label of the spread's first page ("iii"), or null when it's just the page's number. Shown in the page's corner and given to the app as `ReaderLocation.pageLabel`. |
| `pageLabels()` | Every page's label, in order, for Go to Page, or null. |
| `indexOfPage(page)` | The section that is page `page`, so Go to Page goes straight there instead of measuring. |
| `holdsMarker(view, marker, { indexes, atEnd })` | Whether the spread showing sections `indexes` holds the marker, instead of comparing CFIs. |
| `pageAspect` | Not a function: the first page's width over its height, which `bookInfo()` passes on and the app sizes the book by (`BookFrame`). |
| `hasText()` | Resolves to whether the book has any text to search or highlight (a PDF: any on its first five pages). `bookInfo()` gives it as `hasText`, true where it's missing; the app says once when a book has none. |
| `matchRange(cfi, doc)` | For a search match's place, the words it leads to in `doc`, the section as drawn, so the match glows on them; null for any other place. For a format whose search runs without laying pages out. |

An adapter that exports `findsHighlightsByText = true` (PDF) has a highlight whose CFI no longer leads to the words it was made on found again by them on the same page, the first place they're on it, spacing aside; the app is told (`highlight-moved`) and keeps the new CFI. The app gives the page each highlight's words beside its CFI for this.

An adapter that exports `readsInRanges = true` (PDF) is opened with an object that reads the book in parts as they're asked for (`Readme/Web/bookfile.js`), with the `size` and `slice(a, b).arrayBuffer()` of a `File`, rather than the whole file. The book scheme answers `?length` and `?from=a&to=b` for it.

A PDF's place, as the app stores it, is foliate's locator for its page, `epubcfi(/6/2n)` for page n, and a spread of two pages is at its first page. A place in its text (a selection, a highlight) is a CFI into the page's text layer, which PDF.js 5.5.207 builds. A search match's place is its page's locator with where the words are in the page's text as an id: `epubcfi(/6/14[readme-words-41-4])` is the 4 characters other than white space from the 42nd on page 7. Two pages side by side start with the first alone on the right; `renderer.setColumns(n)` shows two or one.
