// Drives <foliate-view> for BookWebView.swift on Mac and BookWebView.cs on Windows. Every method on
// `readmeBridge` is called from the app and answers with plain JSON-safe values. What differs between
// formats is the format adapter's (formats/) and the renderer's (renderers/); this file talks only to
// them. See docs/formats.md.
import './foliate/view.js'
import { Overlayer } from './foliate/overlayer.js'
import { collapse, compare } from './foliate/epubcfi.js'
import { openBookFile } from './bookfile.js'
import * as reflowable from './renderers/reflowable.js'
import * as fixed from './renderers/fixed.js'
import * as scroll from './renderers/scroll.js'
import { withTimeout, finite } from './util.js'

const RENDERERS = { reflowable: reflowable.makeRenderer, fixed: fixed.makeRenderer }

const COMMAND_MS = 15000
const SETTLE_MS = 100
const HIDDEN_SETTLE_MS = 40
const RELAYOUT_MS = 150
const RESOURCES_MS = 5000
const DEFAULT_INLINE_SIZE = 720
// foliate's #container is the view less a 3.5% gutter on each side.
const CONTAINER_SHARE = 0.93

let view = null
let book = null
// The book's format adapter, its reading rules for this book (see formats/epub.js `open`), and the
// renderer for its layout.
let format = null
let reading = null
let renderer = null
let latest = null // the last `relocate` detail from foliate
let relocations = 0
let busy = false // true during a command, so its in-between stops aren't reported
let lastPostedCFI = null
// What was last told to the app, so a location is told once, and again if its marking changes.
let lastPostedKey = null
// Where the reader is: the place they last went to, which a layout change shows again and leaves as
// it was. The spread it then lands on usually starts a little before it, so going back to that
// spread's start instead would creep back a page with each change.
let place = null
let columnCount = 2
// How wide each column should be, in points, or null to let foliate pick.
let columnWidth = null
let laidOutSize = null
let relayoutTimer = null
let queue = Promise.resolve()
// The highlights drawn on the book, by CFI, and the shade each is drawn in, by CFI too.
const highlights = new Set()
const highlightColors = new Map()
// For a highlight the app gave no shade.
const DEFAULT_HIGHLIGHT_COLOR = '#f2c744'
// The words each highlight was made on, by CFI, for finding it again (see `anchorHighlight`).
const highlightTexts = new Map()
// The reading marker: a point CFI at the start of the spread the reader marked, or null.
let marker = null

// Sends a message to the app as a JSON string: to WKWebView's `readme` handler on Mac, to WebView2's
// host on Windows, or to the page's own `readmeTouchHost` in the phone web app (pwa/).
const macHandler = () => globalThis.webkit?.messageHandlers?.readme
const isWindowsHost = () => !macHandler() && !!globalThis.chrome?.webview
const touchHost = () => globalThis.readmeTouchHost
const postToApp = message => {
    const json = JSON.stringify(message)
    const handler = macHandler()
    if (touchHost()) touchHost().postMessage(json)
    else if (handler) handler.postMessage(json)
    else globalThis.chrome?.webview?.postMessage(json)
}

// Windows only. WebView2 keeps keys, wheel turns and pointer moves to itself once the page has focus,
// so the app's keyboard accelerators, swipe tracking and toolbar never see them. The page passes them
// on instead. On Mac the app's own event monitors see them, so none of this runs there.
const forwardInput = target => {
    if (!isWindowsHost()) return
    target.addEventListener('keydown', event => postToApp({
        type: 'key', key: event.key, code: event.code, repeat: event.repeat,
        ctrl: event.ctrlKey, shift: event.shiftKey, alt: event.altKey, meta: event.metaKey,
    }))
    // The wheel would otherwise scroll foliate's paginated container, which it takes as a move. The
    // app decides what a wheel or a swipe does, as the Mac app's scroll monitor does there. A zoomed
    // page bigger than the view keeps its wheel, which pans it, and the app never sees it to turn by.
    target.addEventListener('wheel', event => {
        if (renderer?.pans) return
        event.preventDefault()
        postToApp({
            type: 'wheel', deltaX: event.deltaX, deltaY: event.deltaY, deltaMode: event.deltaMode,
            ctrl: event.ctrlKey,
        })
    }, { passive: false })
    // The pointer moving over the page wakes the toolbar. A few times a second is plenty for that.
    let lastPointer = 0
    target.addEventListener('pointermove', event => {
        if (event.timeStamp - lastPointer < 100) return
        lastPointer = event.timeStamp
        postToApp({ type: 'pointer' })
    })
    // The left button, for the app to tell a plain click near an edge, which turns the page, from a
    // drag or a double or triple click, which select. On Mac the app's mouse monitor sees it. Points
    // are in the reader page, as the app places the book by it, and a drag is told once, when it's
    // gone further than EdgeClick.Slop. A press says what's under it (see `spotAt`), found now,
    // before the click can follow a link and change the page.
    const pagePoint = event => {
        const r = target.defaultView?.frameElement?.getBoundingClientRect() ?? { left: 0, top: 0 }
        return { x: event.clientX + r.left, y: event.clientY + r.top }
    }
    let pressed = null
    target.addEventListener('mousedown', event => {
        if (event.button !== 0) return
        pressed = { x: event.clientX, y: event.clientY }
        const point = pagePoint(event)
        postToApp({
            type: 'press', ...point, count: event.detail, spot: spotAt(point.x, point.y),
            plain: !(event.shiftKey || event.ctrlKey || event.altKey || event.metaKey),
        })
    })
    target.addEventListener('mousemove', event => {
        if (!pressed || !(event.buttons & 1)) return
        if (Math.hypot(event.clientX - pressed.x, event.clientY - pressed.y) <= 4) return
        pressed = null
        postToApp({ type: 'drag', ...pagePoint(event) })
    })
    target.addEventListener('mouseup', event => {
        if (event.button !== 0) return
        pressed = null
        postToApp({ type: 'release', ...pagePoint(event), count: event.detail })
    })
}
forwardInput(document)

