// The reading page: one open book (pager.js), and everything the reader can do with it.
import { bookOf, updateBook } from './books.js'
import { look, saveLook, THEMES, FONTS, SIZES, HIGHLIGHTS, FLASH, shade, dark, resolvedTheme, readingCSS, columnWidth, bookFrame } from './look.js'
import { Pager } from './pager.js'
import { drawIcons, icon } from './icons.js'
import { $, make, say, setUpDialogs, isMac } from './ui.js'
import { showQuote } from './quote.js'

const id = new URLSearchParams(location.search).get('book')
const TURN_SHARE = 0.2
// Pixels a millisecond, past which a short swipe still turns the page.
const FLICK_SPEED = 0.35
const AWAKE_MS = 2500
const SEARCH_LIMIT = 500

let book = null
let pager = null
let frame = null
let zoom = 1
let previousPlace = null

drawIcons(document)
setUpDialogs()

// MARK: The look

const showTheme = () => {
    const theme = resolvedTheme()
    document.documentElement.dataset.theme = theme
    document.querySelector('meta[name="theme-color"]').content = frame && !frame.isPhone ? THEMES[theme].desk : THEMES[theme].page
}
showTheme()

const insets = () => {
    const style = getComputedStyle($('desk'))
    const of = side => parseFloat(style.getPropertyValue(`padding-${side}`)) || 0
    return { top: of('top'), bottom: of('bottom'), left: of('left'), right: of('right') }
}
// Puts the book on the desk. Answers whether its number of pages across has changed.
const placeStage = () => {
    const before = frame
    frame = bookFrame(innerWidth, innerHeight, insets(), {
        pageAspect: book?.format === 'pdf' ? book.pageAspect ?? 0.707 : null, isZoomed: zoom > 1.001,
        isFullscreen: !!document.fullscreenElement,
    })
    for (const [name, value] of [['left', frame.x], ['top', frame.y], ['width', frame.width], ['height', frame.height]])
        $('stage').style[name] = `${value}px`
    document.body.classList.toggle('phone', frame.isPhone)
    $('stage').classList.toggle('spread', frame.columns === 2 && zoom <= 1.001)
    if (pager) pager.columns = frame.columns
    showTheme()
    return before?.columns !== frame.columns
}
const style = async () => ({ css: await readingCSS(), columns: frame.columns, width: columnWidth(), theme: resolvedTheme() })

let relaying = Promise.resolve()
const layOut = () => {
    placeStage()
    showLook()
    relaying = relaying.then(() => pager.relayout()).then(() => pager.redecorate()).catch(error => console.warn(error))
    return relaying
}
let resizeTimer
addEventListener('resize', () => {
    if (!pager) return
    // The pages lay themselves out for their new size, and the neighbours follow (`hear`, `sync`).
    clearTimeout(resizeTimer)
    resizeTimer = setTimeout(layOut, 150)
})
dark.addEventListener('change', () => { if (look.theme === 'auto' && pager) layOut() })

const press = (group, value) => {
    for (const button of $(group).children)
        if (button.dataset.value) button.setAttribute('aria-pressed', String(button.dataset.value === value))
}
const isPDF = () => book?.format === 'pdf'
const showLook = () => {
    press('themes', look.theme)
    press('flows', look.flow)
    press('fonts', look.font)
    press('lines', look.line)
    for (const group of ['fonts', 'lines']) $(group).hidden = isPDF()
    $('fits').hidden = !isPDF() || look.flow === 'scroll'
    // A PDF's pages can't take another text size, so there the buttons zoom.
    $('size').textContent = isPDF() ? `Zoom ${Math.round(zoom * 100)}%` : `Text ${look.size}`
    $('smaller').disabled = isPDF() ? zoom <= 1.001 : look.size <= SIZES.min
    $('bigger').disabled = isPDF() ? zoom >= 3.999 : look.size >= SIZES.max
}
$('fonts').append(...Object.entries(FONTS).map(([font, { name }]) => {
    const button = make('button', {}, name)
    button.dataset.value = font
    return button
}))
for (const [group, key] of [['themes', 'theme'], ['fonts', 'font'], ['lines', 'line']])
    $(group).onclick = event => {
        const { value } = event.target.dataset
        if (!value || look[key] === value) return
        look[key] = value
        saveLook()
        layOut()
    }
