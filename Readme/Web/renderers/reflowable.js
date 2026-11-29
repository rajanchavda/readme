// The renderer for reflowable books: foliate's paginator (<foliate-paginator>, view.renderer), seen
// through the one interface bridge.js uses for every layout. See renderers/fixed.js.

export const makeRenderer = view => ({
    // The renderer element itself, for its size and the layout attributes bridge.js sets.
    get element() { return view.renderer },
    get atStart() { return !!view.renderer?.atStart },
    get atEnd() { return !!view.renderer?.atEnd },
    // Lays out again now. foliate does so from a resize observer, which a hidden page runs late if at all.
    render: () => view.renderer.render(),
    // Settles once what's on show is drawn. The paginator draws as it lays out, so at once.
    get rendered() { return Promise.resolve() },
    // What's on show: each section's document, its index and the overlayer its highlights are drawn on.
    contents: () => view.renderer?.getContents?.() ?? [],
    // The page footers foliate makes at every layout, one per column.
    get feet() { return view.renderer?.feet ?? [] },
    setStyles: css => view.renderer.setStyles?.(css),
    // Goes to `{ index, anchor }` in the book, below foliate's view, which would go by CFI or href.
    goTo: target => view.renderer.goTo(target),
})