// The phone web app only. The app turns the page by a swipe or a tap, so it's told of both, and only a
// long press, which selects words, is left to the page. foliate would drag its own columns along with
// the finger, so its touch handlers never hear of it: these listen on the window, on the way down,
// ahead of foliate's on the document.
const TAP_SLOP = 10
const TAP_MS = 300
const forwardTouch = target => {
    if (!touchHost()) return
    const page = target.defaultView
    const isSelecting = () => target.getSelection()?.isCollapsed === false
    let touch = null
    let lastTouch = -Infinity
    let pinch = null
    const spanOf = ([a, b]) => Math.hypot(a.screenX - b.screenX, a.screenY - b.screenY) || 1
    const cancel = () => {
        if (touch?.isDrag) postToApp({ type: 'drag-cancel' })
        touch = null
    }
    const on = (type, listener) => page.addEventListener(type, event => {
        // The app's own controls are in the same document as the book.
        if (target === document && !view?.contains(event.target)) return
        // A zoomed page bigger than the view pans under the finger instead, and still takes a tap.
        const pans = !!renderer?.pans
        if (!pans) event.stopImmediatePropagation()
        listener(event, pans)
    }, { capture: true, passive: false })
    on('touchstart', event => {
        if (event.touches.length > 1) {
            cancel()
            pinch = event.touches.length === 2 ? { from: spanOf(event.touches), to: 0 } : null
            return
        }
        // Screen points for the way it goes, as the app moves the page along with the finger.
        const { clientX, clientY, screenX, screenY } = event.changedTouches[0]
        const r = page.frameElement?.getBoundingClientRect() ?? { left: 0, top: 0 }
        const x = clientX + r.left, y = clientY + r.top
        // What's under it is found now, before the tap can follow a link or clear a selection.
        touch = { x, y, screenX, screenY, spot: spotAt(x, y), start: event.timeStamp, isDrag: false, moved: false }
    })
    on('touchmove', (event, pans) => {
        // Two fingers zoom the book's page (or its text), not the whole app.
        if (pinch) {
            event.preventDefault()
            if (event.touches.length === 2) pinch.to = spanOf(event.touches)
            return
        }
        // Once words are selected, by a long press, the finger is choosing more of them.
        if (isSelecting()) return cancel()
        if (!pans) event.preventDefault()
        if (!touch) return
        const { screenX, screenY } = event.changedTouches[0]
        const dx = screenX - touch.screenX, dy = screenY - touch.screenY
        if (!touch.moved && Math.hypot(dx, dy) >= TAP_SLOP) {
            touch.moved = true
            touch.isDrag = !pans && Math.abs(dx) > Math.abs(dy)
        }
        if (touch.isDrag) postToApp({ type: 'drag', dx, y: touch.y })
    })
    on('touchend', event => {
        lastTouch = event.timeStamp
        if (pinch) {
            if (event.touches.length) return
            if (pinch.to) postToApp({ type: 'pinch', scale: pinch.to / pinch.from })
            pinch = null
        }
        if (!touch) return
        const elapsed = event.timeStamp - touch.start
        if (touch.isDrag)
            postToApp({ type: 'drag-end', dx: event.changedTouches[0].screenX - touch.screenX, y: touch.y, ms: elapsed })
        else if (!touch.moved && elapsed < TAP_MS && !isSelecting())
            postToApp({ type: 'tap', x: touch.x, y: touch.y, spot: touch.spot, isTouch: true })
        touch = null
    })
    on('touchcancel', cancel)

    // A mouse or a pen, and the keyboard, which the page would otherwise keep to itself. The app says
    // whether it takes a key, so the browser doesn't act on it too (its own Find, say).
    const inBook = event => target !== document || view?.contains(event.target)
    let pressed = null
    target.addEventListener('mousedown', event => {
        if (event.button !== 0 || !inBook(event)) return
        const r = page.frameElement?.getBoundingClientRect() ?? { left: 0, top: 0 }
        const x = event.clientX + r.left, y = event.clientY + r.top
        pressed = { x, y, spot: spotAt(x, y), inX: event.clientX, inY: event.clientY }
    }, true)
    target.addEventListener('mouseup', event => {
        const press = pressed
        pressed = null
        // A tap sends mouse events after it, and was told of already.
        if (!press || event.timeStamp - lastTouch < 1000 || isSelecting()) return
        if (Math.hypot(event.clientX - press.inX, event.clientY - press.inY) > 4) return
        postToApp({ type: 'tap', x: press.x, y: press.y, spot: press.spot, isTouch: false, count: event.detail })
    }, true)
    let lastMove = 0
    target.addEventListener('mousemove', event => {
        if (event.timeStamp - lastMove < 150 || event.timeStamp - lastTouch < 1000) return
        lastMove = event.timeStamp
        postToApp({ type: 'pointer' })
    })
    target.addEventListener('wheel', event => {
        if (renderer?.pans && !event.ctrlKey) return
        event.preventDefault()
        postToApp({ type: 'wheel', deltaX: event.deltaX, deltaY: event.deltaY, ctrl: event.ctrlKey })
    }, { passive: false })
    target.addEventListener('keydown', event => {
        if (touchHost().takesKey?.(event)) event.preventDefault()
    })
}
forwardTouch(document)

// Whether the point `x`, `y` in a section's page is on a line of its text, where a double or triple
// click selects a word or a paragraph: the empty end of a line too, as the browser selects from
// there as well. The gaps between lines and paragraphs, and the margins beside the text, are not.
// The caret lands in the nearest text even well away from any, so its lines have to hold the point.
const isOnText = (doc, x, y) => {
    const at = doc.caretPositionFromPoint?.(x, y) ?? doc.caretRangeFromPoint?.(x, y)
    const node = at?.offsetNode ?? at?.startContainer
    if (node?.nodeType !== 3) return false
    let block = node.parentElement
    while (block && doc.defaultView.getComputedStyle(block).display.startsWith('inline')) block = block.parentElement
    const area = block?.getBoundingClientRect()
    if (!area || x < area.left || x > area.right) return false
    const range = doc.createRange()
    range.selectNodeContents(node)
    for (const line of range.getClientRects())
        if (y >= line.top && y <= line.bottom) return true
    return false
}

