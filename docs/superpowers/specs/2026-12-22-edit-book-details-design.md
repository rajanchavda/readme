# Edit a book's title and author

Status: approved and built Dec 22, 2026 (design in conversation, look in a clickable mockup). Branch `feat/edit-book-details`.

**Why:** Readme takes a book's title and author from its file. Some files are badly labelled, and the shelf then shows
names like `moby_dick_FINAL_v2` with no way to put them right.

**Goals:** fix either from the shelf, on Mac and Windows, with every place that names the book following.

**Not in this:** changing the cover picture, several books at once, a "restore original" button.

## What it does

- A book's menu has **Edit Details…** after Add to Collection. It's off while several books are picked out and the click
  is on one of them. On the Mac it's also a VoiceOver action on the book.
- It opens a sheet like the one that names a collection: Title, Author, Cancel and Save. Return saves, Esc cancels, and
  the keyboard starts in Title.
- Spaces at either end are dropped. Save is off while the title is empty. An empty author is no author.
- Nothing is written when nothing changed.
- The shelf, its search, a drawn cover, tooltips, VoiceOver and Narrator, the window's title and later exports all use
  the new details. A book already open beneath the shelf has its window title changed too.
- The book's ID, place, highlights, marker, collections, pin and dates stay as they are.

## Approaches

1. **Change only the library's record** (chosen). `title` and `author` are there already, and an export carries them.
2. **Write into the EPUB or PDF.** A book is known by the hash of its file, so this would cut it off from its place and
   highlights, and could damage the file.

## Parts

- `EditedDetails`: what the fields hold, cleaned. Mac and `Readme.Core`.
- `LibraryStore.editDetails` / `EditDetails`: cleans and saves. False, changing nothing, for an empty title.
  `setDetails` stays as it is for imports, which keep a bundle's words exactly.
- `BookDetailsSheet` (Mac), `BookDetailsDialog` (Windows).

No file format changes.