$('flows').onclick = async event => {
    const { value } = event.target.dataset
    if (!value || look.flow === value) return
    look.chosenFlow = value
    saveLook()
    zoom = 1
    showLook()
    const cfi = pager.location?.cfi
    pager.close()
    await openPager(cfi)
}

const setZoom = async value => {
    if (!isPDF()) return
    const answer = await pager.jump(bridge => bridge.setZoom(value))
    zoom = answer.factor
    const wasZoomed = pager.isZoomed
    pager.isZoomed = zoom > 1.001 && look.flow === 'pages'
    placeStage()
    showLook()
    if (wasZoomed !== pager.isZoomed) pager.sync()
}
const resize = way => {
    if (isPDF()) return setZoom(way > 0 ? 'in' : 'out')
    const size = Math.min(SIZES.max, Math.max(SIZES.min, look.size + way * SIZES.step))
    if (size === look.size) return
    look.size = size
    saveLook()
    layOut()
}
$('smaller').onclick = () => resize(-1)
$('bigger').onclick = () => resize(1)
$('fit-page').onclick = () => setZoom('fit-page')
$('fit-width').onclick = () => setZoom('fit-width')

// MARK: The bars

let sleepTimer
const areBarsShown = () => !document.body.classList.contains('immersed')
const setBars = shown => {
    clearTimeout(sleepTimer)
    document.body.classList.toggle('immersed', !shown)
}
// A mouse moving wakes the bars, and they go when it rests.
const wake = () => {
    if (!areBarsShown()) setBars(true)
    clearTimeout(sleepTimer)
    sleepTimer = setTimeout(() => {
        if (document.querySelector('.bar:hover, .bar :focus-visible, dialog[open]')) wake()
        else setBars(false)
    }, AWAKE_MS)
}
document.addEventListener('pointermove', event => { if (event.pointerType === 'mouse') wake() })

const openSheet = sheet => { hideMarks(); sheet.showModal(); setBars(false) }
$('show-look').onclick = () => { showLook(); openSheet($('look')) }

const canFill = !!document.documentElement.requestFullscreen
$('fullscreen').hidden = !canFill
const toggleFullscreen = () => {
    if (!canFill) return
    if (document.fullscreenElement) document.exitFullscreen()
    else document.documentElement.requestFullscreen().catch(error => console.warn(error))
}
$('fullscreen').onclick = toggleFullscreen

// MARK: The place

const timeLeft = minutes => {
    if (!(minutes > 0)) return ''
    if (minutes < 1) return 'Under a minute left in chapter'
    const whole = Math.round(minutes), hours = Math.floor(whole / 60), rest = whole % 60
    return `${hours ? `${hours} hr${rest ? ` ${rest} min` : ''}` : `${whole} min`} left in chapter`
}
// Turning across 95%, or onto the last page, finishes a book; jumping there doesn't (FinishRule.swift).
const finishes = (from, to) => !!from && !from.isAtEnd && (to.isAtEnd || (from.fraction < 0.95 && to.fraction >= 0.95))