// What's under the point `x`, `y` in the reader page, for a click near an edge: 'own' when the
// page takes the click itself (a link, which it follows, a highlight, which it shows, or anywhere
// while text is selected, as the click only puts the selection away), 'text' when a double or
// triple click there would select, or 'blank'. The app turns the page at once for 'blank', after
// the double-click time for 'text', and never for 'own'. Asked as the button goes down, before
// the click clears any selection.
const spotAt = (x, y) => {
    const contents = renderer?.contents() ?? []
    if (contents.some(({ doc }) => doc?.getSelection()?.isCollapsed === false)) return 'own'
    for (const { doc, overlayer } of contents) {
        const frame = doc?.defaultView?.frameElement
        if (!frame) continue
        const r = frame.getBoundingClientRect()
        if (x < r.left || x > r.right || y < r.top || y > r.bottom) continue
        const inX = x - r.left, inY = y - r.top
        if (doc.elementFromPoint(inX, inY)?.closest?.('a[href]')) return 'own'
        const [value] = overlayer?.hitTest?.({ x: inX, y: inY }) ?? []
        if (value && highlights.has(value)) return 'own'
        return isOnText(doc, inX, inY) ? 'text' : 'blank'
    }
    return 'blank'
}

// Whether the visible spread holds the marker: it's at or after the spread's start, and before its
// end, which is where the next spread starts. A spread with nothing in it to span, such as a lone
// image, holds a marker at its start, and the last one holds any after it.
const holdsMarker = () => {
    if (!marker || !latest?.cfi) return false
    // A format of fixed pages says by its pages (formats/pdf.js).
    if (reading.holdsMarker) return reading.holdsMarker(view, marker, {
        indexes: renderer.indexesOnShow?.() ?? renderer.contents().map(content => content.index), atEnd: renderer.atEnd,
    })
    try {
        const start = collapse(latest.cfi)
        const end = collapse(latest.cfi, true)
        if (compare(marker, start) < 0) return false
        return compare(marker, end) < 0 || compare(start, end) === 0 || !!renderer?.atEnd
    } catch (error) {
        console.warn(error)
        return false
    }
}

const currentDocument = () => renderer?.contents()[0]?.doc ?? null

// Lets layout that follows a move land: fonts, then the resize observers, which run in a
// rendering update. A page that isn't visible gets no animation frames, hence the timer.
const settle = async (hiddenWait = SETTLE_MS) => {
    const fonts = currentDocument()?.fonts?.ready
    if (fonts) await withTimeout(fonts, SETTLE_MS, 'fonts').catch(() => {})
    await new Promise(resolve => {
        const timer = setTimeout(resolve, document.hidden ? hiddenWait : SETTLE_MS)
        requestAnimationFrame(() => requestAnimationFrame(() => {
            clearTimeout(timer)
            resolve()
        }))
    })
}

// Images count as loaded once fetched, but are painted blank until decoded. An SVG <image> has
// no decode() of its own, so an <img> decodes the same file for it.
const decodedImages = doc => [...doc.querySelectorAll('img, image')].map(element => {
    if (element.decode) return element.decode()
    const source = new Image()
    source.src = element.href?.baseVal ?? ''
    return source.decode()
})

const location = () => {
    if (!latest) return null
    // Where the spread starts, and its pages, by the format's rules.
    return {
        cfi: latest.cfi,
        fraction: reading.fraction(latest),
        chapterTitle: latest.tocItem?.label?.trim() || null,
        chapterMinutesLeft: reading.chapterMinutesLeft(latest),
        isAtStart: renderer.atStart,
        isAtEnd: renderer.atEnd,
        page: Math.max(1, reading.page(latest)),
        pageCount: Math.max(1, Math.trunc(reading.pageCount(latest))),
        // The page's printed label, such as "iii", for a format whose pages have them.
        pageLabel: reading.pageLabel?.(latest) ?? null,
        isMarked: holdsMarker(),
    }
}

const postKey = current => `${current.cfi}|${current.isMarked}`

const post = () => {
    const current = location()
    if (!current || postKey(current) === lastPostedKey) return
    lastPostedCFI = current.cfi
    lastPostedKey = postKey(current)
    postToApp({ type: 'relocate', location: current })
}

// foliate ignores a turn while the last one is finishing, so commands wait in line. A command
// that never finishes gives up its place, so a bad book can't block the ones behind it.
const enqueue = run => {
    const result = queue.then(async () => {
        busy = true
        try {
            return await withTimeout(run(), COMMAND_MS, 'command')
        } finally {
            busy = false
        }
    })
    queue = result.catch(() => {})
    return result
}

// Resolves to the new location, or null if nothing moved. The reader's place is then `target`, or
// the start of where they landed. A `jump` (anything but a turn) on pages bigger than the view pans
// to where it went: `target`'s words, or the top left of the pages.
const navigate = (move, target, { jump = false } = {}) => enqueue(async () => {
    const before = relocations
    await move()
    await settle()
    if (jump) await showJumpTarget(target)
    if (relocations === before) return null
    place = target ?? latest?.cfi ?? place
    post()
    return location()
})

// The words `cfi` leads to on a page on show, as a range in that page, with its index, or null.
const rangeOnShow = cfi => {
    let resolved
    try {
        resolved = view.resolveNavigation(cfi)
    } catch {
        return null
    }
    const doc = renderer?.contents().find(({ index }) => index === resolved?.index)?.doc
    if (!doc) return null
    try {
        const range = reading?.matchRange?.(cfi, doc) ?? resolved.anchor(doc)
        return typeof range?.getBoundingClientRect === 'function' ? { index: resolved.index, range } : null
    } catch {
        return null
    }
}

