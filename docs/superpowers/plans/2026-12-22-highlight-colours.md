# Highlight Colours Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mark passages in one of four colours and filter the Highlights sidebar by colour, on Mac and Windows.

**Architecture:** Each highlight saves a colour name. The app turns names into the theme's shades and hands the shared web layer a CFI-to-shade map, replacing today's single shade. The Mac is built first, then Windows follows the same names and shape.

**Tech Stack:** Swift/AppKit with Swift Testing; C#/WinUI 3 with MSTest; the shared JavaScript in `Readme/Web`.

**Spec:** `docs/superpowers/specs/2026-12-22-highlight-colours-design.md`

## Global Constraints

- Colours in this order everywhere: yellow, green, blue, pink. Shades exactly as in the spec's table.
- `color` in `highlights.json` is optional. Absent or unknown is drawn yellow, and an unknown name is written back unchanged.
- The `.readmelibrary` format version does not change, and the existing golden files stay as they are.
- Work on `feat/highlight-colours`. Never use the `gh` CLI. Temporary files go in `scratchpad/`, and are deleted afterwards.
- Mac tests: `scripts/test.sh <Suite>` takes one suite at most.
- Windows Core tests: from `windows/`, `dotnet test Readme.Core.Tests` with .NET SDK 10.0.4xx. If it isn't installed, put it in `scratchpad/sdk` with Microsoft's `dotnet-install.sh --channel 10.0`.
- The Windows app is only type-checked on a Mac: `dotnet build Readme.App -p:EnableWindowsTargeting=true -p:EnableDefaultPageItems=false -p:EnableDefaultApplicationDefinition=false -p:EnableDefaultXamlItems=false -p:WindowsAppSDKSelfContained=false`. The only error allowed is CS0103 `InitializeComponent`.
- Known Mac failures that aren't this work's: `aPageNumberSurvivesAFontSizeChange`, `booksAddedWhileTheShelfIsShownAllAppear`, `railReachesTheWindowEdgeAndRendersAreSaved`.

## Review Focus

Each has a test in the task named.

1. A highlight saved before colours existed: still there, drawn yellow, and its file still loads. (Tasks 1, 5)
2. A theme change just after a passage is marked: the new highlight gets the new theme's shade, not the old one. (Task 3)
3. A PDF highlight found again at a new place: keeps its colour; if the new place is already marked, that one's colour stays. (Task 2)
4. A page turn after a colour change: the curl's picture shows the new colour, not the old. (Task 3)
5. Removing or recolouring the last highlight of the filtered colour: the list goes back to All instead of looking empty. (Tasks 4, 5)

---

### Task 1: Colour on a highlight, Mac

**Files:**
- Create: `Readme/Library/HighlightColor.swift`
- Modify: `Readme/Library/HighlightStore.swift`, `docs/readmelibrary-format.md` (the `highlights.json` paragraph)
- Test: `ReadmeTests/HighlightStoreTests.swift`

**Interfaces, produces:**
- `enum HighlightColor: String, CaseIterable, Sendable { case yellow, green, blue, pink }` with `var title: String` ("Yellow"…) and `func hex(_ theme: Theme) -> String`
- `Highlight.colorName: String?` (coding key `color`), `Highlight.color: HighlightColor` (get: unknown or nil is `.yellow`; set: writes the name), and `init(…, color: HighlightColor = .yellow)`, which writes the name
- `HighlightStore.recolor(id: UUID, to: HighlightColor, bookID: String)`

- [ ] **Step 1: Write the failing tests**
  - `aHighlightFromBeforeColoursIsYellow`: decode the golden `highlights.json` through a store; both have `colorName == nil` and `color == .yellow`; adding a third keeps all three.
  - `aColourSurvivesARestart`: add a `.pink` one; a new store on the folder reads `.pink`, and the file contains `"color":"pink"`.
  - `anUnknownColourIsKept`: a file with `"color":"purple"` reads as `.yellow`; after adding another highlight the file still contains `"purple"`.
  - `recolorChangesOnlyThatOne`: of two, one becomes `.blue`; its `id`, `cfi`, `text` and `created` are unchanged, and so is the other.
  - `mergeKeepsTheColourAlreadyHere`: here `.green`, incoming `.pink` on the same CFI; stays `.green`, and `merge` returns 0.
  - `aMoveKeepsTheColour`: a `.blue` one moved to a free CFI is still `.blue`; moved onto a `.pink` one, only `.pink` is left.
  - `everyShadeIsItsOwn`: in each theme the four `hex` values differ, and Sepia yellow is `#e39a00`.