const showPlace = (place, byTurning) => {
    if (!place) return
    hideMarks()
    // A PDF's own numbering, such as “iv”, goes with where that page really is.
    const label = place.pageLabel
    $('page').textContent = `${label && label !== String(place.page) ? `${label} · ` : ''}${place.page} of ${place.pageCount}`
    if (document.activeElement !== $('scrub')) $('scrub').value = place.isAtEnd ? 1 : place.fraction
    $('left-in-chapter').textContent = timeLeft(place.chapterMinutesLeft)
    $('mark').setAttribute('aria-pressed', String(place.isMarked))
    $('mark').title = place.isMarked ? 'Remove the marker' : 'Mark this page'
    const changes = {
        cfi: place.cfi, fraction: place.fraction, isAtEnd: place.isAtEnd, isAtStart: place.isAtStart, opened: Date.now(),
        chapterTitle: place.chapterTitle, chapterMinutesLeft: place.chapterMinutesLeft, page: place.page, pageCount: place.pageCount,
    }
    if ((byTurning || look.flow === 'scroll') && !book.finishedAt && finishes(previousPlace, place)) changes.finishedAt = Date.now()
    previousPlace = place
    save(changes)
}
const save = changes => {
    Object.assign(book, changes)
    return updateBook(id, changes).catch(error => {
        console.warn('Not saved', error)
        say('Your place couldn\'t be saved. The device may be out of space.')
    })
}

$('scrub').oninput = () => {
    const { pageCount } = pager.location ?? {}
    if (pageCount) $('page').textContent = `${Math.max(1, Math.min(pageCount, Math.floor($('scrub').value * pageCount) + 1))} of ${pageCount}`
}
$('scrub').onchange = async () => {
    const fraction = Number($('scrub').value)
    $('scrub').blur()
    await pager.jump(bridge => fraction >= 1 ? bridge.goToEnd() : bridge.goToFraction(fraction))
}

const goToMarker = () => {
    if (book.marker) pager.jump(bridge => bridge.goToCFI(book.marker.cfi))
    else say('No page is marked yet')
}
const toggleMarker = async () => {
    const place = pager.location
    if (!place) return
    // Pressed on another page it moves the marker there.
    const marker = place.isMarked ? null : {
        cfi: place.cfi, fraction: place.fraction, page: place.page, chapterTitle: place.chapterTitle ?? undefined, created: now(),
    }
    await save({ marker })
    const answer = await pager.now.run(() => pager.now.bridge.setMarker(marker?.cfi ?? null))
    $('mark').setAttribute('aria-pressed', String(answer.isMarked))
    pager.redecorate()
    say(marker ? 'Page marked' : 'Marker removed', 2)
}
$('mark').onclick = toggleMarker

const openGo = () => {
    const { page, pageLabel, pageCount } = pager.location
    $('number').value = ''
    $('number').placeholder = `Page ${pageLabel ?? page} of ${pageCount}`
    $('number').inputMode = pageLabel ? 'text' : 'numeric'
    openSheet($('go'))
}
$('page').onclick = openGo
$('go').querySelector('.close').onclick = () => $('go').close()
$('go').onclose = async () => {
    const typed = $('number').value.trim()
    if ($('go').returnValue !== 'go' || !typed) return
    $('go').returnValue = ''
    const labels = await pager.now.bridge.pageLabels() ?? []
    const labelled = labels.findIndex(label => label.toLowerCase() === typed.toLowerCase())
    const page = labelled >= 0 ? labelled + 1 : /^\d+$/.test(typed) ? Number(typed) : null
    if (!page) return say(`There's no page “${typed}”`)
    pager.jump(bridge => bridge.goToPage(Math.min(pager.location.pageCount, Math.max(1, page))))
}

// MARK: Contents

$('show-contents').onclick = async () => {
    const list = $('contents').querySelector('.list')
    openSheet($('contents'))
    book.entries ??= await pager.now.bridge.toc().catch(() => [])
    const { fraction } = pager.location
    const current = book.entries.findLastIndex(entry => entry.fraction !== null && entry.fraction <= fraction + 1e-9)
    list.replaceChildren(...book.entries.map((entry, index) => {
        const button = make('button', {
            className: index < current ? 'read' : index === current ? 'current' : '', disabled: entry.fraction === null,
            onclick: () => {
                $('contents').close()
                pager.jump(bridge => bridge.goToHref(entry.href))
            },
        }, entry.title || 'Untitled')
        button.style.paddingInlineStart = `${8 + entry.level * 18}px`
        if (index === current) button.setAttribute('aria-current', 'true')
        return button
    }))
    if (!book.entries.length) list.textContent = 'This book has no contents list.'
    list.querySelector('.current')?.scrollIntoView({ block: 'center' })
}