// On zoomed pages, which keep the place on the page a turn left them at, a jump pans to its words,
// or else to the top left of the pages, once they're drawn.
const showJumpTarget = async cfi => {
    if (!renderer?.pans || !renderer.showRange) return
    await renderer.rendered
    const found = cfi ? rangeOnShow(cfi) : null
    if (found) renderer.showRange(found.index, found.range)
    else renderer.showStart()
}

const sizeOf = element => {
    const { width, height } = element.getBoundingClientRect()
    return `${width}x${height}`
}

// foliate caps columns by how many fit at this size, which would overrule us in a narrow view.
// Setting the size is also what makes it lay out again, as it would not for a new column count
// alone, or in a hidden page, where its resize observer doesn't run.
const fitColumns = () => {
    const { element } = renderer
    laidOutSize = sizeOf(element)
    element.setAttribute('max-column-count', String(columnCount))
    const { width } = element.getBoundingClientRect()
    const { gap, inlineSize } = spread(width)
    element.setAttribute('gap', `${gap}%`)
    element.setAttribute('max-inline-size', `${inlineSize}px`)
    // A renderer of fixed pages shows them one or two at a time instead.
    return renderer.setColumns?.(columnCount)
}

// A book's margins: the text stands as far from the spine as from the page's outer edge. foliate
// puts half its column gap, G, inside the page on each side of each column (Readme's paginator lets
// its outer tracks shrink to nothing), so with the container filling the view, columns of width `c`
// leave G = (width - columns * c) / columns, and every margin is G / 2. foliate works its gap out
// as g / (1 - g) of the container, so it's asked for g = G / (container + G), and for columns
// exactly as wide as the view shares out, so the container fills it.
const MIN_GAP_SHARE = 0.04
const spread = width => {
    if (!(width > 0)) return { gap: GAP_SHARE * 100, inlineSize: DEFAULT_INLINE_SIZE }
    const wanted = textWidth(width)
    const gap = Math.max(MIN_GAP_SHARE * width, (width - columnCount * wanted) / columnCount)
    return { gap: gap / (width + gap) * 100, inlineSize: width / columnCount }
}

// The width of the text in each column: what foliate's own layout made of the column width asked
// for, before the margins were evened out. SpreadLayout's character widths were measured against
// these lines, so the text stays exactly as wide as it was and only the margins move.
// foliate's own layout: its container is at most CONTAINER_SHARE of the view, and at most
// `max-inline-size` a column, and its gap is GAP_SHARE / (1 - GAP_SHARE) of the container.
const GAP_SHARE = 0.07
const textWidth = width => {
    const container = Math.min(width * CONTAINER_SHARE, columnCount * foliateInlineSize(width))
    return container / columnCount - GAP_SHARE / (1 - GAP_SHARE) * container
}

// The `max-inline-size` the column width asked for used to be given to foliate as.
const foliateInlineSize = width => {
    if (columnWidth > 0) {
        const container = columnWidth / (1 / columnCount - GAP_SHARE / CONTAINER_SHARE)
        // Wider than the view allows: ask for exactly the columns that fill it.
        return Math.floor(Math.min((container + GAP_SHARE * width) / columnCount, width / columnCount))
    }
    const fits = Math.ceil(width * CONTAINER_SHARE / DEFAULT_INLINE_SIZE) >= columnCount
    return fits ? DEFAULT_INLINE_SIZE : Math.floor(width / columnCount)
}

// foliate paints the margins around the pages (its `filter` part) with the page's colour, but after
// a restyle it does so in an animation frame, and a page in a window that's never shown, as the
// curl's offscreen one is, never gets one. Its pictures would keep the old theme's margins, so they
// take the page's colour here, at once.
const marginStyle = document.createElement('style')
document.head.append(marginStyle)
const paintMargins = () => {
    const doc = currentDocument()
    if (!doc?.body) return
    const color = doc.defaultView.getComputedStyle(doc.body).backgroundColor
    marginStyle.textContent = `foliate-view::part(filter) { background: ${color} !important; }`
}

// `theme` ('paper', 'sepia' or 'night') is for a renderer of fixed pages, whose own colours can't be
// restyled (renderers/fixed.js `setTheme`). Flowing text takes its colours from `css`.
const setLayout = async (css, columns, width, theme) => {
    columnCount = Math.max(1, Math.trunc(finite(columns, 2)))
    columnWidth = Number.isFinite(width) && width > 0 ? width : null
    await fitColumns()
    renderer.setStyles(css ?? '')
    renderer.setTheme?.(theme ?? 'paper')
    paintMargins()
    showPageNumber()
}

// A highlight's words without their spacing, which a selection and a range give differently.
const wordsOf = text => text.replace(/\s+/g, '')

// The first place `text` is in `doc`, spacing aside, as a range, or null.
const findWords = (doc, text) => {
    const wanted = wordsOf(text)
    if (!wanted || !doc.body) return null
    const nodes = []
    const starts = []
    let words = ''
    const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        for (let offset = 0; offset < node.data.length; offset++) {
            if (/\s/.test(node.data[offset])) continue
            nodes.push(node)
            starts.push(offset)
            words += node.data[offset]
        }
    }
    const at = words.indexOf(wanted)
    if (at < 0) return null
    const last = at + wanted.length - 1
    const range = doc.createRange()
    range.setStart(nodes[at], starts[at])
    range.setEnd(nodes[last], starts[last] + 1)
    return range
}

