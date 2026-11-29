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
// multiple of fit page, held to 100%–400%. 100% is fit page. Zooming in from 400% or more (fit width
// on a page much narrower than the view) leaves the attribute as it is, `current`, rather than
// zooming out to 400%.
const zoomAttribute = (value, factor, current) => {
    if (value === 'fit-page' || value === 'fit-width') return value
    if (value === 'in' && factor >= MAX_ZOOM - ZOOM_SLACK) return current ?? String(MAX_ZOOM)
    const wanted = value === 'in' ? ZOOM_STEPS.find(step => step > factor + ZOOM_SLACK) ?? MAX_ZOOM
        : value === 'out' ? ZOOM_STEPS.findLast(step => step < factor - ZOOM_SLACK) ?? MIN_ZOOM
        : Number(value)
    if (!Number.isFinite(wanted)) return 'fit-page'
    const held = Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, wanted))
    return held <= MIN_ZOOM + ZOOM_SLACK ? 'fit-page' : String(held)
}

// A fixed page keeps its own colours, so a theme is a filter over the page (its `filter` part, the
// iframe) and nothing else: highlights and the page number sit beside it, so keep their own colours.
// Sepia tints white to the sepia page (#EFE0C4) and leaves black black. Night inverts, all but a
// little, and turns the hues back round, so a red stays red.
const THEME_FILTERS = Object.freeze({
    sepia: 'brightness(0.794) sepia(0.51)',
    night: 'invert(0.92) hue-rotate(180deg)',
})
// The ink of a page under the night filter: black inverted to 92%. The page number is drawn in it.
const NIGHT_INK = 'rgb(235, 235, 235)'
const themeStyle = document.createElement('style')
document.head.append(themeStyle)

export const makeRenderer = view => {
    let theme = 'paper'
    return {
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
            fxl.setAttribute('zoom', zoomAttribute(value, fxl.zoomFactor, fxl.getAttribute('zoom')))
            await fxl.rendered
            return { factor: fxl.zoomFactor, pans: fxl.pans }
        },
        // Whether the pages are bigger than the view now, so it scrolls to show the rest of them.
        get pans() { return !!view.renderer?.pans },
        // 'paper', 'sepia' or 'night'. See THEME_FILTERS.
        setTheme: name => {
            theme = Object.hasOwn(THEME_FILTERS, name) ? name : 'paper'
            const filter = THEME_FILTERS[theme]
            themeStyle.textContent = filter ? `foliate-view::part(filter) { filter: ${filter}; }` : ''
        },
        // The colour of the ink on the page as shown, for what's drawn beside it, or null for the page's
        // own (bridge.js then reads it from the page).
        get inkColor() { return theme === 'night' ? NIGHT_INK : null },
    }
}