// MARK: Highlights

const now = () => new Date(Math.floor(Date.now() / 1000) * 1000).toISOString().replace('.000Z', 'Z')
const inOrder = highlights => highlights.toSorted((a, b) => a.fraction - b.fraction || a.created.localeCompare(b.created))
const decorate = async copy => {
    const marks = book.highlights ?? []
    await copy.bridge.setHighlights(marks.map(mark => mark.cfi),
        Object.fromEntries(marks.map(mark => [mark.cfi, shade(mark.color)])),
        Object.fromEntries(marks.map(mark => [mark.cfi, mark.text])))
    copy.bridge.setMarker(book.marker?.cfi ?? null)
}
const saveHighlights = async highlights => {
    await save({ highlights: inOrder(highlights) })
    pager.redecorate()
}

let marking = null
const hideMarks = () => {
    marking = null
    $('marks').hidden = true
}
// The bar over selected words, or over a highlight that was tapped (`marked`).
const showMarks = ({ cfi, text, rect, fraction, label }) => {
    const marked = (book.highlights ?? []).find(mark => mark.cfi === cfi) ?? null
    marking = { cfi, text: text ?? marked?.text ?? '', fraction, label, marked }
    const dots = Object.keys(HIGHLIGHTS).map((color, index) => {
        const dot = make('button', { className: 'dot', title: `${color[0].toUpperCase()}${color.slice(1)} (${index + 1})`, onclick: () => mark(color) })
        dot.style.setProperty('--dot', shade(color))
        dot.setAttribute('aria-label', `Highlight in ${color}`)
        dot.setAttribute('aria-pressed', String((marked?.color ?? (marked ? 'yellow' : null)) === color))
        return dot
    })
    const words = marking.text
    $('marks').replaceChildren(...dots,
        make('button', { onclick: () => { hideMarks(); quote(words, marked?.color ?? null) } }, 'Quote'),
        marked ? make('button', { onclick: () => { hideMarks(); saveHighlights(book.highlights.filter(mark => mark !== marked)) } }, 'Remove')
            : make('button', { onclick: () => copyWords(words) }, 'Copy'))
    $('marks').hidden = false
    const box = $('marks').getBoundingClientRect(), stage = $('stage').getBoundingClientRect()
    const isTouch = matchMedia('(pointer: coarse)').matches
    const top = stage.top + rect.y, bottom = top + rect.height
    // Clear of the phone's own menu, which sits right over the words, and of its handles.
    const above = top - box.height - (isTouch ? 64 : 10)
    const below = bottom + (isTouch ? 36 : 10)
    const y = !isTouch && above >= 8 ? above : below + box.height < innerHeight - 12 ? below : Math.max(8, above)
    $('marks').style.top = `${y}px`
    $('marks').style.left = `${Math.max(8, Math.min(innerWidth - box.width - 8, stage.left + rect.x + rect.width / 2 - box.width / 2))}px`
}
const mark = color => {
    if (!marking) return
    const { cfi, text, fraction, label, marked } = marking
    hideMarks()
    if (marked) {
        // Its own colour again takes nothing away: there's Remove for that.
        saveHighlights(book.highlights.map(other => other === marked ? { ...marked, color } : other))
    } else {
        pager.now.bridge.clearSelection()
        saveHighlights([...book.highlights ?? [], {
            id: crypto.randomUUID().toUpperCase(), cfi, text, chapterTitle: label ?? undefined, fraction, created: now(), color,
        }])
    }
}
const copyWords = async words => {
    hideMarks()
    pager.now.bridge.clearSelection()
    await navigator.clipboard.writeText(words).then(() => say('Copied', 2), () => say('Couldn\'t copy'))
}
const quote = (text, color) => {
    pager.now.bridge.clearSelection()
    showQuote({ text, title: book.title, author: book.author, color }, resolvedTheme(), look.font).catch(error => console.warn(error))
}