// The CFI to draw a highlight at. A format whose text can be laid out anew (`findsHighlightsByText`:
// a PDF's text layer, which a newer PDF.js may build differently) has a highlight whose CFI no longer
// leads to its words found again by them on the same page, the first place they're on it, and the
// app told, to keep the new CFI. Until the page's text is there, or when the words aren't on it, the
// highlight stays where its CFI says.
const anchorHighlight = cfi => {
    const text = highlightTexts.get(cfi)
    if (!text || !format?.findsHighlightsByText) return cfi
    let resolved
    try {
        resolved = view.resolveNavigation(cfi)
    } catch {
        return cfi
    }
    const doc = renderer?.contents().find(({ index }) => index === resolved?.index)?.doc
    // A page that couldn't be drawn has only a note saying so, whose words aren't the book's.
    if (!doc || doc.querySelector('.readme-page-error')) return cfi
    try {
        if (wordsOf(resolved.anchor(doc)?.toString() ?? '') === wordsOf(text)) return cfi
    } catch {
        // The CFI leads nowhere on the page.
    }
    const found = findWords(doc, text)
    if (!found) return cfi
    const to = view.getCFI(resolved.index, found)
    if (to === cfi) return cfi
    // It takes its colour along, unless the words it's found on are marked already.
    const color = highlightColors.get(cfi)
    if (color && !highlights.has(to)) highlightColors.set(to, color)
    highlightColors.delete(cfi)
    highlights.delete(cfi)
    highlights.add(to)
    highlightTexts.delete(cfi)
    highlightTexts.set(to, text)
    view.deleteAnnotation({ value: cfi }).catch(error => console.warn(error))
    postToApp({ type: 'highlight-moved', cfi, to })
    return to
}

// The section (a PDF's page) a CFI leads to, or null.
const indexOfPlace = cfi => {
    try {
        return view.resolveNavigation(cfi)?.index ?? null
    } catch {
        return null
    }
}

const drawHighlight = cfi => view.addAnnotation({ value: anchorHighlight(cfi) })

// Before highlights the app gives are found again by their words, the pages on show are let finish
// drawing: a page's text is drawn in parts, and a part could hold the same words earlier on the page,
// which a highlight would be moved to for good. Highlights drawn as a page finishes (the
// `create-overlay` listener) don't wait, as that's part of the drawing.
const TEXT_DRAWN_TRIES = 10
const textDrawn = async () => {
    if (!format?.findsHighlightsByText || !renderer) return
    for (let tries = 0; tries < TEXT_DRAWN_TRIES; tries++) {
        const drawing = renderer.rendered
        await drawing
        if (drawing === renderer.rendered) return
    }
}

// Search, by the format's rules (see formats/epub.js `search`). A newer search stops an older one
// between sections. It never moves the book or marks the page.
let searchGeneration = 0

const search = async (query, limit) => {
    const generation = ++searchGeneration
    const found = await reading.search(view, query, limit, () => generation === searchGeneration)
    if (!found) return { matches: [], isCapped: false, isCancelled: true }
    return { matches: found.matches, isCapped: found.isCapped, isCancelled: false }
}

// The search match the reader picked, blinking for a moment in its own colour, which no highlight
// has. See the `draw-annotation` listener.
const FLASH_MS = 2000
// How strongly it shows over the moment: three blinks between dim and strong, then a fade.
const FLASH_OPACITIES = [
    { opacity: 0.12, offset: 0 }, { opacity: 0.55, offset: 0.1 }, { opacity: 0.12, offset: 0.2 },
    { opacity: 0.55, offset: 0.3 }, { opacity: 0.12, offset: 0.4 }, { opacity: 0.55, offset: 0.5 },
    { opacity: 0.4, offset: 0.7 }, { opacity: 0, offset: 1 },
]
let flashing = null
let flashColor = null
let flashGroup = null
let flashTimer = null

// A highlight made on the glowing words takes over from the glow, which would otherwise fade it and
// then take it away.
const stopFlashing = cfi => {
    if (cfi !== flashing) return
    clearTimeout(flashTimer)
    flashing = null
}

// The words a match's place leads to, as a CFI to draw: the place itself, or, for a format whose
// matches are found without laying their pages out (a PDF's, `matchRange`), the words in its page's
// text as drawn, once the page on show is.
const flashTarget = async cfi => {
    if (!reading?.matchRange) return cfi
    await renderer?.rendered
    let index
    try {
        index = view.resolveNavigation(cfi)?.index
    } catch {
        return cfi
    }
    const doc = renderer?.contents().find(contents => contents.index === index)?.doc
    const range = doc ? reading.matchRange(cfi, doc) : null
    return range ? view.getCFI(index, range) : cfi
}

const flash = async (cfi, color) => {
    cfi = await flashTarget(cfi)
    // On zoomed pages, where it glows is where the reader looks.
    const found = renderer?.pans && renderer.showRange ? rangeOnShow(cfi) : null
    if (found) renderer.showRange(found.index, found.range)
    clearTimeout(flashTimer)
    if (flashing) view.deleteAnnotation({ value: flashing }).catch(error => console.warn(error))
    flashing = null
    flashGroup = null
    if (highlights.has(cfi)) return
    flashing = cfi
    flashColor = color
    view.addAnnotation({ value: cfi }).catch(error => console.warn(error))
    flashTimer = setTimeout(() => {
        if (flashing !== cfi) return
        flashing = null
        view.deleteAnnotation({ value: cfi }).catch(error => console.warn(error))
    }, FLASH_MS)
}

// The page number, dim in the outer corner under the right-hand page, using foliate's own page
// footer. Being part of the page, it's in the curl's pictures and turns with its page. foliate
// makes the footer again at every layout, so this is called after each move and restyle.
const pageNumberCell = () => {
    const feet = renderer?.feet
    if (!feet?.length) return null
    return book?.dir === 'rtl' ? feet[0] : feet[feet.length - 1]
}

const showPageNumber = () => {
    const feet = renderer?.feet
    const cell = pageNumberCell()
    if (!cell || !latest) return
    for (const foot of feet) if (foot !== cell) foot.textContent = ''
    cell.textContent = reading?.pageLabel?.(latest) ?? String(pageNow())
    // In the ink of the page as shown, which a fixed page's theme filter can change.
    const body = currentDocument()?.body
    if (renderer.inkColor) cell.style.color = renderer.inkColor
    else if (body) cell.style.color = body.ownerDocument.defaultView.getComputedStyle(body).color
    cell.style.opacity = '0.35'
    cell.style.textAlign = 'end'
}

