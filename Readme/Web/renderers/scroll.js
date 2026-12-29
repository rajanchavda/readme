// The renderer for a book shown as one long scroll, which the web app offers (scroller.js,
// <readme-scroller>, view.renderer), seen through the same interface as renderers/reflowable.js. It
// always `pans`, so a finger or a wheel scrolls it rather than turning a page.
import { THEME_FILTERS, ZOOM_STEPS } from './fixed.js'

const themeStyle = document.createElement('style')

export const makeRenderer = view => {
    const scroller = () => view.renderer
    let theme = 'paper'
    return {
        get element() { return scroller() },
        get atStart() { return !!scroller()?.atStart },
        get atEnd() { return !!scroller()?.atEnd },
        render: () => scroller().render(),
        get rendered() { return scroller()?.rendered ?? Promise.resolve() },
        contents: () => scroller()?.getContents?.() ?? [],
        indexesOnShow: () => scroller()?.indexesOnShow() ?? [],
        // The app shows the page number itself, as there's no foot of a page to put it on.
        get feet() { return [] },
        pans: true,
        setStyles: css => scroller().setStyles(css),
        goTo: target => scroller().goTo(target),
        setTheme: name => {
            theme = Object.hasOwn(THEME_FILTERS, name) ? name : 'paper'
            const filter = scroller().isFixed ? THEME_FILTERS[theme] : null
            document.head.append(themeStyle)
            themeStyle.textContent = filter ? `foliate-view::part(filter) { filter: ${filter}; }` : ''
        },
        // Multiples of the width that fits, for a book of fixed pages.
        setZoom: async value => {
            const now = scroller().zoom
            const zoom = value === 'in' ? ZOOM_STEPS.find(step => step > now + 0.01) ?? now
                : value === 'out' ? ZOOM_STEPS.findLast(step => step < now - 0.01) ?? 1
                : Math.min(4, Math.max(1, Number(value) || 1))
            await scroller().setZoom(zoom)
            return { factor: scroller().zoom, pans: true }
        },
    }
}
