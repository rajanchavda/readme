// The renderer for books of fixed pages: foliate's fixed-layout.js (<foliate-fxl>, view.renderer),
// seen through the same interface as renderers/reflowable.js, which bridge.js uses for every layout.
// The `// Readme:` patches in fixed-layout.js give it what the paginator has.

// The zoom steps Bigger and Smaller go through, as multiples of the size that fits the pages.
export const ZOOM_STEPS = Object.freeze([1, 1.25, 1.5, 2, 2.5, 3, 4])
const MIN_ZOOM = ZOOM_STEPS[0]
const MAX_ZOOM = ZOOM_STEPS[ZOOM_STEPS.length - 1]
// A zoom this close to a step is on it.
const ZOOM_SLACK = 0.01

// The `zoom` attribute for `value`: 'in' or 'out' a step from `factor`, 'fit-page', 'fit-width', or a
// multiple of fit page, held to 100%–400%. 100% is fit page.
const zoomAttribute = (value, factor) => {
    if (value === 'fit-page' || value === 'fit-width') return value
    const wanted = value === 'in' ? ZOOM_STEPS.find(step => step > factor + ZOOM_SLACK) ?? MAX_ZOOM
        : value === 'out' ? ZOOM_STEPS.findLast(step => step < factor - ZOOM_SLACK) ?? MIN_ZOOM
        : Number(value)
    if (!Number.isFinite(wanted)) return 'fit-page'
    const held = Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, wanted))
    return held <= MIN_ZOOM + ZOOM_SLACK ? 'fit-page' : String(held)
}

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
    // Zooms the pages (see `zoomAttribute`) and answers, once they're drawn, how many times fit
    // page they are and whether they're now bigger than the view, so it pans.
    setZoom: async value => {
        const fxl = view.renderer
        fxl.setAttribute('zoom', zoomAttribute(value, fxl.zoomFactor))
        await fxl.rendered
        return { factor: fxl.zoomFactor, pans: fxl.pans }
    },
})
