# Quote Picture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn a selected or highlighted passage into a PNG to copy, save or share, on Mac and Windows.

**Architecture:** `QuotePicture` works out the layout (sizes, line breaks, positions) from text, shape and a measuring function, reusing `GeneratedCover`'s fitting; it has no drawing in it. A renderer on each platform draws that layout at exact pixel size. The sheet shows the renderer's own output, so what's seen is what's shared.

**Tech Stack:** Swift, AppKit, SwiftUI, Swift Testing; C# on .NET 10, WinUI 3 (Windows App SDK 2.6.5), xUnit. No new packages.

**Spec:** `docs/superpowers/specs/2026-12-23-quote-picture-design.md`

## Global Constraints

- Names shown: "Quote Picture…" (bar), "Quote Picture" (sheet), "Theme", "Shape", "Font", "Text size", "Highlight colour", "Show", "Hide", "Done", "Save…", "Share…", "Copy".
- Shapes: Square 1080×1080 (440 units wide), Tall 1080×1350 (384), Wide 1920×1080 (512).
- Units: margin 38; passage 36 down to 14 at line height 1.42; title 17 at 1.25; author 15 at 1.3; gap over the title 16.
- Colours come from `ReadingCSS.colors` / `ReadingCss.Colors` and `HighlightColor.hex` / `ToolColors.Highlight`. No new shades. The wash is 30%.
- Generated covers must not change: every new parameter on `fit` / `Fit` has today's behaviour as its default.
- macOS 14 and later. The sandbox entitlements stay as they are.
- Work on `feat/quote-picture`. Never use the `gh` CLI. Commit messages carry no Claude lines. Temporary files go in `scratchpad/` and are deleted afterwards.
- Mac tests: `scripts/test.sh <Suite>`, one suite at most.
- Core tests, from `windows/`: `DOTNET_ROOT=$PWD/../scratchpad/dotnet DOTNET_CLI_HOME=$PWD/../scratchpad/dotnet-home ../scratchpad/dotnet/dotnet test Readme.Core.Tests`.
- Windows app type-check, with the same variables: `dotnet build Readme.App -p:EnableWindowsTargeting=true -p:EnableDefaultPageItems=false -p:EnableDefaultApplicationDefinition=false -p:EnableDefaultXamlItems=false -p:WindowsAppSDKSelfContained=false`. The only error allowed is CS0103 `InitializeComponent`.
- Known Mac failures that aren't this work's: `aPageNumberSurvivesAFontSizeChange`, `booksAddedWhileTheShelfIsShownAllAppear`, `railReachesTheWindowEdgeAndRendersAreSaved`.

## Review Focus

Each has a test in the task named.

1. A passage of several pages: the sheet opens without a pause, the picture ends in "…" after a whole word, and the sheet says so. (Tasks 1, 3, 5)
2. A title with `/`, `:` or `?` in it, or a very long one: Save and Share still get a valid file name. (Tasks 1, 5)
3. Arrow keys, Space and 1–4 while the sheet is open: the book behind doesn't turn and nothing is highlighted. (Tasks 4, 7)
4. Chinese, Arabic or emoji in a passage: no empty boxes, no split characters, Arabic set from the right. (Tasks 1, 2, 5)
5. A display at 150% or 200%: the file is still exactly the size the sheet says. (Tasks 2, 6)

---

### Task 1: Layout on Mac

**Files:**
- Create: `Readme/Reader/QuotePicture.swift`
- Modify: `Readme/Library/GeneratedCover.swift:73-102` (`fit`)
- Test: `ReadmeTests/QuotePictureTests.swift`