let shownColor = null
const showHighlights = () => {
    const all = inOrder(book.highlights ?? [])
    const used = Object.keys(HIGHLIGHTS).filter(color => all.some(mark => (mark.color ?? 'yellow') === color))
    if (used.length < 2 || !used.includes(shownColor)) shownColor = null
    $('colors').replaceChildren(...used.length < 2 ? [] : [null, ...used].map(color => {
        const button = make('button', { className: color ? 'dot' : '', onclick: () => { shownColor = color; showHighlights() } }, color ? '' : 'All')
        if (color) button.style.setProperty('--dot', shade(color))
        button.setAttribute('aria-label', color ? `Only ${color}` : 'All colours')
        button.setAttribute('aria-pressed', String(shownColor === color))
        return button
    }))
    const list = $('highlights').querySelector('.list')
    const shown = all.filter(mark => !shownColor || (mark.color ?? 'yellow') === shownColor)
    list.replaceChildren(...shown.map(mark => {
        const go = make('button', {
            className: 'passage', onclick: () => {
                $('highlights').close()
                pager.jump(bridge => bridge.goToCFI(mark.cfi))
            },
        }, make('span', {}, mark.text), mark.chapterTitle ? make('small', {}, mark.chapterTitle) : null)
        go.style.setProperty('--dot', shade(mark.color))
        const remove = make('button', {
            className: 'remove', title: 'Remove', onclick: async () => {
                await saveHighlights(book.highlights.filter(other => other.id !== mark.id))
                showHighlights()
            },
        }, icon('close'))
        remove.setAttribute('aria-label', 'Remove this highlight')
        return make('div', { className: 'entry' }, go, remove)
    }))
    if (!all.length) list.textContent = 'No highlights yet. Select text to highlight it.'
}
$('show-highlights').onclick = () => { showHighlights(); openSheet($('highlights')) }

// MARK: Search

let searching = 0
let found = []
let picked = -1
const pick = index => {
    const rows = $('search').querySelectorAll('.list button')
    rows[picked]?.removeAttribute('aria-current')
    picked = Math.max(0, Math.min(rows.length - 1, index))
    rows[picked]?.setAttribute('aria-current', 'true')
    rows[picked]?.scrollIntoView({ block: 'nearest' })
}
const goToMatch = async index => {
    const match = found[index]
    if (!match) return
    $('search').close()
    await pager.jump(async bridge => {
        await bridge.goToCFI(match.cfi)
        await bridge.flash(match.cfi, FLASH[resolvedTheme()])
    })
}
const find = async () => {
    const query = $('query').value.trim()
    const turn = ++searching
    const list = $('search').querySelector('.list')
    if (!query) {
        found = []
        list.replaceChildren()
        $('count').textContent = ''
        return
    }
    $('count').textContent = 'Searching…'
    const answer = await pager.now.bridge.search(query, SEARCH_LIMIT).catch(error => { console.warn(error); return { matches: [] } })
    if (turn !== searching || answer.isCancelled) return
    found = answer.matches
    picked = -1
    list.replaceChildren(...found.map((match, index) => make('button', { onclick: () => goToMatch(index) },
        make('span', {}, match.pre, make('mark', {}, match.match), match.post),
        make('small', {}, [`Page ${match.pageLabel ?? match.page}`, match.chapter].filter(Boolean).join(' · ')))))
    if (found.length) {
        $('count').textContent = answer.isCapped ? `First ${found.length} matches` : found.length === 1 ? '1 match' : `${found.length} matches`
        pick(0)
    } else $('count').textContent = await pager.now.bridge.hasText() === false
        ? 'These pages are pictures of text, so there\'s nothing to search.' : 'No matches'
}
let findTimer
$('query').oninput = () => { clearTimeout(findTimer); findTimer = setTimeout(find, 300) }
$('find').onsubmit = event => {
    event.preventDefault()
    if (found.length) goToMatch(picked)
    else find()
}
$('query').onkeydown = event => {
    if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return
    event.preventDefault()
    pick(picked + (event.key === 'ArrowDown' ? 1 : -1))
}
const openSearch = () => { openSheet($('search')); $('query').focus(); $('query').select() }
$('show-search').onclick = openSearch