// Makes a layout change, then goes back to the reader's place, which foliate's own re-rendering
// hasn't moved.
const holdingPlace = async change => {
    const cfi = place ?? lastPostedCFI ?? view.lastLocation?.cfi
    await change()
    await settle()
    if (cfi) await view.goTo(cfi)
    await settle()
    post()
}

const relayout = () => enqueue(async () => {
    if (sizeOf(renderer.element) === laidOutSize) post()
    else await holdingPlace(fitColumns)
})

const scheduleRelayout = () => {
    clearTimeout(relayoutTimer)
    relayoutTimer = setTimeout(() => {
        relayoutTimer = null
        relayout().catch(error => console.warn(error))
    }, RELAYOUT_MS)
}

// Resolves to the location once the page is done changing, so what's on it can be photographed:
// a pending relayout has run, fonts and images are in, and foliate has paginated around them.
const settled = async () => {
    while (relayoutTimer !== null) await new Promise(resolve => setTimeout(resolve, 25))
    return enqueue(async () => {
        const doc = currentDocument()
        if (doc) {
            await withTimeout(Promise.allSettled([doc.fonts.ready, ...decodedImages(doc)]),
                RESOURCES_MS, 'resources').catch(() => {})
            // foliate paginates again from a resize observer, which a hidden page runs late if at all.
            // Then the pages on show are drawn: a fixed page's canvas and text come after its layout,
            // and the curl photographs them (renderers/fixed.js `rendered`).
            if (document.hidden) renderer.render()
            await withTimeout(renderer.rendered, RESOURCES_MS, 'drawing').catch(() => {})
            // A move has already waited its full time, and the offscreen view has to keep up with a
            // reader turning pages.
            await settle(HIDDEN_SETTLE_MS)
        }
        post()
        return location()
    })
}

const firstSectionIndex = () => book.sections.findIndex(section => section.linear !== 'no')
const lastSectionIndex = () => book.sections.findLastIndex(section => section.linear !== 'no')

// How many pages an end of the book can be from where foliate first lands, at most.
const END_STEPS = 50

const pageNow = () => reading?.page(latest) ?? 1

// The spread that holds the start of `page`: the page is from the spread's own up to the next
// spread's. foliate lands by fraction, which it measures by layout rather than text, so this turns
// back or on from there until that's so.
const goToPage = async page => {
    // A format whose pages are its own goes straight there.
    if (reading.indexOfPage) return renderer.goTo({ index: reading.indexOfPage(page) })
    const total = reading.pageCount(latest)
    await view.goToFraction(Math.min(1, Math.max(0, (page - 1) / total)))
    for (let i = 0; i < END_STEPS && pageNow() > page && !renderer.atStart; i++) await view.prev()
    for (let i = 0; i < END_STEPS && !renderer.atEnd; i++) {
        await view.next()
        if (pageNow() > page) {
            await view.prev()
            break
        }
    }
}

// The first or last spread. foliate lands near an end by fraction, and can stop a spread short of
// it, so this turns the rest of the way.
const goToEdge = async atEnd => {
    const index = atEnd ? lastSectionIndex() : firstSectionIndex()
    await renderer.goTo({ index, anchor: atEnd ? 1 : 0 })
    for (let i = 0; i < END_STEPS && !(atEnd ? renderer.atEnd : renderer.atStart); i++)
        await (atEnd ? view.next() : view.prev())
}