**Interfaces:**
- Consumes: `GeneratedCover.Lines`, `HighlightColor`, `Theme`, `BookFont`.
- Produces:
  - `GeneratedCover.fit(_:width:height:start:smallest:lineHeight:cutsAtWords:font:)`; `lineHeight: CGFloat = GeneratedCover.lineHeight`, `cutsAtWords: Bool = false`.
  - `struct Quote: Equatable { var text: String; var title: String; var author: String?; var color: HighlightColor? }`, with `init(passage: String, title: String, author: String?, color: HighlightColor?)`, which tidies the text.
  - `enum QuoteShape: CaseIterable { case square, tall, wide; var name: String; var pixels: CGSize; var unit: CGFloat; var sizeLine: String }`
  - `enum QuotePicture { struct Layout: Equatable { var passage: GeneratedCover.Lines; var passageTop: CGFloat; var title: String; var titleTop: CGFloat; var author: String?; var authorTop: CGFloat; var isCut: Bool } }`, in pixels from the top left.
  - `@MainActor static func QuotePicture.layout(_ quote: Quote, shape: QuoteShape, font: BookFont) -> Layout`
  - `static func QuotePicture.font(_ font: BookFont, size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont`
  - `static func QuotePicture.fileName(for title: String) -> String`

- [ ] **Step 1: Write the failing tests**

```swift
@Test func shapesHaveTheirSizes() {
    #expect(QuoteShape.allCases.map(\.pixels) == [CGSize(width: 1080, height: 1080), CGSize(width: 1080, height: 1350), CGSize(width: 1920, height: 1080)])
    #expect(QuoteShape.wide.unit == 3.75)
    #expect(QuoteShape.square.sizeLine == "1080 × 1080 pixels")
}
@Test func textIsTidied() {
    #expect(Quote(passage: "  Call me\n\n  Ishmael. ", title: "Moby-Dick", author: " ", color: nil).text == "Call me Ishmael.")
    #expect(Quote(passage: "a", title: "b", author: " ", color: nil).author == nil)
}
@Test func aShortPassageIsSetLarge()      // "Call me Ishmael.": size == 36 * unit, !isCut
@Test func aLongerPassageIsSmaller()      // 60 words: between 14 and 36 units, !isCut, lines joined by " " == text
@Test func aPassageTooLongEndsAfterAWord() // "whale " × 4,000: size == 14 * unit, isCut, last line ends "whale…", under 0.5 s
@Test func everythingIsInsideTheMargins()  // every shape × font × (3, 60, 4,000 words): each line's width <= width - 76 units, passage bottom <= titleTop - 16 units, last line's bottom <= height - 38 units
@Test func theFooterIsAtTheBottom()    // Square, Moby-Dick, Herman Melville: titleTop == 361.25 units (886.70), authorTop == 382.5 units (938.86), to 0.01
@Test func noAuthorLeavesNoGap()           // titleTop is 1.3 * 15 units lower than with an author
@Test func aWideTitleEndsInAnEllipsis()    // 300-character title: one line, ends "…", inside the margins
@Test func emojiAndChineseAreNotSplit()    // "👩‍👩‍👧 " × 3,000 and "鲸" × 6,000: no line has a lone part of a character, isCut
@Test func coversAreUnchanged()            // fit(...) with and without the defaults spelled out gives equal Lines
@Test func fileNames() {
    #expect(QuotePicture.fileName(for: "Moby-Dick") == "Moby-Dick quote.png")
    #expect(QuotePicture.fileName(for: "Who/What: Why?") == "Who What Why quote.png")
    #expect(QuotePicture.fileName(for: "///") == "Quote.png")
    #expect(QuotePicture.fileName(for: String(repeating: "鲸", count: 300)).utf8.count <= 255)
}
```

Write the commented ones out with the assertions in their comments.

- [ ] **Step 2:** Run `scripts/test.sh QuotePictureTests`. Expected: doesn't compile, `QuotePicture` not found.
- [ ] **Step 3: Implement.** In `fit`, `cutsAtWords` drops back to the last space before adding "…", unless the line has no space. Only the first 3,000 characters go to `fit`, which is more than any shape holds at 14 units; `isCut` is true when the lines hold less than the whole text. New York is `NSFont.systemFont` with the `.serif` design; the others are the registered files' families. File names: `/ \ : * ? " < > |` and control characters become spaces, runs of spaces become one, the title is cut to 200 UTF-8 bytes at a whole character.
- [ ] **Step 4:** Run `scripts/test.sh QuotePictureTests`, then the suite that covers `GeneratedCover`. Expected: all pass.
- [ ] **Step 5:** Commit: `feat(mac): lay out a quote picture`