// MARK: What the book's page says

const isForward = side => side * (pager.now.frame.isRightToLeft() ? -1 : 1) > 0
const turnTo = side => { hideMarks(); return pager.turn(isForward(side)) }

let dragging = null
const dragged = ({ dx, y }) => {
    if (!dragging) {
        if (pager.turning || !dx) return
        const forward = isForward(-Math.sign(dx))
        hideMarks()
        dragging = { side: -Math.sign(dx), turn: pager.begin(forward, y < frame.height / 3) }
        setBars(false)
    }
    // The page's corner keeps up with the finger, give or take, all the way over.
    const reach = frame.columns === 2 ? frame.width : frame.width * 1.5
    if (dragging.turn) pager.drag(dragging.turn, -dx * dragging.side / reach)
}
const lifted = ({ dx, ms }) => {
    if (!dragging) return
    const { side, turn } = dragging
    dragging = null
    if (!turn) return
    const way = -dx * side
    const speed = way / Math.max(1, ms)
    pager.release(turn, way > 0 && (way > frame.width * TURN_SHARE || speed > FLICK_SPEED))
}

let clickTimer
const tapped = ({ x, spot, isTouch, count = 1 }) => {
    clearTimeout(clickTimer)
    if (!$('marks').hidden && spot !== 'own') return hideMarks()
    if (spot === 'own') return
    if (look.flow === 'scroll') { if (isTouch) setBars(!areBarsShown()); return }
    const share = (x + frame.x) / innerWidth
    const inPage = x / frame.width
    const side = isTouch ? share < 0.28 ? -1 : share > 0.72 ? 1 : 0 : inPage < 0.14 ? -1 : inPage > 0.86 ? 1 : 0
    if (isTouch) {
        if (areBarsShown()) setBars(false)
        else if (side) turnTo(side)
        else setBars(true)
    } else if (side && count === 1) {
        // A double click on words selects them, so a single one waits to see.
        if (spot === 'text') clickTimer = setTimeout(() => turnTo(side), 280)
        else turnTo(side)
    }
}

let wheeled = 0
let wheelLocked = false
let wheelTimer
const wheel = ({ deltaX, deltaY, ctrl }) => {
    clearTimeout(wheelTimer)
    wheelTimer = setTimeout(() => { wheeled = 0; wheelLocked = false }, 180)
    if (wheelLocked) return
    const isAcross = Math.abs(deltaX) > Math.abs(deltaY)
    wheeled += isAcross ? deltaX : deltaY
    if (Math.abs(wheeled) < 40) return
    // One push of a wheel or a trackpad is one page, however long it coasts.
    wheelLocked = true
    if (ctrl) return void resize(wheeled < 0 ? 1 : -1)
    if (isAcross) turnTo(Math.sign(wheeled))
    else pager.turn(wheeled > 0)
}

globalThis.readmeApp = {
    frameReady: window => pager?.copyOf(window)?.isReady(),
    takesKey: event => takesKey(event),
    hear: (window, message) => {
        if (!pager?.location || pager.now.window !== window) return
        switch (message.type) {
            case 'relocate': if (!pager.turning) pager.heard(message.location); break
            case 'tap': tapped(message); break
            case 'drag': dragged(message); break
            case 'drag-end': lifted(message); break
            case 'drag-cancel': lifted({ dx: 0, ms: 1 }); break
            case 'pinch':
                if (isPDF()) setZoom(Math.min(4, Math.max(1, zoom * message.scale)))
                else if (Math.abs(message.scale - 1) > 0.12) resize(message.scale > 1 ? 1 : -1)
                break
            case 'wheel': wheel(message); break
            case 'pointer': wake(); break
            case 'selection': message.cfi ? showMarks(message) : hideMarks(); break
            case 'highlight': showMarks(message); break
            case 'highlight-moved': {
                const all = book.highlights ?? []
                const kept = all.some(mark => mark.cfi === message.to) ? all.filter(mark => mark.cfi !== message.cfi)
                    : all.map(mark => mark.cfi === message.cfi ? { ...mark, cfi: message.to } : mark)
                save({ highlights: kept })
            }
        }
    },
}
// The desk either side of the book turns its pages too.
$('desk').onclick = event => {
    if (event.target !== $('desk') || !pager?.location) return
    if (look.flow === 'scroll') return setBars(!areBarsShown())
    turnTo(event.clientX < innerWidth / 2 ? -1 : 1)
}
$('desk').addEventListener('wheel', event => {
    if (!pager?.location) return
    event.preventDefault()
    if (look.flow === 'scroll') return pager.now.frame.scrollBy(event.deltaY)
    wheel({ deltaX: event.deltaX, deltaY: event.deltaY, ctrl: event.ctrlKey })
}, { passive: false })

