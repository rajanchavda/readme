// One copy of the shared reader (Readme/Web/bridge.js) in a frame of its own. The reading page keeps a
// few: the page being read, and its neighbours, ready under it for the curl to show (reader.js).
import { serve } from './books.js'

const app = parent.readmeApp
const query = new URLSearchParams(location.search)
globalThis.readmeScrolls = query.has('scroll')
globalThis.readmeTouchHost = {
    postMessage: json => app.hear(window, JSON.parse(json)),
    takesKey: event => app.takesKey(event),
}
await import('../Readme/Web/bridge.js')
const { THEME_FILTERS } = await import('../Readme/Web/renderers/fixed.js')

// An EPUB of fixed pages keeps its own colours, black on nothing, which the night page would swallow. It
// gets the filter that PDFs have.
const pagesStyle = document.createElement('style')
document.head.append(pagesStyle)
let theme = 'paper'
let isPDF = false
const dress = () => {
    const isFixed = !isPDF && !globalThis.readmeScrolls && document.querySelector('foliate-view')?.isFixedLayout
    const filter = isFixed ? THEME_FILTERS[theme] : null
    pagesStyle.textContent = filter ? `foliate-view::part(filter) { filter: ${filter}; }` : ''
}

globalThis.readmeFrame = {
    open: async ({ id, format }, ...rest) => {
        isPDF = format === 'pdf'
        const location = await readmeBridge.open(await serve(id), ...rest)
        dress()
        return location
    },
    showRibbon: isMarked => { document.getElementById('ribbon').hidden = !isMarked },
    setColors: ({ page, ribbon, name }) => {
        theme = name
        dress()
        document.documentElement.style.setProperty('--page', page)
        document.documentElement.style.setProperty('--ribbon', ribbon)
    },
    scrollBy: distance => document.querySelector('foliate-view')?.renderer?.scrollBy(0, distance),
    isRightToLeft: () => document.querySelector('foliate-view')?.book?.dir === 'rtl',
}
app.frameReady(window)