### Task 2: Drawing on Mac

**Files:**
- Create: `Readme/Reader/QuoteRenderer.swift`
- Test: `ReadmeTests/QuoteRendererTests.swift`

**Interfaces:**
- Consumes: Task 1; `ReadingCSS.colors(_:)`, `HighlightColor.hex(_:)`.
- Produces: `struct QuoteLook: Equatable { var theme: Theme; var shape: QuoteShape; var showsColor: Bool; var font: BookFont }`; `@MainActor enum QuoteRenderer { static func image(_ quote: Quote, look: QuoteLook) -> CGImage?; static func png(_ image: CGImage) -> Data? }`

- [ ] **Step 1: Write the failing tests**

```swift
@Test func thePictureIsExactlyItsSize()   // each shape: image.width/height == shape.pixels; the PNG decodes to the same
@Test func cornersAreThePageColour()      // each theme: all four corners == ReadingCSS.colors(theme).page, within 2 per channel
@Test func theWashIsBehindWordsOnly()     // .pink, Paper: pixels of page mixed with 30% #e8618c are there, none within 30 units of an edge, none below titleTop
@Test func hidingTheColourRemovesIt()     // showsColor false == a quote with color nil, byte for byte
@Test func arabicIsSetFromTheRight()      // two-word Arabic passage: ink in the right half, none in the left quarter
@Test func chineseIsDrawn()               // "白鲸" and "\u{10FFFF}\u{10FFFF}" give different pictures: a fallback font was found
```

- [ ] **Step 2:** Run `scripts/test.sh QuoteRendererTests`. Expected: doesn't compile.
- [ ] **Step 3: Implement** with a `CGContext` in sRGB at the shape's pixel size, never the screen's scale, drawing each line with Core Text. The wash is one rectangle a line, as wide as its words plus 3 units each side, touching the next line's without overlapping (an overlap would show darker).
- [ ] **Step 4:** Run the suite. Expected: all pass. Write one picture for each theme and shape to `scratchpad/`, look at them beside the mockup, then delete them.
- [ ] **Step 5:** Commit: `feat(mac): draw a quote picture`

### Task 3: The sheet on Mac