// And so do swipes that start on it.
let deskTouch = null
$('desk').addEventListener('touchstart', event => {
    const [touch] = event.touches
    deskTouch = event.touches.length === 1 && event.target === $('desk') && pager?.location
        ? { x: touch.clientX, y: touch.clientY, lastY: touch.clientY, at: event.timeStamp } : null
}, { passive: true })
$('desk').addEventListener('touchmove', event => {
    if (!deskTouch) return
    event.preventDefault()
    const [{ clientX, clientY }] = event.touches
    if (look.flow === 'scroll') pager.now.frame.scrollBy(deskTouch.lastY - clientY)
    else if (dragging || Math.abs(clientX - deskTouch.x) > 10) dragged({ dx: clientX - deskTouch.x, y: deskTouch.y - frame.y })
    deskTouch.lastY = clientY
}, { passive: false })
for (const name of ['touchend', 'touchcancel']) $('desk').addEventListener(name, event => {
    if (!deskTouch) return
    const dx = name === 'touchend' ? event.changedTouches[0].clientX - deskTouch.x : 0
    lifted({ dx, ms: event.timeStamp - deskTouch.at })
    deskTouch = null
})

// MARK: Keys

const leave = () => { globalThis.location.href = './' }
// The letters stand in for shortcuts a browser keeps to itself, such as ⌘T and ⌘L.
const KEYS = [
    ['Next page', ['→', 'Space'], event => ['ArrowRight', ' ', 'PageDown'].includes(event.key) && !(event.key === ' ' && event.shiftKey), event => turnKey(1, event)],
    ['Previous page', ['←', '⇧Space'], event => ['ArrowLeft', ' ', 'PageUp'].includes(event.key), event => turnKey(-1, event)],
    ['Bigger text, or zoom in', ['mod +'], event => ['+', '='].includes(event.key), () => resize(1), true],
    ['Smaller text, or zoom out', ['mod −'], event => event.key === '-', () => resize(-1), true],
    ['Fit the page (PDF)', ['mod 0'], event => event.key === '0', () => setZoom('fit-page'), true],
    ['Fit the page\'s width (PDF)', ['mod 2'], event => event.key === '2', () => setZoom('fit-width'), true],
    ['Pick a highlight colour', ['1', '4'], event => marking && /^[1-4]$/.test(event.key), event => mark(Object.keys(HIGHLIGHTS)[event.key - 1])],
    ['Go to the start', ['Home', 'mod ↑'], event => event.key === 'Home', () => pager.jump(bridge => bridge.goToStart())],
    [null, [], event => event.key === 'ArrowUp', () => pager.jump(bridge => bridge.goToStart()), true],
    ['Go to the end', ['End', 'mod ↓'], event => event.key === 'End', () => pager.jump(bridge => bridge.goToEnd())],
    [null, [], event => event.key === 'ArrowDown', () => pager.jump(bridge => bridge.goToEnd()), true],
    ['Go to a page number', ['G', 'mod G'], event => event.key.toLowerCase() === 'g', openGo, 'either'],
    ['Find in the book', ['/', 'mod F'], event => event.key === '/' && !event.metaKey && !event.ctrlKey, openSearch],
    [null, [], event => event.key.toLowerCase() === 'f', openSearch, true],
    ['Go to the marked page', ['⇧D', '⇧ mod D'], event => event.shiftKey && event.key.toLowerCase() === 'd', goToMarker, 'either'],
    ['Mark or unmark this page', ['D', 'mod D'], event => event.key.toLowerCase() === 'd', toggleMarker, 'either'],
    ['Show the contents', ['T'], event => event.key.toLowerCase() === 't', () => $('show-contents').click()],
    ['Show your highlights', ['H'], event => event.key.toLowerCase() === 'h', () => $('show-highlights').click()],
    ['Turn pages or scroll', ['S'], event => event.key.toLowerCase() === 's', () => $('flows').querySelector('[aria-pressed="false"]')?.click()],
    ['Show the library', ['L'], event => event.key.toLowerCase() === 'l', leave],
    ['Full screen', ['F'], event => event.key.toLowerCase() === 'f', toggleFullscreen],
    ['Show these shortcuts', ['?'], event => event.key === '?', () => openSheet($('keys'))],
]
const turnKey = (side, event) => {
    if (event.key.startsWith('Arrow')) turnTo(side)
    else pager.turn(side > 0)
}
const takesKey = event => {
    if (!pager?.location || document.querySelector('dialog[open]')) return false
    if (event.key === 'Escape' && !$('marks').hidden) { hideMarks(); return true }
    if (event.altKey) return false
    const mod = event.metaKey || event.ctrlKey
    if (look.flow === 'scroll' && !mod && ['ArrowUp', 'ArrowDown'].includes(event.key)) return false
    const key = KEYS.find(([, , matches, , needsMod = false]) => (needsMod === 'either' || needsMod === mod) && matches(event))
    if (!key) return false
    if (event.repeat && !['ArrowRight', 'ArrowLeft', ' ', '+', '=', '-', 'PageDown', 'PageUp'].includes(event.key)) return true
    key[3](event)
    return true
}
addEventListener('keydown', event => {
    const on = event.target
    if (on.closest?.('input') || (on.closest?.('button, a') && [' ', 'Enter'].includes(event.key))) return
    if (takesKey(event)) event.preventDefault()
})
$('keys').querySelector('dl').append(...KEYS.filter(([words]) => words).flatMap(([words, keys]) => [
    make('dt', {}, ...keys.flatMap((key, index) => [index ? words.startsWith('Pick') ? ' to ' : ' or ' : null, make('kbd', {}, key.replace('mod ', isMac ? '⌘' : 'Ctrl+'))])),
    make('dd', {}, words),
]))
$('show-keys').onclick = () => openSheet($('keys'))

// MARK: Opening

const openPager = async cfi => {
    zoom = 1
    placeStage()
    pager = new Pager($('stage'), {
        book, scrolls: look.flow === 'scroll', columns: frame.columns, isZoomed: false, style, decorate, onPlace: showPlace,
        colors: () => ({ ...THEMES[resolvedTheme()], name: resolvedTheme(), isDark: resolvedTheme() === 'night' }),
    })
    document.body.classList.toggle('scrolls', pager.scrolls)
    const place = await pager.open(cfi)
    previousPlace = null
    showPlace(place, false)
}
const openBook = async () => {
    book = await bookOf(id)
    if (!book) throw new Error('It isn\'t on this device\'s shelf.')
    $('title').textContent = document.title = book.title
    showLook()
    await openPager(book.cfi)
    $('message').hidden = true
    setBars(false)
    if (isPDF() && await pager.now.bridge.hasText() === false) say('These pages are pictures of text, so there\'s nothing to search or highlight.')
}
openBook().catch(error => {
    console.warn(error)
    pager?.close()
    setBars(true)
    document.body.classList.add('failed')
    $('message').hidden = false
    $('message').textContent = `This book couldn't be opened.\n${error.message}`
})
