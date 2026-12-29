import { bookOf, serve, updateBook } from './books.js'
import { look, saveLook, showTheme, readingCSS, columnsFor, columnWidth, SIZES } from './look.js'

// Set before the bridge loads, which looks for it then.
globalThis.readmeTouchHost = { postMessage: json => hear(JSON.parse(json)) }
await import('../Readme/Web/bridge.js')

const $ = id => document.getElementById(id)
const bridge = globalThis.readmeBridge
const id = new URLSearchParams(location.search).get('book')
const EDGE_SHARE = 0.28
const TURN_SHARE = 0.2
// Pixels a millisecond, past which a short swipe still turns the page.
const FLICK_SPEED = 0.35
const TURN_MS = 160
const isStill = matchMedia('(prefers-reduced-motion: reduce)')

let place = null
let pageAspect = null
let isPDF = false
let isOpen = false
let columns = 1
let zoom = 1
let turning = false

const element = () => document.querySelector('foliate-view')
const setBars = shown => document.body.classList.toggle('immersed', !shown)
showTheme()

// MARK: What the page says

// Hoisted, as the bridge says it's ready while it loads.
function hear(message) {
    if (message.type === 'relocate') showPlace(message.location)
    else if (message.type === 'tap') tapped(message)
    else if (message.type === 'drag') dragged(message.dx)
    else if (message.type === 'drag-end') lifted(message.dx, message.ms)
    else if (message.type === 'drag-cancel') lifted(0, 1)
}

const showPlace = location => {
    if (!location) return
    place = location
    $('page').textContent = `${location.page} of ${location.pageCount}`
    // A long page number shouldn't pull the slider out from under the finger.
    if (document.activeElement !== $('scrub')) $('scrub').value = location.isAtEnd ? 1 : location.fraction
    updateBook(id, {
        cfi: location.cfi, fraction: location.fraction, finished: location.isAtEnd, opened: Date.now(),
    }).catch(error => console.warn('The place could not be saved', error))
}

const tapped = ({ x, spot }) => {
    if (spot === 'own') return
    if (!document.body.classList.contains('immersed')) return setBars(false)
    const share = x / innerWidth
    if (share < EDGE_SHARE) turn(-1)
    else if (share > 1 - EDGE_SHARE) turn(1)
    else setBars(true)
}

// MARK: Turning

// 1 when the next page is to the right, -1 in a book read from right to left.
const direction = () => element()?.book?.dir === 'rtl' ? -1 : 1
const canTurn = side => isOpen && place && !(side * direction() > 0 ? place.isAtEnd : place.isAtStart)
const slide = async (from, to, options) => {
    const view = element()
    if (!isStill.matches) await view.animate([from, to], { duration: TURN_MS, easing: 'ease-out', ...options }).finished
}
const at = (x, opacity = 1) => ({ transform: `translateX(${x}px)`, opacity })

// Turns to the page on `side`, 1 for the right, from wherever the finger has moved this one.
const turn = async (side, dx = 0) => {
    if (turning) return
    if (!canTurn(side)) return settleBack(dx)
    turning = true
    const view = element()
    try {
        await slide(at(dx), at(-side * innerWidth / 3, 0), { duration: TURN_MS * (dx ? 1 : 0.6) })
        view.style.opacity = 0
        view.style.transform = ''
        // Shown as soon as the book has moved, which is before the bridge has let its layout settle.
        const moved = new Promise(resolve => view.addEventListener('relocate', resolve, { once: true }))
        const landed = side * direction() > 0 ? bridge.next() : bridge.previous()
        await Promise.race([moved, landed])
        view.style.opacity = ''
        await slide(at(side * 24, 0), at(0))
        await landed
    } catch (error) {
        console.warn(error)
    } finally {
        view.style.opacity = view.style.transform = ''
        turning = false
    }
}

const settleBack = async dx => {
    if (!dx) return
    element().style.transform = ''
    await slide(at(dx), at(0))
}

const dragged = dx => {
    if (turning || !isOpen) return
    // At either end of the book the page gives a little and goes no further.
    element().style.transform = `translateX(${canTurn(-Math.sign(dx)) ? dx : dx / 4}px)`
}

