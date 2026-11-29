// The renderer for books of fixed pages: foliate's fixed-layout.js (<foliate-fxl>, view.renderer),
// seen through the same interface as renderers/reflowable.js, which bridge.js uses for every layout.
// The `// Readme:` patches in fixed-layout.js give it what the paginator has.

export const makeRenderer = view => ({
    get element() { return view.renderer },
    get atStart() { return !!view.renderer?.atStart },
    get atEnd() { return !!view.renderer?.atEnd },
    // Lays out and draws again now. foliate does so from a resize observer, which a hidden page runs
    // late if at all.
    render: () => view.renderer.render(),
    // Settles once each page on show is drawn: its canvas, its text and its links.
    get rendered() { return view.renderer?.rendered ?? Promise.resolve() },
    contents: () => view.renderer?.getContents?.() ?? [],
    // A footer cell under each page on show.
    get feet() { return view.renderer?.feet ?? [] },
    // A page's look is its own, so the reading styles (font, size, spacing) don't apply.
    setStyles: () => {},
    // Two pages a spread, the first alone on the right as in a printed book, or one at a time.
    setColumns: columns => view.renderer.setSpread(columns >= 2 ? 'both' : 'none'),
    goTo: target => view.renderer.goTo(target),
})
