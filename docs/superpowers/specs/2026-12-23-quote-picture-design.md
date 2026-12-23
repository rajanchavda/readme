# Quote Picture: design

Turn a passage into a picture to share, set in the reader's font and theme, with the book's title and author. Mac and Windows.

Status: look approved from the mockup and built Dec 23, 2026; the Mac build tried by the owner. Branch `feat/quote-picture`, for v1.12.

## Why

People share lines they like. Today that means a screenshot, with half a page and the toolbar in it, or typing the line out.

**Goals:** two clicks from a passage to a picture on the clipboard; it looks like the book as it's being read; the same picture on both platforms.
**Not in this:** the app's name on the picture, fonts other than the reader's, custom colours or backgrounds, cover art, several passages in one picture, opening it from the Highlights sidebar, remembering the last shape.
**It would be a failure if** words were lost without a sign, or anything left the computer without the reader choosing where.

## The bar

```
Selecting words:       ( ● ● ● ● | Quote Picture… )
Clicking a highlight:  ( ◉ ● ● ● | Quote Picture… | Remove )
```

- 258 wide for words just selected, 330 for a highlight; 30 high, as now.
- It works before the words are highlighted, and doesn't highlight them.
- It's there wherever highlighting is, PDFs with text included.
- No keyboard shortcut, so the `?` panel doesn't change.

## The sheet

860×560, on the shelf's dark ground: the picture at the left, the choices at the right.

| Choice | Options | Starts at |
| --- | --- | --- |
| Theme | Paper, Sepia, Night | The reader's theme |
| Shape | Square 1080×1080, Tall 1080×1350, Wide 1920×1080 | Square |
| Font | The reader's three, in a dropdown | The reader's font |
| Text size | A slider, from 14 units to the largest that fits, 72 at most | As large as fits, up to 36 |
| Highlight colour | Show, Hide | Show. The row isn't there for words that aren't highlighted |

- Beside "Shape": the size, such as "1080 × 1080 pixels".
- Text size never cuts a passage off, as the slider ends where it stops fitting. A size too large for another shape or font comes down, and comes back when there's room. For a passage too long at 14, the slider is off.
- Font and text size were asked for by the owner after trying the first build.
- Buttons: Done, Save…, Share…, Copy. Copy is the main one (Return). Esc is Done.
- After Copy: "Copied". After Save: "Saved". If either fails, the reason, and the sheet stays open.
- Changing the sheet's theme, font or size doesn't change the reader's.
- On Windows a dialog can't be larger than its window, which can be as small as 640×420. There the picture shrinks and the choices scroll. The buttons are always in view.

## The picture

Sizes are in units. One unit is the picture's width divided by 440 (Square), 384 (Tall) or 512 (Wide), as in the mockup.

| Part | Set in | Size |
| --- | --- | --- |
| Passage | The chosen font, regular, page ink | The chosen size, or 36 down to 14, line height 1.42 |
| Title | The same font, semibold, page ink | 17, line height 1.25, one line |
| Author | The same font, italic, the theme's soft ink | 15, line height 1.3, one line |

- 38 of margin all round. Title and author sit at the bottom left, 16 below the passage's room. The passage is centred in the height left.
- The passage is as large as fits. At 14, what doesn't fit is dropped after a whole word, and "…" ends it. The sheet then says "This passage is too long to fit, so the picture ends early."
- A title or author too wide for its line ends in "…". With no author, its line isn't there.
- Highlight colour: the highlight's shade for the picture's theme, at 30%, behind each line of words only.
- Page, ink, soft ink and highlight shades are the reader's own tables.
- Line breaks and runs of spaces become one space. No quotation marks are added.
- Right-to-left passages are set from the right.
- Title and author come from the library record, so they follow Edit Details.

## Getting it out

- **Copy** puts a PNG on the clipboard. It stays there after the app closes.
- **Save…** asks where, starting with "<Title> quote.png", less any characters a file name can't have.
- **Share…** opens the system's share menu with that PNG as a file.
- Nothing is uploaded. The file for sharing is in the app's temporary folder, which is emptied the next time the sheet opens.

## Approaches

1. **Draw it natively on each platform, from the same layout rules (chosen).** The app already fits text for generated covers this way, and the rules can be tested without a screen. The cost: two drawing routines, so the pictures match in layout and not pixel for pixel.
2. **Draw it in the book's web view,** once for both. One routine, but it runs inside the page that turns and measures the book, and getting an exact-size PNG out of it differs by platform anyway.
3. **Crop the page's own picture.** Least code. It can't change shape or theme, and passages over a page turn can't be done.

The owner approved the look, not this choice; it's mine to be corrected.

## Defaults to check

The mockup asked two questions that weren't answered in words. This design assumes: no "Readme" on the picture, and yes to words not highlighted yet.

## Risk, settled

Nothing in the Windows app made a picture from its own drawing before this. It was proved on GitHub's Windows machine, Dec 23, 2026, before the dialog was built on it.
