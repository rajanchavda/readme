# Readme as a web app

A web app that opens from a link and installs on a phone, a tablet or a computer: from Safari with **Share**,
then **Add to Home Screen**, and from Chrome or Edge with **Install**. It reads EPUBs and PDFs with the same
reader as the Mac and Windows apps (`Readme/Web`), and has their features. Books, places, highlights and
settings stay on the device, and it works with no connection once it has been opened.

- `index.html`, `shelf.js`: the shelf, adding books, collections, and importing and exporting.
- `books.js`: storage in IndexedDB, and how the shared reader gets a book from it. A book's ID is its file's
  SHA-256, as in the other apps.
- `bundle.js`: `.readmelibrary` files (`docs/readmelibrary-format.md`).
- `read.html`, `reader.js`: one open book, and everything the reader can do with it.
- `pager.js`: the open book in copies, each a `frame.html`: the page being read, and its neighbours, laid out
  ready for a turn. `curl.js` folds one live page off another.
- `look.js`: the reading style sheet and the book's size, after `ReadingCSS.swift`, `SpreadLayout.swift` and
  `BookFrame.swift`.
- `quote.js`: quote pictures.
- Scrolling is `Readme/Web/renderers/scroller.js`, which only this app turns on (`readmeScrolls`). It's the
  default on a phone's screen, and turning pages is on anything bigger.
- `sw.js`, `files.js`: offline use. **Run `python3 pwa/make_files.py` after changing anything here or in
  `Readme/Web`**, or installed copies won't get the change.

## Hosting

GitHub Pages, from a branch, with the folder set to `/ (root)`, as the app also loads `Readme/Web`. The
`.nojekyll` file at the root makes Pages serve the files as they are. The address is then
`https://rajanchavda.github.io/readme/pwa/`.

To try it on a computer, run `python3 -m http.server` at the root and open `/pwa/`.

## What a browser can't do

- Each device has its own shelf, until there's syncing. A `.readmelibrary` file carries it across.
- An installed app on an iPhone has its own storage, apart from Safari's.
- A browser may clear a site's storage. Readme asks it not to (`navigator.storage.persist`).
- Shortcuts a browser keeps for itself, such as ⌘T and ⌘L, have letters in their place.
- Opening a book from the computer's files works in Chrome and Edge once installed, and sharing one to Readme
  on Android. Safari has neither.
- New York is only on Apple's devices. Others show their own serif.
