# Highlight colours: design

Mark passages in one of four colours, and filter the Highlights sidebar by colour. Mac and Windows.

Status: approved Dec 22, 2026. Not built yet. Branch `feat/highlight-colours`.

## Why

Every highlight looks the same today, so a book's highlights can't be sorted into kinds.

**Goals:** pick a colour in one click; change it later; see one colour's highlights on their own; the same colours on both platforms.
**Not in this:** notes on highlights and exporting them (a separate plan, next), custom colours, renaming colours, filtering across books.
**It would be a failure if** existing highlights were lost, or marking a passage took more clicks than now.

## What's there today

A highlight has no colour. Each app draws them all in one shade per theme: yellow on Paper and Night, blue on Sepia, where that yellow nearly vanishes. The bridge, the curl's page pictures and both apps pass that one shade around.

## Colours

Four, always in this order: Yellow, Green, Blue, Pink. Drawn at 30% strength, as now.

| | Paper | Sepia | Night |
| --- | --- | --- | --- |
| Yellow | `#f2c744` | `#e39a00` | `#d9a63a` |
| Green | `#4fb36a` | `#3f9e58` | `#4fae6a` |
| Blue | `#3d8fd1` | `#3a86c8` | `#4a9be0` |
| Pink | `#e8618c` | `#d9487a` | `#e0668f` |
| Search glow | `#8a4fd0` | `#7a3fc4` | `#a87bf0` |

- These are starting shades. The owner judges them from screenshots before the branch is merged.
- Existing highlights count as yellow, so on Sepia they change from blue to amber. The release notes say so.
- The search glow becomes purple, as it must never look like a highlight. Purple is therefore not free to be a fifth colour.

## The bar

```
Selecting words:       ( ● ● ● ● )
Clicking a highlight:  ( ◉ ● ● ● | Remove )
```

- Selecting words shows four dots. One click marks the words in that colour.
- Clicking a highlight, or selecting exactly its words, rings its colour and adds Remove. Another dot changes the colour. The ringed dot only closes the bar.
- While the bar shows, the keys 1 to 4 pick a colour. This is in the ? panel and the README.
- Each dot has a tooltip and a spoken name.

## The sidebar

```
All  ● ● ●
▌ "Call me Ishmael."
  Chapter 1
```

- Each row has a strip of its colour, and says the colour's name to VoiceOver and Narrator.
- The filter shows All and only the colours used in this book. With fewer than two colours in use it isn't shown.
- One colour at a time, or All. It's kept while the book is open, and goes back to All when another book opens or when the last highlight of that colour goes.

## Saving

- Each highlight gains an optional `color` in `highlights.json`: `yellow`, `green`, `blue` or `pink`. Absent means yellow.
- A name this version doesn't know is drawn yellow and kept as it is in the file, so a later version's colours aren't lost.
- `.readmelibrary` files carry it, and their format version doesn't change. Combining keeps the colour already here for a passage marked in both.
- v1.10 and earlier open these files and show one colour. If they then change that book's highlights, its colours are lost. Nothing can be done about that from here.

## Approaches

1. **A colour name on each highlight, and a shade for each sent to the page (chosen).** Suits every theme and travels between platforms.
2. **The shade itself on each highlight.** Simpler to draw, but wrong as soon as the theme changes.
3. **Colours in a file of their own.** Leaves `highlights.json` alone, but the two can get out of step when a highlight moves or is imported.
