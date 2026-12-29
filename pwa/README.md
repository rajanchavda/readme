# Readme for phones (test version)

A web app that opens from a link and installs from Safari with **Share**, then **Add to Home Screen**. It
reads EPUBs and PDFs with the same reader as the Mac and Windows apps (`Readme/Web`). Books, places and
settings stay on the device, and it works with no connection once it has been opened.

- `index.html`, `shelf.js`: the shelf, and adding books.
- `read.html`, `reader.js`: one open book, with swipes, taps, contents, text size or zoom, and themes.
- `books.js`: storage in IndexedDB, and how the shared reader gets a book from it.
- `look.js`: the reading style sheet, after `ReadingCSS.swift`.
- `sw.js`, `files.js`: offline use. **Run `python3 pwa/make_files.py` after changing anything here or in
  `Readme/Web`**, or installed copies won't get the change.

## Hosting

GitHub Pages, from a branch, with the folder set to `/ (root)`, as the app also loads `Readme/Web`. The
`.nojekyll` file at the root makes Pages serve the files as they are. The address is then
`https://rajanchavda.github.io/readme/pwa/`.

To try it on a computer, run `python3 -m http.server` at the root and open `/pwa/`.

## Not here yet

Highlights, search, the page curl, collections, and syncing with the Mac and Windows apps.