const open = async (url, cfi, css, columns, width, theme) => {
    // Chosen here by the first bytes, as foliate would otherwise try readers that aren't bundled.
    const opened = await openBookFile(url)
    format = opened.format
    reading = await format.open(opened.file)
    book = reading.book

    busy = true
    view = document.createElement('foliate-view')
    // The web app can show a book as one long scroll, and says so before the book opens.
    book.scrolls = !!globalThis.readmeScrolls
    renderer = (book.scrolls ? scroll.makeRenderer : RENDERERS[format.layout])(view)
    view.addEventListener('relocate', ({ detail }) => {
        latest = detail
        relocations++
        showPageNumber()
        if (busy) return
        // foliate re-rendering, usually mid-resize, so wait to see where it ends up.
        if (detail.reason === 'anchor') scheduleRelayout()
        else {
            // A move of foliate's own, such as following a link in the book.
            place = detail.cfi
            post()
        }
    })
    view.addEventListener('external-link', event => event.preventDefault())
    // A link in the book waits its turn with the commands, so a layout change under way can't undo
    // it. The app hears it's been followed, and again once it's landed, as a move it didn't ask for.
    view.addEventListener('link', event => {
        event.preventDefault()
        const { href } = event.detail
        const tell = landed => postToApp({ type: 'link', landed })
        tell(false)
        navigate(() => view.goTo(href), undefined, { jump: true }).catch(error => console.warn(error)).finally(() => tell(true))
    })
    // Highlights: the page tells the app about a selection worth marking and about a click on a mark.
    const tellApp = postToApp
    const rectOf = range => {
        const frame = range.startContainer.ownerDocument.defaultView?.frameElement
        const offset = frame?.getBoundingClientRect() ?? { left: 0, top: 0 }
        const r = range.getBoundingClientRect()
        return { x: r.left + offset.left, y: r.top + offset.top, width: r.width, height: r.height }
    }
    view.addEventListener('load', ({ detail: { doc, index } }) => {
        forwardInput(doc)
        forwardTouch(doc)
        const report = () => {
            const selection = doc.getSelection()
            const text = selection?.toString().trim()
            if (!selection || selection.isCollapsed || !text) return tellApp({ type: 'selection' })
            const range = selection.getRangeAt(0)
            const cfi = view.getCFI(index, range)
            // Without the range in it a CFI is only the section, which isn't worth marking.
            if (!cfi.includes(',')) return tellApp({ type: 'selection' })
            tellApp({
                type: 'selection', cfi, text, rect: rectOf(range),
                fraction: reading.selectionFraction(view, index, range),
                label: view.getProgressOf(index, range).tocItem?.label ?? null,
            })
        }
        let timer
        doc.addEventListener('selectionchange', () => {
            // A selection still being made is reported when the pointer lets go. A phone's selection
            // handles are the system's, whose pointer the page never sees, so in the web app it's
            // reported once it stops changing.
            const isCollapsed = doc.getSelection()?.isCollapsed
            if (!isCollapsed && !touchHost()) return
            clearTimeout(timer)
            timer = setTimeout(report, isCollapsed ? 50 : 250)
        })
        doc.addEventListener('pointerup', () => { clearTimeout(timer); timer = setTimeout(report, 30) })
        doc.addEventListener('keyup', event => {
            if (event.key.startsWith('Arrow') || event.key === 'Shift') {
                clearTimeout(timer)
                timer = setTimeout(report, 150)
            }
        })
    })
    view.addEventListener('draw-annotation', ({ detail: { draw, annotation } }) => {
        if (annotation.value !== flashing) {
            const color = highlightColors.get(annotation.value) ?? DEFAULT_HIGHLIGHT_COLOR
            return draw(Overlayer.highlight, { color })
        }
        // The picked search match: it blinks, then fades.
        draw((rects, options) => {
            const g = Overlayer.highlight(rects, options)
            g.animate(FLASH_OPACITIES, { duration: FLASH_MS, fill: 'forwards' })
            flashGroup = g
            return g
        }, { color: flashColor })
    })
    // Also when a PDF page's text is made anew, with `waits` for the renderer's `rendered` to wait on.
    // Only the highlights on that page: another page on show may still be drawing its text, and one
    // found again by its words there could be moved for good to the same words earlier on.
    view.addEventListener('create-overlay', ({ detail: { index, waits } }) => {
        for (const cfi of [...highlights]) {
            if (index !== undefined && indexOfPlace(cfi) !== index) continue
            const drawn = drawHighlight(cfi).catch(error => console.warn(error))
            waits?.push(drawn)
        }
    })
    view.addEventListener('show-annotation', ({ detail: { value, range } }) => {
        if (!highlights.has(value)) return
        tellApp({ type: 'highlight', cfi: value, rect: rectOf(range) })
    })
    // Otherwise a big image can be painted blank and repainted later when it's decoded, which a page
    // that isn't visible may never do, leaving a gap in a snapshot.
    view.addEventListener('load', ({ detail: { doc } }) => {
        for (const image of doc.querySelectorAll('img, image')) image.decoding = 'sync'
    })
    document.body.append(view)
    await view.open(book)

    // A range foliate can't express as a CFI shouldn't lose the location, only its precision.
    const originalGetCFI = view.getCFI.bind(view)
    view.getCFI = (index, range) => {
        try {
            return originalGetCFI(index, range)
        } catch (error) {
            console.warn(error)
            return originalGetCFI(index)
        }
    }
    renderer.element.setAttribute('flow', 'paginated')
    await setLayout(css, columns, width, theme)
    // foliate opens a place it can't resolve at the start, without saying so.
    let wentToCFI = !!cfi && !!view.resolveNavigation(cfi)
    try {
        await view.init({ lastLocation: cfi ?? null })
    } catch (error) {
        console.warn('Could not go to the saved place', error)
        wentToCFI = false
    }
    // Going to a place foliate can't find fails quietly, so check that it moved.
    if (!relocations || !currentDocument()) {
        wentToCFI = false
        await renderer.goTo({ index: firstSectionIndex(), anchor: 0 })
    }
    if (!relocations) throw new Error('The book could not be displayed')
    await settle()
    // A place that took the book somewhere is kept as it was given.
    place = wentToCFI ? cfi : latest?.cfi ?? null
    busy = false
    post()
    new ResizeObserver(scheduleRelayout).observe(renderer.element)
    return location()
}

const tocEntries = async () => {
    // Null for a link that leads nowhere in the book, which the contents then show as inert.
    const fractionOf = async href => {
        try {
            return await reading.tocFraction(href)
        } catch (error) {
            console.warn(error)
            return null
        }
    }
    const entries = []
    const walk = async (items, level) => {
        for (const item of items ?? []) {
            const href = item.href ?? ''
            entries.push({
                title: item.label?.trim() ?? '',
                href,
                level,
                fraction: await fractionOf(href),
            })
            await walk(item.subitems, level + 1)
        }
    }
    await walk(book.toc, 0)
    return entries
}

// A title or a name is a string, or a map from language to string when the book gives it in several.
const plainText = value => {
    if (typeof value === 'string') return value.trim() || null
    if (value && typeof value === 'object') return plainText(Object.values(value)[0])
    return null
}

// What the library shows of a book. The first author, as the shelf has room for one. Also the
// format, and what the reader offers for it, which the app's controls go by.
const infoOf = (book, format, rules) => {
    const metadata = book?.metadata ?? {}
    const author = [].concat(metadata.author ?? [])[0]
    return {
        title: plainText(metadata.title),
        author: plainText(author?.name ?? author),
        format: format?.id ?? null,
        capabilities: format ? { ...format.capabilities } : null,
        // For a format of fixed pages, the width over the height of its first page, which the app
        // sizes the book by. Null for flowing text.
        pageAspect: finite(rules?.pageAspect, NaN) > 0 ? rules.pageAspect : null,
    }
}
const bookInfo = () => infoOf(book, format, reading)
// Whether the book has any text to search or highlight: false for a format that can be without and
// is (a PDF of scanned pages, by its `hasText`), null when that couldn't be told. It may read pages'
// text, so the app asks once the book is laid out, apart from bookInfo().
const hasText = async () => reading ? await (reading.hasText?.() ?? true) : null

// The cover as base64, or null for a book that has none or whose cover can't be read.
const coverOf = async book => {
    const blob = await book?.getCover?.().catch(() => null)
    if (!blob) return null
    const url = await new Promise((resolve, reject) => {
        const reader = new FileReader()
        reader.onload = () => resolve(reader.result)
        reader.onerror = () => reject(reader.error)
        reader.readAsDataURL(blob)
    })
    return url.slice(url.indexOf(',') + 1)
}
const coverBase64 = () => enqueue(() => coverOf(book))