- [ ] **Step 2:** Run `scripts/test.sh HighlightStoreTests`. Expected: doesn't compile, `HighlightColor` not found.
- [ ] **Step 3:** Implement the interfaces above. `recolor` writes only when the colour differs.
- [ ] **Step 4:** Document `color` in `docs/readmelibrary-format.md`: optional, the four names, absent in older bundles, unknown names drawn yellow.
- [ ] **Step 5:** Run `scripts/test.sh HighlightStoreTests`, then `GoldenFilesTests`. Expected: all pass, with no golden file changed.
- [ ] **Step 6:** Commit: `feat: save a colour with each highlight`

### Task 2: A shade for each highlight in the page

**Files:**
- Modify: `Readme/Web/bridge.js` (lines 47–51, 412–440, 714–715, 893–933), `Readme/Reader/BookWebView.swift` (lines 190, 336–404), `Readme/Curl/SpreadCache.swift` (`Layout`, lines 277 and 376), and the `setHighlights` callers in `ReaderWindowController.swift` (lines 633 and 1827)
- Create: `ReadmeTests/HighlightTestSupport.swift`
- Test: `ReadmeTests/HighlightBridgeTests.swift`, `ReadmeTests/PDFTextTests.swift`

**Interfaces:**
- Consumes: `HighlightColor.hex(_:)`, `Highlight.color`
- Produces, JavaScript: `setHighlights(cfis, colors, texts)` with `colors` an object of CFI to hex, and `addHighlight(cfi, text, color)`, which on a CFI already drawn redraws it in the new colour. `highlightColors` is a `Map` replacing `highlightColor`; a CFI with no entry is drawn `#f2c744`.
- Produces, Swift: `BookWebView.highlightColors: [String: String]` (replaces `highlightColor`), `setHighlights(_ cfis: [String], texts: [String: String] = [:], colors: [String: String]) async`, `addHighlight(_ cfi: String, text: String? = nil, color: String) async`
- `SpreadCache.Layout.highlightColors: [String: String]` replaces `highlightColor`

- [ ] **Step 1:** In `HighlightTestSupport.swift`, extend `BookWebView` with the old forms, `setHighlights(_:texts:color:)` (every CFI in that colour) and `addHighlight(_:text:)` (in `#f2c744`), so existing tests stay as they are.
- [ ] **Step 2: Write the failing tests.** Read fills from the overlayer's `g` elements.
  - `eachHighlightIsDrawnInItsOwnColour`: two CFIs, `#4fb36a` and `#e8618c`; the fills are those two.
  - `addingAMarkedPassageAgainRecoloursIt`: added as `#f2c744`, then `#3d8fd1`; one mark, filled `#3d8fd1`.
  - `aPDFHighlightFoundElsewhereKeepsItsColour`: built like the test at `PDFTextTests.swift:284`, in `#e8618c`; the mark at the new CFI is `#e8618c`, and so is `view.highlightColors[to]`, with no entry left for the old CFI.
  - `aPDFHighlightFoundOnAMarkedPassageLeavesItsColour`: the stale one is pink and the one already at `to` is green; one mark is left, green, on the page and in `view.highlightColors`.
- [ ] **Step 3:** Run `scripts/test.sh HighlightBridgeTests`. Expected: the new tests fail.
- [ ] **Step 4:** Implement. In `anchorHighlight` and `BookWebView.highlightMoved`, carry the colour to the new CFI only if that CFI isn't already marked; check before adding it to `highlights`. `removeHighlight` forgets the colour. Both controller callers build the map with `static func colors(of marks: [Highlight], theme: Theme) -> [String: String]` on `ReaderWindowController`, beside `texts(of:)`.
- [ ] **Step 5:** Run `HighlightBridgeTests`, `PDFTextTests` and `SearchBridgeTests`, one at a time. Expected: all pass.
- [ ] **Step 6:** Commit: `feat: draw each highlight in its own colour`. The Windows app doesn't match the bridge again until Task 6.

### Task 3: The bar's colours, Mac

