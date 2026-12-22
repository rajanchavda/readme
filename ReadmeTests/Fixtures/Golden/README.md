# Golden files

The shared contract between the Mac and Windows apps, in files both test suites read:
`ReadmeTests/GoldenFilesTests.swift` on Mac and `windows/Readme.Core.Tests/GoldenFilesTests.cs` on
Windows. If either app changes one of these formats, the other app's tests fail.

| File | Written by the Mac app as | Dates |
| --- | --- | --- |
| `library.json` | `LibraryStore`, `[Book]`, with `collectionIDs` (always written, even empty), `progress` and `finishedAt` | Seconds since 2001-01-01 UTC, a number (`JSONEncoder` default) |
| `collections.json` | `LibraryStore`, `[BookCollection]`: `id` (upper-case UUID), `name`, `createdAt` | Seconds since 2001-01-01 UTC, a number |
| `highlights.json` | `HighlightStore`, `[Highlight]` | ISO 8601, whole seconds, `Z` |
| `marker.json` | `MarkerStore`, `Marker` | ISO 8601, whole seconds, `Z` |
| `position.json` | `PositionStore`, `ReaderLocation` | none |
| `ids.json` | `BookID.of` for three fixtures | none |
| `windows.readmelibrary` | The **Windows** app's `LibraryBundle.Write`: `no-cover.epub`, pinned, with a highlight, marker and place. See `docs/readmelibrary-format.md` | ISO 8601, whole seconds, `Z` |
| `windows-pdf.readmelibrary` | The **Windows** app's `LibraryBundle.Write`: `pdf-text.pdf` read to its last spread, with a highlight, marker and place in the PDF adapter's locators; `formatVersion` 2, book entry `book.pdf` | ISO 8601, whole seconds, `Z` |
| `mac-pdf.readmelibrary` | The **Mac** app's `LibraryBundle.write`, the same book. Swift's JSON keys are sorted so the bytes don't change between runs | ISO 8601, whole seconds, `Z` |

Other details both sides keep: nil optionals are left out rather than written as `null`; a UUID is
written in upper case; Swift writes `/` as `\/`, and both sides read either form.

Both apps open both PDF bundles. Still to add: an EPUB `.readmelibrary` exported by the Mac app.