// What the library needs of a book, through its format adapter alone, with no view and no pages laid
// out: its details, as bookInfo() gives them, and its cover, as cover() does. An import of a format
// whose renderer isn't built yet (fixed layout, until Phase 3 of the PDF plan) reads it this way.
const details = async url => {
    const { format: found, file } = await openBookFile(url)
    const rules = await found.open(file)
    const opened = rules.book
    try {
        return { ...infoOf(opened, found, rules), cover: await coverOf(opened) }
    } finally {
        opened.destroy?.()
    }
}

globalThis.readmeBridge = {
    open,
    details,
    bookInfo,
    hasText,
    cover: coverBase64,
    currentDocument,
    location,
    // Where the reader is, which a layout change goes back to. See `place`.
    place: () => place,
    settled,
    next: () => navigate(() => view.next()),
    previous: () => navigate(() => view.prev()),
    goToCFI: cfi => navigate(() => view.goTo(cfi), cfi, { jump: true }),
    goToFraction: fraction => navigate(() => view.goToFraction(fraction), undefined, { jump: true }),
    // Whether the link led anywhere in the book, and where the book went, or null if it was already
    // there. foliate's goTo answers nothing for a link it can't follow.
    goToHref: async href => {
        let resolved = false
        const location = await navigate(async () => { resolved = !!(await view.goTo(href)) }, undefined, { jump: true })
        return { resolved, location }
    },
    spotAt: (x, y) => spotAt(x, y),
    goToPage: page => navigate(() => goToPage(page), undefined, { jump: true }),
    // Every page's printed label, in order, for Go to Page, or null for a book whose pages have none.
    pageLabels: () => reading?.pageLabels?.() ?? null,
    goToStart: () => navigate(() => goToEdge(false), undefined, { jump: true }),
    goToEnd: () => navigate(() => goToEdge(true), undefined, { jump: true }),
    toc: tocEntries,
    // Replaces what's drawn with `cfis`, each in its shade in `colors`, by CFI.
    setHighlights: async (cfis, colors, texts) => {
        await textDrawn()
        const removed = [...highlights].filter(cfi => !cfis.includes(cfi))
        highlights.clear()
        highlightColors.clear()
        highlightTexts.clear()
        for (const cfi of cfis) {
            highlights.add(cfi)
            if (typeof colors?.[cfi] === 'string') highlightColors.set(cfi, colors[cfi])
            if (typeof texts?.[cfi] === 'string') highlightTexts.set(cfi, texts[cfi])
        }
        if (highlights.has(flashing)) stopFlashing(flashing)
        // The old ones are redrawn too, for their new shades.
        for (const cfi of removed) await view.deleteAnnotation({ value: cfi }).catch(error => console.warn(error))
        for (const cfi of cfis) await drawHighlight(cfi).catch(error => console.warn(error))
    },
    // Sets the reading marker at the start of `cfi`, or takes it away with null, and answers with the
    // point kept and whether the spread on show now holds it. That's the app's to note, so it isn't
    // told again as a move.
    setMarker: cfi => {
        marker = cfi ? collapse(cfi) : null
        const current = location()
        if (current) {
            lastPostedCFI = current.cfi
            lastPostedKey = postKey(current)
        }
        return { cfi: marker, isMarked: current?.isMarked ?? false }
    },
    // `text` is the words it was made on. One drawn already is drawn again in `color`.
    addHighlight: async (cfi, text, color) => {
        await textDrawn()
        stopFlashing(cfi)
        highlights.add(cfi)
        if (typeof color === 'string') highlightColors.set(cfi, color)
        if (typeof text === 'string') highlightTexts.set(cfi, text)
        await drawHighlight(cfi)
    },
    removeHighlight: async cfi => {
        highlights.delete(cfi)
        highlightColors.delete(cfi)
        highlightTexts.delete(cfi)
        await view.deleteAnnotation({ value: cfi })
    },
    clearSelection: () => view.deselect(),
    search,
    flash,
    // The search match glowing now, for tests.
    flashing: () => flashing,
    // How the glow was drawn: its colour and the opacities it goes through. For tests.
    flashDrawn: () => flashing && flashGroup?.isConnected ? {
        fill: flashGroup.getAttribute('fill'),
        opacities: flashGroup.getAnimations()[0]?.effect.getKeyframes().map(k => Number(k.opacity)) ?? [],
    } : null,
    // The page number as drawn, for tests.
    pageLabel: () => {
        const cell = pageNumberCell()
        return cell ? { text: cell.textContent, color: getComputedStyle(cell).color } : null
    },
    applyStyles: (css, columns, width, theme) =>
        enqueue(() => holdingPlace(() => setLayout(css, columns, width, theme))),
    // Zooms a book of fixed pages, for `capabilities.zoom`: 'in' or 'out' a step, 'fit-page',
    // 'fit-width' or a multiple of fit page (renderers/fixed.js). Answers how many times fit page the
    // pages are and whether they're bigger than the view, so the app lets it pan and turns without
    // the curl. Flowing text doesn't zoom, and stays at fit.
    setZoom: value => enqueue(async () => await renderer?.setZoom?.(value) ?? { factor: 1, pans: false }),
    // A zoomed spread's fold and the part of the view its pages cover, for the turn (renderers/fixed.js).
    spreadOnShow: () => renderer?.spreadOnShow?.() ?? null,
    // Not `spotAt`, which says what's under a click.
    pageSpotAt: (x, y) => renderer?.pageSpotAt?.(x, y) ?? null,
    showPageSpot: (spotX, spotY, x, y) => renderer?.showPageSpot?.(spotX, spotY, x, y),
    // Called when Swift resizes the view. The page learns its new size a little later.
    resized: async width => {
        for (let i = 0; i < 20 && Math.abs(innerWidth - width) >= 1; i++)
            await new Promise(resolve => setTimeout(resolve, 25))
        scheduleRelayout()
    },
}

postToApp({ type: 'ready', load: new URLSearchParams(globalThis.location.search).get('load') })