**Files:**
- Create: `Readme/Reader/ColorDot.swift`
- Modify: `Readme/Reader/HighlightBar.swift`, `Readme/Reader/ReaderWindowController.swift` (`handle(_:)` at 1441, 1687–1831, 1998), `Readme/Reader/ShortcutsHelp.swift`, `README.md` (features and shortcut table)
- Test: `ReadmeTests/HighlightStoreTests.swift` (bar placement), `HighlightWindowTests.swift`, `SearchWindowTests.swift`, `ShortcutsHelpTests.swift`, `SpreadCacheTests.swift`

**Interfaces:**
- Consumes: Tasks 1 and 2
- Produces: `final class ColorDot: NSButton` with `init(color: HighlightColor)`, `func setTheme(_ theme: Theme)` and `var isRinged: Bool`; the dot is 14 pt in a 26 pt wide target, with the tooltip and accessibility label set to the colour's title
- `HighlightBar.Mode`: `.add`, `.edit(HighlightColor)`. `HighlightBar.Action`: `.color(HighlightColor)`, `.remove`. `onPress: ((Action) -> Void)?`, `press(_ action: Action)`, `static func size(_ mode: Mode) -> NSSize` (120×30 for add, 192×30 for edit), `static func frame(for:in:mode:)`, `static func color(forKey: String, modifiers: NSEvent.ModifierFlags) -> HighlightColor?` ("1" to "4" with no relevant modifiers)
- For tests on the controller: `pressHighlightBar(_ action: HighlightBar.Action = .color(.yellow))`

- [ ] **Step 1: Write the failing tests**
  - `barStaysInsideAndAboveTheWords`: extend it to both modes, with each mode's width kept 8 pt inside the edges.
  - `keysOneToFourPickAColour`: "1" yellow, "4" pink; "5", "0" and ⌘2 give nil.
  - `aSelectionIsMarkedInTheColourPressed`: press `.color(.green)`; the store has one `.green`, and `book.highlightColors` has its shade for the theme.
  - `aHighlightChangesColour`: click it; the mode is `.edit(.green)`; press `.color(.pink)`; the store has the same `id` in `.pink`, the page's fill is pink, and the bar is hidden.
  - `pressingItsOwnColourOnlyClosesTheBar`: the stored highlight is unchanged.
  - `aThemeChangeRightAfterMarkingUsesTheNewShade`: mark, then change the theme without waiting; once settled, `book.highlightColors` holds only the new theme's shades.
  - `aColourChangeRedrawsTheCachedSpread` in `SpreadCacheTests`: with a passage on the next spread marked yellow, settle and keep the cached picture; recolour it pink, refresh, and settle. The new picture differs from the old (`ImageDiff.fractionDifferent` above 0) and matches a snapshot of the visible view turned there, within `landingTolerance`.
  - `theGlowIsNeverTheHighlightColour`: every `HighlightColor` against `glowColor`, in each theme.
  - `pickingAColourIsInThePanel`: a row with keys `["1", "4"]` and description "Pick a highlight colour, 1 to 4".
- [ ] **Step 2:** Run `scripts/test.sh HighlightWindowTests`. Expected: doesn't compile, `HighlightBar.Action` not found.
- [ ] **Step 3:** Implement the dot, the bar and the controller. `static func highlightColor(_:)` goes, and `glowColor` takes the spec's purples. Recolouring calls `store.recolor`, then `book.addHighlight` with the new shade, `clearSelection`, and `highlightsChanged`. `highlightsChanged` ends by calling `recolorHighlights()`, which returns when the page's shades already match the theme, so a theme change while marking is caught.
- [ ] **Step 4:** In `handle(_:)`, before `KeyAction.of`: when the bar is showing, the window isn't typing and `color(forKey:modifiers:)` answers, press that colour and return true. A repeat is swallowed.
- [ ] **Step 5:** Put the shortcut in `ShortcutsHelp` under Reading and in the README's table (`1`–`4`: "Pick a colour for the selected words or highlight"), and mention colours in the README's Highlights feature.
- [ ] **Step 6:** Run `HighlightStoreTests`, `HighlightWindowTests`, `SearchWindowTests`, `ShortcutsHelpTests` and `SpreadCacheTests`, one at a time. Expected: all pass.
- [ ] **Step 7:** Commit: `feat: pick and change a highlight's colour`

### Task 4: The sidebar's filter, Mac

