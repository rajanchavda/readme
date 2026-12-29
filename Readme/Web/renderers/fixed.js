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
export const THEME_FILTERS = Object.freeze({
    paper: null,
    sepia: 'brightness(0.794) sepia(0.51)',
    night: 'invert(0.92) hue-rotate(180deg)',
})
// The ink of a page under the night filter: black inverted to 92%. The page number is drawn in it.
const NIGHT_INK = 'rgb(235, 235, 235)'
// The spine's shadow colour in each theme, as the apps have it (ReadingCSS.swift, ReadingCss.cs), for
// the one a zoomed spread draws on its pages' inner edges (foliate/fixed-layout.js).
export const SPINE_COLORS = Object.freeze({
    paper: 'rgba(70, 50, 25, 0.32)',
    sepia: 'rgba(80, 50, 15, 0.36)',
    night: 'rgba(0, 0, 0, 0.45)',
})
const themeStyle = document.createElement('style')
document.head.append(themeStyle)

export const makeRenderer = view => {
    let theme = 'paper'
    // The part of the view the pages on show cover, in pixels from its top left, or null.
    const pagesBox = () => {
        const rects = (view.renderer?.getContents?.() ?? [])
            .map(({ doc }) => doc.defaultView?.frameElement?.parentElement?.getBoundingClientRect())
            .filter(rect => rect && rect.width >= 1 && rect.height >= 1)
        if (!rects.length) return null
        const left = Math.min(...rects.map(rect => rect.left)), top = Math.min(...rects.map(rect => rect.top))
        const right = Math.max(...rects.map(rect => rect.right)), bottom = Math.max(...rects.map(rect => rect.bottom))
        return { left, top, width: right - left, height: bottom - top }
    }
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
        // Where the fold falls between two zoomed pages drawing their own spine, and the part of the
        // view they cover, in pixels from the view's top left, so the app can turn the page over it.
        // The fold can be panned past either side of the view. Null with one page on show, or at fit
        // page, when the app's own spine is shown.
        spreadOnShow: () => {
            const pages = (view.renderer?.getContents?.() ?? [])
                .map(({ doc }) => doc.defaultView?.frameElement?.parentElement)
                .filter(holder => {
                    const crease = holder?.querySelector('[part=crease]')
                    return crease && getComputedStyle(crease).display !== 'none'
                })
            if (pages.length !== 2) return null
            const [left, right] = pages.map(holder => holder.getBoundingClientRect())
                .sort((a, b) => a.left - b.left)
            const fold = (left.right + right.left) / 2
            const x = Math.max(0, left.left), maxX = Math.min(innerWidth, right.right)
            const y = Math.max(0, Math.min(left.top, right.top))
            const maxY = Math.min(innerHeight, Math.max(left.bottom, right.bottom))
            if (maxX - x < 1 || maxY - y < 1) return null
            return { fold, x, y, width: maxX - x, height: maxY - y }
        },
        // The spot of the pages at `x`, `y` in the view, as shares of their width and height from their
        // top left, which is the same spot at any zoom. A pinch keeps the one between the fingers.
        pageSpotAt: (x, y) => {
            const box = pagesBox()
            return box ? { x: (x - box.left) / box.width, y: (y - box.top) / box.height } : null
        },
        // Pans so the spot `spotX`, `spotY` (see `pageSpotAt`) lies at `x`, `y` in the view, as near as the
        // pages' edges let it.
        showPageSpot: (spotX, spotY, x, y) => {
            const box = pagesBox(), fxl = view.renderer
            if (!box || !fxl) return
            fxl.scrollLeft += box.left + spotX * box.width - x
            fxl.scrollTop += box.top + spotY * box.height - y
        },
        // Pans so `range`, on the page `index` on show, is in the view, about its middle, unless it's
        // already wholly there. For a jump on zoomed pages, which otherwise keep the last page's place.
        showRange: (index, range) => {
            const fxl = view.renderer
            const frame = fxl?.getContents?.().find(page => page.index === index)?.doc?.defaultView?.frameElement
            if (!frame) return
            const inner = range.getBoundingClientRect(), outer = frame.getBoundingClientRect()
            // A page scaled to fit (an EPUB's) is drawn smaller than its own coordinates.
            const k = frame.offsetWidth ? outer.width / frame.offsetWidth : 1
            const left = outer.left + inner.left * k, top = outer.top + inner.top * k
            const width = inner.width * k, height = inner.height * k
            const box = fxl.getBoundingClientRect()
            if (left < box.left || left + width > box.right)
                fxl.scrollLeft += left + width / 2 - (box.left + box.width / 2)
            if (top < box.top || top + height > box.bottom)
                fxl.scrollTop += top + height / 2 - (box.top + box.height / 2)
        },
        // Pans to the top left of the pages, where a page gone to starts.
        showStart: () => {
            const fxl = view.renderer
            if (!fxl) return
            fxl.scrollTop = 0
            fxl.scrollLeft = 0
        },
        // 'paper', 'sepia' or 'night'. See THEME_FILTERS.
        setTheme: name => {
            theme = Object.hasOwn(THEME_FILTERS, name) ? name : 'paper'
            const filter = THEME_FILTERS[theme]
            themeStyle.textContent = `foliate-view { --readme-spine: ${SPINE_COLORS[theme]}; }`
                + (filter ? ` foliate-view::part(filter) { filter: ${filter}; }` : '')
        },
        // The colour of the ink on the page as shown, for what's drawn beside it, or null for the page's
        // own (bridge.js then reads it from the page).
        get inkColor() { return theme === 'night' ? NIGHT_INK : null },
    }
}