const lifted = (dx, ms) => {
    if (turning || !isOpen) return
    const isFlick = Math.abs(dx) / Math.max(1, ms) > FLICK_SPEED
    if (Math.abs(dx) > innerWidth * TURN_SHARE || isFlick) turn(-Math.sign(dx), canTurn(-Math.sign(dx)) ? dx : dx / 4)
    else settleBack(dx)
}

addEventListener('keydown', event => {
    if (document.querySelector('dialog[open]') || event.target === $('scrub')) return
    if (event.key === 'ArrowRight') turn(1)
    if (event.key === 'ArrowLeft') turn(-1)
})

// MARK: The bars

const openSheet = sheet => { sheet.showModal(); setBars(false) }
for (const sheet of document.querySelectorAll('dialog'))
    sheet.onclick = event => { if (event.target === sheet) sheet.close() }

$('scrub').onchange = async () => {
    await bridge.goToFraction(Number($('scrub').value)).catch(error => console.warn(error))
    $('scrub').blur()
}

$('show-contents').onclick = async () => {
    const list = $('contents').querySelector('nav')
    openSheet($('contents'))
    if (list.childElementCount) return
    const entries = await bridge.toc().catch(() => [])
    if (!entries.length) list.textContent = 'This book has no contents list.'
    list.replaceChildren(...entries.length ? entries.map(entry => {
        const button = document.createElement('button')
        button.textContent = entry.title || 'Untitled'
        button.style.paddingLeft = `${4 + entry.level * 18}px`
        button.disabled = entry.fraction === null
        button.onclick = () => {
            $('contents').close()
            bridge.goToHref(entry.href).catch(error => console.warn(error))
        }
        return button
    }) : [list.firstChild])
}

$('show-look').onclick = () => { showLook(); openSheet($('look')) }
const showLook = () => {
    // A PDF's pages can't take another text size, so there the buttons zoom.
    $('size').textContent = isPDF ? `Zoom ${Math.round(zoom * 100)}%` : `Text ${look.size}`
    $('smaller').disabled = isPDF ? zoom <= 1 : look.size <= SIZES.min
    $('bigger').disabled = isPDF ? zoom >= 4 : look.size >= SIZES.max
    for (const button of $('themes').children)
        button.setAttribute('aria-pressed', String(button.dataset.theme === look.theme))
}
const resize = async way => {
    if (isPDF) zoom = (await bridge.setZoom(way > 0 ? 'in' : 'out')).factor
    else {
        look.size = Math.min(SIZES.max, Math.max(SIZES.min, look.size + way * SIZES.step))
        saveLook()
        layOut()
    }
    showLook()
}
$('smaller').onclick = () => resize(-1)
$('bigger').onclick = () => resize(1)
$('themes').onclick = event => {
    const { theme } = event.target.dataset
    if (!theme) return
    look.theme = theme
    saveLook()
    showTheme()
    showLook()
    layOut()
}

// MARK: Layout

const wantedColumns = () => {
    const { width, height } = (element() ?? document.body).getBoundingClientRect()
    return columnsFor(width, height, pageAspect)
}
const layOut = async () => {
    if (!isOpen) return
    columns = wantedColumns()
    await bridge.applyStyles(await readingCSS(), columns, columnWidth(), look.theme).catch(error => console.warn(error))
}
let resizeTimer
addEventListener('resize', () => {
    clearTimeout(resizeTimer)
    resizeTimer = setTimeout(() => { if (wantedColumns() !== columns) layOut() }, 200)
})

// MARK: Opening

const openBook = async () => {
    const book = await bookOf(id)
    if (!book) throw new Error('This book isn\'t on the shelf')
    $('title').textContent = document.title = book.title
    isPDF = book.format === 'pdf'
    pageAspect = book.pageAspect ?? null
    columns = wantedColumns()
    showPlace(await bridge.open(await serve(id), book.cfi ?? null, await readingCSS(), columns, columnWidth(), look.theme))
    isOpen = true
    $('message').hidden = true
    setBars(false)
}
openBook().catch(error => {
    console.warn(error)
    element()?.remove()
    $('message').textContent = `This book couldn't be opened.\n${error.message}`
})