**Files:**
- Modify: `Readme/Reader/HighlightsSidebar.swift`, `Readme/Reader/ReaderWindowController.swift` (line 537, where a book's highlights are dropped)
- Create: `Readme/Library/HighlightFilter.swift`
- Test: `ReadmeTests/HighlightWindowTests.swift` (`HighlightsSidebarTests`)

**Interfaces:**
- Consumes: `HighlightColor`, `ColorDot`
- Produces: `struct HighlightFilter: Equatable { var color: HighlightColor? }` with `static func used(in: [Highlight]) -> [HighlightColor]` (in the fixed order), `func shown(_: [Highlight]) -> [Highlight]`, and `mutating func update(for: [Highlight])`, which goes back to nil when its colour is no longer used
- `HighlightsSidebar.highlights` stays the rows on show, `func choose(filter: HighlightColor?)`, `private(set) var filter`, `func resetFilter()`, `var isFilterShown: Bool`

- [ ] **Step 1: Write the failing tests**
  - `theFilterOffersOnlyColoursInUse`: pink, yellow, pink gives `[.yellow, .pink]`.
  - `oneColourNeedsNoFilter`: all yellow, `isFilterShown == false`.
  - `aColourShowsOnlyItsRows`: filter pink; choosing and removing row 0 hand over the first pink highlight, not the first of all.
  - `losingTheLastOfAColourShowsAll`: filter pink, then `show` with none pink; `filter == nil`, and every row is there.
  - `theFilterStaysWhenTheListChanges`: filter pink, `show` with another pink added; still pink.
  - `anotherBookStartsAtAll`: on the controller, filter, open a second book, and the filter is nil.
- [ ] **Step 2:** Run `scripts/test.sh HighlightsSidebarTests`. Expected: doesn't compile.
- [ ] **Step 3:** Implement. The filter is a 28 pt row under the 40 pt title bar strip: an "All" text button, then a `ColorDot` for each used colour, with the choice ringed ("All" in full ink, dimmed otherwise). The list's top inset is 72 with it and 40 without. Each row gets a 3 pt wide strip in its colour at x 14, with its text starting at x 24, and an accessibility label of "Pink highlight, <text>, <chapter>".
- [ ] **Step 4:** Run `HighlightsSidebarTests` and `HighlightWindowTests`, one at a time. Expected: all pass.
- [ ] **Step 5:** Run the whole Mac suite, `scripts/test.sh`. Expected: only the three known failures.
- [ ] **Step 6:** Commit: `feat: filter the highlights by colour`

### Task 5: Colours and filter in Readme.Core, Windows

**Files:**
- Create: `windows/Readme.Core/Model/HighlightColor.cs`, `windows/Readme.Core/Reader/HighlightFilter.cs`
- Modify: `windows/Readme.Core/Model/Highlight.cs`, `Storage/BookStores.cs`, `Reader/ReadingTools.cs` (`ToolColors`, `ToolPlacement`, `ShortcutsHelp`), `Curl/SpreadCache.cs` (line 17)
- Test: `windows/Readme.Core.Tests/BookStoreTests.cs`, `ReadingToolsTests.cs`, `GoldenFilesTests.cs`, `HighlightFilterTests.cs` (new), and `Readme.Core.Tests.csproj`

**Interfaces, produces:**
- `enum HighlightColor { Yellow, Green, Blue, Pink }`
- `Highlight.ColorName: string?` with `[JsonPropertyName("color")]`, declared last; `[JsonIgnore] HighlightColor Color` (names matched exactly in lower case, otherwise Yellow); `Highlight.Create(…, HighlightColor color = HighlightColor.Yellow)`, which writes the name; and `Highlight WithColor(HighlightColor color)`
- `HighlightStore.Recolor(Guid id, HighlightColor color, string bookId)`
- `ToolColors.Highlight(HighlightColor color, Theme theme)`, and `ToolColors.Glow` in the spec's purples
- `ToolPlacement.HighlightBar(Box target, Box bounds, bool isEditing)`, with `AddBarWidth = 120` and `EditBarWidth = 192`
- `HighlightKeys.ColorOf(string key, Modifiers modifiers) : HighlightColor?`
- `record struct HighlightFilter(HighlightColor? Color)` with `static Used`, `Shown` and `Updated(highlights)`, as on the Mac
- `SpreadLayout.HighlightColors`: a string of shades joined by `\n`, in the order of `Highlights`; replaces `HighlightColor`

- [ ] **Step 1:** Write the failing tests: Task 1's seven store and shade tests, Task 4's first, third, fourth and fifth on `HighlightFilter`, and Task 3's bar placement, key, glow and shortcuts-row tests, under the same names in C# style. Add `BothPlatformsUseTheSameShades`: read `Readme/Library/HighlightColor.swift` and assert it holds every hex `ToolColors.Highlight` gives. The test project links that file into its output, as its `.csproj` does with `formats.json`.
- [ ] **Step 2:** Run `dotnet test Readme.Core.Tests`. Expected: doesn't compile.
- [ ] **Step 3:** Implement the interfaces. The placement tests' 104 becomes 120.
- [ ] **Step 4:** Run `dotnet test Readme.Core.Tests`. Expected: all pass, with the golden files unchanged.
- [ ] **Step 5:** Commit: `feat(windows): highlight colours and filter in Core`

### Task 6: Bar, sidebar and page, Windows

**Files:**
- Modify: `windows/Readme.App/Reader/BookWebView.cs` (94–98, 189, 294–318, 499, 710–722), `Reader/ReaderView.Tools.cs` (130–144, 486–659), `Reader/ReaderView.cs` (`HandleKey`), `Reader/ReaderView.Curl.cs:59`, `Reader/Curl/BookSpreads.cs:103`, `Reader/Tools/Panels.cs` (`HighlightBar`), `Reader/Tools/Sidebars.cs` (`HighlightsSidebar`), `Shell/SelfChecks.cs` (438–466), `docs/Readme for Windows checklist.md`

**Interfaces:**
- Consumes: Task 5, and Task 2's JavaScript forms
- Produces: `BookWebView.HighlightColors : IReadOnlyDictionary<string, string>`, `SetHighlightsAsync(cfis, colors, texts)`, `AddHighlightAsync(cfi, text, color)`; `HighlightBar.Show(HighlightColor? current, Box frame)`, `event Action<HighlightColor>? ColorPressed`, `event Action? RemovePressed`; `HighlightsSidebar.Choose(HighlightColor? filter)` and `ResetFilter()`

- [ ] **Step 1:** Implement the page side: the maps, `MovedHighlight` carrying the colour by Task 2's rule, and the curl's layout with its shades.
- [ ] **Step 2:** Implement the bar and `HandleKey`, by Task 3's rules. Dots are `Button`s with `ToolTipService` and `AutomationProperties.Name` set to the colour's name.
- [ ] **Step 3:** Implement the sidebar, by Task 4's rules. `HighlightsChanged` keeps the selected row by the rows on show, not by all of the book's.
- [ ] **Step 4:** Extend the highlights self-check: mark in green, record the stored colour, change it to pink, mark a second passage in yellow, filter by pink, and record the rows on show. Take a picture of the bar in each mode and of the filtered sidebar.
- [ ] **Step 5:** Type-check the app. Expected: only CS0103 `InitializeComponent`. Then run `dotnet test Readme.Core.Tests`. Expected: all pass.
- [ ] **Step 6:** Update the Windows checklist: what was added, that the app was only type-checked, and what to try on a PC (bar, keys 1 to 4, filter, Sepia, a PDF, and a library exported from the Mac).
- [ ] **Step 7:** Commit: `feat(windows): highlight colours in the reader`

### Task 7: Look at it, and finish

- [ ] **Step 1:** With a temporary test, save pictures to `scratchpad/colours/` of all four colours and the glow in Paper, Sepia and Night, for an EPUB and a PDF (`pdf-book`), plus the bar in both modes and the filtered sidebar. Look at each one.
- [ ] **Step 2:** Show the pictures to the owner. If shades change, change them in the spec, `HighlightColor.swift` and `ToolColors` together, and run both glow tests and `BothPlatformsUseTheSameShades`.
- [ ] **Step 3:** Remove the temporary test, the pictures and any SDK in `scratchpad/`.
- [ ] **Step 4:** Run the whole Mac suite and the Windows Core tests once more. Expected: only the three known Mac failures.
- [ ] **Step 5:** Set the spec's status to built, and commit: `docs: highlight colours are built`
- [ ] **Step 6:** Ask the owner before pushing. The owner opens the PR, whose text lists the Sepia change, the purple glow and the older-version limit for the release notes. The Windows installer from the PR's workflow is tried on a PC before merging.