**Files:**
- Create: `Readme/Reader/QuoteSheet.swift`, `Readme/Reader/QuoteExport.swift`
- Test: `ReadmeTests/QuoteSheetTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 2; `ShelfStyle`.
- Produces:
  - `@MainActor @Observable final class QuoteModel { init(quote: Quote, theme: Theme, font: BookFont); var look: QuoteLook; private(set) var image: CGImage?; var note: String?; var offersColor: Bool; var isCut: Bool }`
  - `struct QuoteSheet: View { init(model: QuoteModel, onCopy: @escaping () -> Void, onSave: @escaping () -> Void, onShare: @escaping (NSView) -> Void, onDone: @escaping () -> Void) }`
  - `@MainActor enum QuoteExport { static func copy(_ png: Data, to pasteboard: NSPasteboard = .general) -> Bool; static func shareFile(_ png: Data, title: String, in folder: URL = QuoteExport.folder) throws -> URL; static func emptyFolder(_ folder: URL = QuoteExport.folder) }`

- [ ] **Step 1: Write the failing tests**

```swift
@Test func itStartsAtTheReadersTheme()        // QuoteModel(theme: .sepia): look == (sepia, square, showsColor true, font)
@Test func changingAChoiceRedraws()           // shape = .tall: image is 1080×1350
@Test func wordsNotHighlightedOfferNoColour() // color nil: offersColor == false
@Test func aLongPassageSaysItIsCut()          // isCut == true for 4,000 words, false for three
@Test func changingAChoiceClearsTheNote()     // note = "Copied"; look.theme = .night; note == nil
@Test func copyPutsAPNGOnThePasteboard()      // a uniquely named pasteboard: data(forType: .png) == png
@Test func theShareFileHasTheBooksName()      // lastPathComponent == "Moby-Dick quote.png", contents == png
@Test func theFolderIsEmptied()               // two files written, emptyFolder: none left; a missing folder is no error
```

- [ ] **Step 2:** Run `scripts/test.sh QuoteSheetTests`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** `QuoteExport.folder` is `QuotePictures` in `FileManager.default.temporaryDirectory`. Choices use the look of `ChipStyle`. The picture has the accessibility label "Picture of the passage, <title>". Copy is `.defaultAction`, Done is `.cancelAction`.
- [ ] **Step 4:** Run the suite. Expected: all pass.
- [ ] **Step 5:** Commit: `feat(mac): Quote Picture sheet`

### Task 4: The bar and the reader on Mac

**Files:**
- Modify: `Readme/Reader/HighlightBar.swift`, `Readme/Reader/ReaderWindowController.swift` (`pressedBar` ~1769, export panel ~481)
- Test: `ReadmeTests/HighlightStoreTests.swift:200-245`, `ReadmeTests/HighlightWindowTests.swift`

**Interfaces:**
- Consumes: Tasks 1–3; `selection`, `targetedHighlight`, `bookHighlights`, `openBook`.
- Produces: `HighlightBar.Action.quote`; `var quoteModel: QuoteModel?` on `ReaderWindowController`, for tests.

- [ ] **Step 1: Write the failing tests**

```swift
// HighlightStoreTests: the two size expectations become
#expect(HighlightBar.size(.add) == NSSize(width: 258, height: 30))
#expect(HighlightBar.size(.edit(.blue)) == NSSize(width: 330, height: 30))
@Test func bothBarsOfferAQuotePicture()   // the button is there in .add and .edit; pressing it calls onPress(.quote); its label fits its frame

// HighlightWindowTests, with a book open
@Test func selectedWordsMakeAPicture()    // select, press .quote: sheet attached, quote.text is the selection, color nil, no highlight added
@Test func aHighlightMakesAPicture()      // a green highlight, press .quote: color == .green, theme and font are the reader's
@Test func thePictureUsesEditedDetails()  // after Edit Details: quote.title is the new title
@Test func keysStayInTheSheet()           // sheet up; Right, Space and "2" sent: same page, no highlight added
@Test func aSecondPressDoesNothing()      // sheet up; press .quote again: still one sheet
```

- [ ] **Step 2:** Run `scripts/test.sh HighlightWindowTests`. Expected: doesn't compile, no `.quote`.
- [ ] **Step 3: Implement.** `pressedBar` handles `.quote` before its other cases: it builds the `Quote` first, since hiding the bar clears `selection`, then hides the bar and shows the sheet with `window.beginSheet`, guarded by `attachedSheet == nil` like the others. Save uses an `NSSavePanel` for `.png` on the sheet's own window. Share writes the file and opens `NSSharingServicePicker` from the button. A failed write puts the error's `localizedDescription` in `note`.
- [ ] **Step 4:** Run both suites, then `scripts/test.sh` for everything. Expected: all pass but the known failures.
- [ ] **Step 5:** Build and run the app. With an EPUB and a PDF, copy into Preview, save, and open the share menu. Expected: each works in the sandbox.
- [ ] **Step 6:** Commit: `feat(mac): Quote Picture in the highlight bar`

### Task 5: Layout in Windows Core

**Files:**
- Create: `windows/Readme.Core/Reader/QuotePicture.cs`
- Modify: `windows/Readme.Core/Library/Shelf.cs:280-302` (`Fit`), `windows/Readme.Core/Reader/ReadingTools.cs:325` (bar widths)
- Test: `windows/Readme.Core.Tests/QuotePictureTests.cs`, `windows/Readme.Core.Tests/ReadingToolsTests.cs`

**Interfaces:**
- Consumes: `GeneratedCover.Lines`, `GeneratedCover.Measure`.
- Produces:
  - `GeneratedCover.Fit(..., Measure font, double lineHeight = LineHeight, bool cutsAtWords = false)`
  - `sealed record Quote(string Text, string Title, string? Author, HighlightColor? Color)` with `static Quote Create(string passage, string title, string? author, HighlightColor? color)`
  - `enum QuoteShape { Square, Tall, Wide }`; `static class QuoteShapes` with `(int Width, int Height) Pixels(QuoteShape)`, `double Unit(QuoteShape)`, `string SizeLine(QuoteShape)`
  - `sealed record QuoteLook(Theme Theme, QuoteShape Shape, bool ShowsColor, BookFont Font)`
  - `static class QuotePicture` with `sealed record Layout(GeneratedCover.Lines Passage, double PassageTop, string Title, double TitleTop, string? Author, double AuthorTop, bool IsCut)`, `Layout LayoutFor(Quote quote, QuoteShape shape, Measure passage, Measure title, Measure author)`, `string FileName(string title)`
  - `ToolPlacement.AddBarWidth = 258`, `EditBarWidth = 330`

- [ ] **Step 1: Write the failing tests:** Task 1's, in xUnit, with a measure of `text.Length * size * 0.45` and the same expected values. Add:

```csharp
[Theory, InlineData("CON"), InlineData("nul"), InlineData("Ends in a dot.")]
public void FileNamesAreOnesWindowsAllows(string title) => Assert.EndsWith(" quote.png", QuotePicture.FileName(title));
[Fact] public void ThePlacesMatchTheMac() // Square, Moby-Dick, Herman Melville: TitleTop 886.70, AuthorTop 938.86, to 0.01
```

`FileName` lists the forbidden characters itself: `Path.GetInvalidFileNameChars()` is shorter on a Mac, where these tests also run.

- [ ] **Step 2:** Run the Core tests. Expected: doesn't compile.
- [ ] **Step 3: Implement** by Task 1's rules.
- [ ] **Step 4:** Run the Core tests. Expected: all pass, with the cover tests and golden files unchanged.
- [ ] **Step 5:** Commit: `feat(windows): lay out a quote picture`

### Task 6: Drawing on Windows, proved on a real machine

**Files:**
- Create: `windows/Readme.App/Reader/Tools/QuoteRenderer.cs`
- Modify: `windows/Readme.App/Shell/SelfChecks.cs` (new mode `quote`), `.github/workflows/windows.yml` (run it, after `read`)

**Interfaces:**
- Consumes: Task 5; `BundledFonts.Measurer`, `ReadingCss.Colors`, `ToolColors.Highlight`.
- Produces: `static class QuoteRenderer` with `QuotePicture.Layout LayoutFor(Quote quote, QuoteLook look)` and `Task<byte[]> PngAsync(Quote quote, QuoteLook look, Panel host)`. `host` is a panel in the live window.

- [ ] **Step 1: Write the check first.** `--checks <folder> quote <book>` saves a PNG for each theme and shape, and records a failure unless each decodes to exactly its shape's pixels, its corners are the page colour within 2 per channel, and a pink quote has the wash's colour while a hidden one hasn't.
- [ ] **Step 2: Implement.** Build the picture from a `Canvas`, `Rectangle`s for the wash and one `TextBlock` a line, sized at pixels ÷ `XamlRoot.RasterizationScale`, placed in `host` outside the visible area. Take it with `RenderTargetBitmap`, encode with `BitmapEncoder` (`PngEncoderId`), and remove it in a `finally`. If rounding leaves it a pixel off, `BitmapTransform` sets the exact size.
- [ ] **Step 3:** Type-check the app. Expected: only CS0103 `InitializeComponent`.
- [ ] **Step 4:** Commit: `feat(windows): draw a quote picture`
- [ ] **Step 5: Ask the owner before pushing,** then have them run the Windows workflow on this branch. Expected: green, with nine right-looking PNGs in `app-checks`. If they're blank, WinUI doesn't draw what's outside the window: put the picture inside it, under the dialog's opaque preview, and run again. Don't start Task 7 before this passes.

### Task 7: The dialog and the bar on Windows

**Files:**
- Create: `windows/Readme.App/Reader/Tools/QuoteDialog.cs`, `windows/Readme.App/Shell/QuoteExport.cs`
- Modify: `windows/Readme.App/Reader/Tools/Panels.cs` (`HighlightBar`), `windows/Readme.App/Reader/ReaderView.Tools.cs:525-560`, `windows/Readme.App/Shell/SelfChecks.cs` (`quote`)

**Interfaces:**
- Consumes: Tasks 5, 6; `BookDetailsDialog` as the pattern for a dark dialog; `AppCoordinator.Hwnd`.
- Produces: `sealed class QuoteDialog(Quote quote, Theme theme, BookFont font, nint hwnd)` with `Task ShowAsync(XamlRoot root)`; `static class QuoteExport` with `Task CopyAsync(byte[] png)`, `Task<bool> SaveAsync(byte[] png, string title, nint hwnd)`, `Task ShareAsync(byte[] png, string title, nint hwnd)`, `void EmptyFolder()`; `HighlightBar.QuotePressed` event; `PressedQuote()` on `ReaderView`.

- [ ] **Step 1: Extend the `quote` check first.** With a book open: select words, press Quote Picture, and expect the dialog open, the bar gone and no highlight added; press Right, Space and 2, and expect the same page and no highlight; press Copy, and expect a 1080×1080 bitmap on the clipboard; choose Tall, and expect the size line to follow; choose another font and a smaller size, and expect the picture to change and the reader's font not to; at a 640×420 window, expect all four buttons inside it.
- [ ] **Step 2: Implement.**
  - Font is a `ComboBox` of the reader's three. Text size is a `Slider` from `QuotePicture.Smallest` to `QuotePicture.Largest(...)`, off when they're less than 1 apart, showing the size in the layout. `QuoteLook.Size` is null until it's moved. A drag draws the latest value only.
  - The dialog raises `ContentDialogMaxWidth` to 860 for itself only. The preview takes what width is left beside a 300-wide column of choices, which scrolls; the buttons are below, outside the scrolling part.
  - Copy: `DataPackage.SetBitmap`, then `Clipboard.Flush()`.
  - Save: `FileSavePicker` in Pictures, started with `InitializeWithWindow` as in `AppCoordinator.cs:630`.
  - Share: `IDataTransferManagerInterop` `GetForWindow` and `ShowShareUIForWindow`, as the installed app has no package identity. The file is in `QuotePictures` in the temporary folder.
  - An `IOException`, `UnauthorizedAccessException` or `COMException` from any of them goes in the note.
- [ ] **Step 3:** Type-check the app, and run the Core tests. Expected: only CS0103; all pass.
- [ ] **Step 4:** Commit: `feat(windows): Quote Picture in the highlight bar`

### Task 8: Documents and the final checks

**Files:**
- Modify: `README.md` (one line with the reading features), `docs/Readme for Windows checklist.md`, the spec's status line

- [ ] **Step 1:** Update the three documents. The checklist gets a Quote Picture entry, with "tried by hand on a PC" unticked.
- [ ] **Step 2:** Run `scripts/test.sh`, the Core tests and the app type-check side by side. Expected: only the known failures and CS0103.
- [ ] **Step 3:** Commit: `docs: Quote Picture`
- [ ] **Step 4:** One independent review of the whole branch, then fix what it finds.
- [ ] **Step 5:** Ask before pushing. The owner runs the Windows workflow, then tries Copy, Save and Share on a PC: the share menu can't be checked by a script.
