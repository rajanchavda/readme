// The shelf: the books on this device, their collections, and everything that can be done with them.
import {
    allBooks, addBook, removeBook, updateBook, bookOf, fileOf, serve, stopServing, digestOf, renameOldBooks, loadCollections, saveCollections,
} from './books.js'
import { writeBundle, openBundle, changesForNew, changesForCombining } from './bundle.js'
import { drawIcons, icon } from './icons.js'
import { $, make, say, setUpDialogs, fold, handOver, isTouch } from './ui.js'
import '../Readme/Web/bridge.js'

const LONGEST_NAME = 40
const SUGGESTED = ['Fiction', 'Self-Help', 'Business', 'Investing', 'Biography', 'History', 'Philosophy', 'Spirituality', 'Science']
// The covers' colours, chosen by the book's ID (GeneratedCover.swift).
const PALETTES = [
    ['#22404F', '#EDE3CF'], ['#E6D9C2', '#5A2F2A'], ['#2A2A2E', '#C9B98F'], ['#A8482F', '#F4E7D2'], ['#4F5D3F', '#EFE8D4'], ['#5B1A1F', '#EADAC2'],
    ['#D9CFA8', '#39452C'], ['#3B3550', '#E5DCCB'], ['#C49A4A', '#2C2316'], ['#7A2E3A', '#F1E4D3'], ['#1F4A4A', '#E6E0C8'], ['#C7B5A8', '#3E2C2A'],
]

let books = []
let collections = loadCollections()
// 'all', 'reading', 'finished' or a collection's ID.
let filter = 'all'
// The IDs picked out, or null when books open as usual.
let picked = null

drawIcons(document)
setUpDialogs()
for (const button of document.querySelectorAll('dialog .close')) button.onclick = () => button.closest('dialog').close()

// MARK: Installing

const isInstalled = navigator.standalone === true || matchMedia('(display-mode: standalone)').matches
const canStay = 'serviceWorker' in navigator
if (canStay) navigator.serviceWorker.register('sw.js').catch(error => console.warn('No offline reading', error))
let installer = null
addEventListener('beforeinstallprompt', event => {
    event.preventDefault()
    installer = event
    $('install').hidden = false
    $('install').replaceChildren('Install Readme to open it like any other app, with no connection needed. ', make('button', {
        onclick: async () => { $('install').hidden = true; await installer.prompt() },
    }, 'Install'))
})
if (!isInstalled && isTouch() && /iPhone|iPad|Macintosh/.test(navigator.userAgent)) {
    $('install').textContent = 'To install: tap Share, then Add to Home Screen. Open Readme from its icon before you add books, because the installed app keeps its own shelf.'
    $('install').hidden = false
}

// MARK: The shelves

const isReading = book => !!book.opened && !book.finishedAt
const inFilter = {
    all: () => true, reading: isReading, finished: book => !!book.finishedAt,
}
const isShown = book => (inFilter[filter] ?? (({ collectionIDs = [] }) => collectionIDs.includes(filter)))(book)
const matches = (book, query) => {
    const text = fold(`${book.title} ${book.author ?? ''}`)
    return query.split(/\s+/).filter(Boolean).every(word => text.includes(fold(word)))
}
const recency = book => Math.max(book.opened ?? 0, book.added ?? 0)
const currentBook = () => books.filter(book => book.opened).sort((a, b) => b.opened - a.opened)[0] ?? null
const percent = book => Math.min(100, Math.max(0, Math.floor((book.isAtEnd ? 1 : book.fraction ?? 0) * 100)))

const coverURLs = new Map()
const coverURL = book => {
    const known = coverURLs.get(book.id)
    if (known?.blob === book.cover) return known.url
    const url = URL.createObjectURL(book.cover)
    coverURLs.set(book.id, { url, blob: book.cover })
    return url
}
const paletteOf = id => {
    let hash = 0xcbf29ce484222325n
    for (const byte of new TextEncoder().encode(id)) hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 0x100000001b3n)
    return PALETTES[Number(hash % BigInt(PALETTES.length))]
}
const drawnCover = book => {
    const [paper, ink] = paletteOf(book.id)
    const cover = make('span', { className: 'cover drawn' }, make('b', {}, book.title), book.author ? make('i', {}, book.author) : null)
    cover.style.background = paper
    cover.style.color = ink
    const longest = Math.max(...book.title.split(/\s+/).map(word => word.length))
    cover.style.setProperty('--title', Math.min(13.5, 100 / Math.max(longest, 1) * 1.35, 60 / Math.sqrt(book.title.length)).toFixed(2))
    return cover
}
const describe = book => [book.title, book.author, book.pinnedAt && 'pinned',
    book.finishedAt ? 'finished' : book.opened ? `${percent(book)}% read` : 'not started'].filter(Boolean).join(', ')

const bookTile = book => {
    const isPicked = picked?.has(book.id)
    const tile = make('button', { className: 'book', title: describe(book) },
        book.cover ? make('img', { className: 'cover', src: coverURL(book), alt: '', draggable: false }) : drawnCover(book),
        book.pinnedAt ? make('span', { className: 'pin' }) : null,
        book.finishedAt ? make('span', { className: 'ticks' }, '✓✓') : null)
    if (isReading(book)) {
        const bar = make('span', { className: 'progress' }, make('i'))
        bar.firstChild.style.width = `${percent(book)}%`
        tile.append(bar)
    }
    tile.setAttribute('aria-label', describe(book))
    if (picked) tile.setAttribute('aria-pressed', String(!!isPicked))
    let held = null, wasHeld = false
    // A long press, which an iPhone gives no event of its own.
    tile.onpointerdown = event => {
        wasHeld = false
        if (event.pointerType === 'mouse') return
        const { clientX: x, clientY: y } = event
        held = setTimeout(() => { wasHeld = isLifting = true; showBookMenu(book) }, 480)
        tile.onpointermove = moved => { if (Math.hypot(moved.clientX - x, moved.clientY - y) > 10) clearTimeout(held) }
    }
    tile.onpointerup = tile.onpointercancel = tile.onpointerleave = () => clearTimeout(held)
    tile.oncontextmenu = event => {
        event.preventDefault()
        clearTimeout(held)
        if (!wasHeld && !$('menu').open) { wasHeld = isLifting = event.pointerType === 'touch'; showBookMenu(book) }
    }
    tile.onclick = event => {
        if (wasHeld) { wasHeld = false; return }
        if (event.metaKey || event.ctrlKey || picked) return togglePicked(book.id, event.shiftKey)
        open(book)
    }
    return tile
}
// The finger lifting after a long press can count as a click on the menu that came up under it.
let isLifting = false
const lift = () => { if (isLifting) setTimeout(() => { isLifting = false }, 120) }
for (const name of ['pointerup', 'pointercancel', 'touchend', 'touchcancel']) document.addEventListener(name, lift, true)
document.addEventListener('click', event => {
    if (!isLifting) return
    event.preventDefault()
    event.stopPropagation()
}, true)

const open = book => { location.href = `read.html?book=${encodeURIComponent(book.id)}` }

const row = (className, ...children) => make('section', { className: `row ${className}` }, ...children)
const timeLeft = minutes => {
    if (!(minutes > 0)) return null
    const total = Math.ceil(minutes), hours = Math.floor(total / 60)
    return hours ? `${hours} hr${total % 60 ? ` ${total % 60} min` : ''} left` : `${total} min left`
}
const ledge = book => {
    const where = book.finishedAt ? 'Finished' : [`${percent(book)}%`, book.chapterTitle, timeLeft(book.chapterMinutesLeft)].filter(Boolean).join(' · ')
    const more = make('button', { className: 'more', onclick: () => showBookMenu(book) }, icon('more'))
    more.setAttribute('aria-label', `More for ${book.title}`)
    return row('ledge', bookTile(book), make('div', { className: 'info' },
        make('small', {}, 'Continue reading'), make('h1', { onclick: () => open(book) }, book.title),
        book.author ? make('i', {}, book.author) : null, make('p', {}, where)), more)
}
const shownBooks = () => {
    const query = $('query').value.trim()
    const current = currentBook()
    const found = books.filter(book => isShown(book) && matches(book, query))
    const others = found.filter(book => book !== current).sort(filter === 'finished' ? (a, b) => b.finishedAt - a.finishedAt
        : (a, b) => (b.pinnedAt ?? 0) - (a.pinnedAt ?? 0) || recency(b) - recency(a))
    return { current: found.includes(current) ? current : null, others, query }
}
let order = []
const draw = () => {
    if (!['all', 'reading', 'finished'].includes(filter) && !collections.some(({ id }) => id === filter)) filter = 'all'
    if (inFilter[filter] && !books.some(isShown)) filter = 'all'
    const { current, others, query } = shownBooks()
    order = [current, ...others].filter(Boolean).map(({ id }) => id)
    const shelves = $('shelves')
    const width = shelves.clientWidth
    const isNarrow = width < 600
    const perRow = isNarrow ? Math.max(3, Math.floor((width - 40 + 18) / (100 + 18))) : Math.max(1, Math.floor((width - 108 + 22) / (112 + 22)))
    shelves.style.setProperty('--per-row', perRow)
    const rows = []
    if (current) rows.push(ledge(current))
    for (let i = 0; i < others.length; i += perRow) rows.push(row('', ...others.slice(i, i + perRow).map(bookTile)))
    let line = null
    if (!books.length) {
        rows.push(row('ledge', make('span', { className: 'cover empty' }), make('div', { className: 'info' },
            make('h1', {}, isTouch() ? 'Add your first book' : 'Drop a book here'), make('i', {}, 'Any EPUB or PDF will do.'),
            make('button', { className: 'main', onclick: () => $('picker').click() }, 'Choose files'))))
    } else if (!order.length) {
        const name = collections.find(({ id }) => id === filter)?.name
        line = make('p', { className: 'nothing' }, query ? `No books match “${query}”`
            : `No books in ${name} yet. ${isTouch() ? 'Press and hold' : 'Right-click'} a book and choose Add to collection.`)
    }
    // Empty shelves down to the bottom of the window.
    const heights = rows.length ? (current || !books.length ? 262 : 0) + 234 * (rows.length - (current || !books.length ? 1 : 0)) : 60
    for (let height = heights; height < innerHeight - 160; height += isNarrow ? 200 : 234) rows.push(row(''))
    shelves.replaceChildren(...line ? [line] : [], ...rows)
    drawChips()
    $('picking').hidden = !picked
    $('bar').hidden = !!picked
    if (picked) {
        $('picked').textContent = picked.size === 1 ? '1 book' : `${picked.size} books`
        $('act').disabled = !picked.size
    }
}
const refresh = async () => { books = await allBooks(); draw() }
let redraw
addEventListener('resize', () => { clearTimeout(redraw); redraw = setTimeout(draw, 100) })

const drawChips = () => {
    const chips = [['all', 'All']]
    if (books.some(isReading)) chips.push(['reading', 'Reading'])
    if (books.some(book => book.finishedAt)) chips.push(['finished', 'Finished'])
    chips.push(...collections.map(({ id, name }) => [id, name]))
    const isUseful = chips.length > 1
    $('chips').replaceChildren(...isUseful ? chips.map(([id, name]) => {
        const chip = make('button', { onclick: () => { filter = id; draw() } }, name)
        chip.setAttribute('aria-pressed', String(filter === id))
        if (collections.some(collection => collection.id === id)) {
            chip.oncontextmenu = event => { event.preventDefault(); showCollectionMenu(id) }
            chip.ondblclick = () => showCollectionMenu(id)
            // The chip that's on opens its menu when tapped again.
            if (filter === id) { chip.onclick = () => showCollectionMenu(id); chip.append(' ▾') }
        }
        return chip
    }) : [])
}

// MARK: Picking several

let lastPicked = null
const togglePicked = (id, isRun) => {
    picked ??= new Set()
    if (isRun && lastPicked && order.includes(lastPicked)) {
        const [from, to] = [order.indexOf(lastPicked), order.indexOf(id)].sort((a, b) => a - b)
        for (const each of order.slice(from, to + 1)) picked.add(each)
    } else if (!picked.delete(id)) picked.add(id)
    lastPicked = id
    draw()
}
const stopPicking = () => { picked = null; lastPicked = null; draw() }
$('done-picking').onclick = stopPicking
$('pick-all').onclick = () => { picked = new Set(order); draw() }
$('act').onclick = () => showBooksMenu(books.filter(book => picked.has(book.id)))

// MARK: Menus

const showMenu = (title, items) => {
    const list = $('menu').querySelector('.list')
    list.replaceChildren(make('h2', {}, title), ...items.filter(Boolean).map(({ name, act, isOn, isDanger }) => {
        const button = make('button', { className: isDanger ? 'danger' : '', onclick: () => { $('menu').close(); act() } }, name)
        if (isOn !== undefined) { button.setAttribute('role', 'menuitemcheckbox'); button.setAttribute('aria-checked', String(isOn)) }
        return button
    }))
    if (!$('menu').open) $('menu').showModal()
}
const showBookMenu = book => showBooksMenu(picked?.has(book.id) ? books.filter(({ id }) => picked.has(id)) : [book])
const changeAll = async (some, change) => {
    for (const book of some) await updateBook(book.id, change(book))
    await refresh()
}
const showBooksMenu = some => {
    if (!some.length) return
    const [book] = some
    const isOne = some.length === 1
    const isPinned = some.every(each => each.pinnedAt), isFinished = some.every(each => each.finishedAt)
    const active = collections.find(({ id }) => id === filter)
    showMenu(isOne ? book.title : `${some.length} books`, [
        isOne && { name: 'Open', act: () => open(book) },
        active && { name: `Remove from ${active.name}`, act: () => changeAll(some, ({ collectionIDs = [] }) => ({ collectionIDs: collectionIDs.filter(id => id !== active.id) })) },
        { name: 'Add to collection…', act: () => showCollectionsFor(some) },
        isOne && { name: 'Edit details…', act: () => editDetails(book) },
        { name: isPinned ? 'Unpin' : 'Pin to front', act: () => changeAll(some, each => ({ pinnedAt: isPinned ? undefined : each.pinnedAt ?? Date.now() })) },
        { name: isFinished ? 'Mark as not finished' : 'Mark as finished', act: () => changeAll(some, each => ({ finishedAt: isFinished ? undefined : each.finishedAt ?? Date.now() })) },
        { name: isOne ? 'Export with highlights…' : `Export ${some.length} books…`, act: () => exportBooks(some) },
        isOne && !picked && { name: 'Select books', act: () => togglePicked(book.id) },
        { name: 'Remove from library', isDanger: true, act: () => confirmRemove(some) },
    ])
}
const confirmRemove = async some => {
    const name = some.length === 1 ? some[0].title : `${some.length} books`
    if (await ask(`Remove ${name}?`, 'Highlights and your place go too. The file you added it from isn\'t touched.', ['Remove']) !== 'Remove') return
    for (const book of some) await removeBook(book.id)
    picked = null
    await refresh()
}
const showCollectionsFor = some => showMenu('Add to collection', [
    ...collections.map(({ id, name }) => {
        const isIn = some.every(({ collectionIDs = [] }) => collectionIDs.includes(id))
        return { name, isOn: isIn, act: () => setMembers(some, id, !isIn) }
    }),
    { name: 'New collection…', act: () => nameCollection(null, some) },
])
const setMembers = (some, id, isIn) => changeAll(some, ({ collectionIDs = [] }) =>
    ({ collectionIDs: [...collectionIDs.filter(each => each !== id), ...isIn ? [id] : []] }))
const showCollectionMenu = id => {
    const collection = collections.find(each => each.id === id)
    showMenu(collection.name, [
        { name: 'Rename…', act: () => nameCollection(collection) },
        { name: 'Delete', isDanger: true, act: () => deleteCollection(collection) },
    ])
}
$('show-menu').onclick = () => showMenu('Readme', [
    { name: 'New collection…', act: () => nameCollection(null, []) },
    books.length > 0 && { name: 'Select books', act: () => { picked = new Set(); draw() } },
    books.length > 0 && { name: 'Export the library…', act: () => exportBooks(books) },
    { name: 'Import a library…', act: () => $('picker').click() },
])

// Asks with a button for each answer. Answers which was pressed, or null.
const ask = (title, text, answers) => new Promise(resolve => {
    const dialog = $('ask')
    dialog.querySelector('h2').textContent = title
    dialog.querySelector('p').textContent = text
    let answer = null
    dialog.querySelector('.list').replaceChildren(...[...answers, 'Cancel'].map(name =>
        make('button', { className: name === 'Remove' || name === 'Delete' ? 'danger' : '', onclick: () => { answer = name === 'Cancel' ? null : name; dialog.close() } }, name)))
    dialog.onclose = () => resolve(answer)
    dialog.showModal()
})

// MARK: Details and collections

const editDetails = book => {
    $('title').value = book.title
    $('author').value = book.author ?? ''
    $('details').returnValue = ''
    $('details').onclose = async () => {
        const title = $('title').value.trim()
        if ($('details').returnValue !== 'save' || !title) return
        await updateBook(book.id, { title, author: $('author').value.trim() || null })
        await refresh()
    }
    $('details').showModal()
}
const byName = (a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base', numeric: true })
const keep = changed => { collections = changed.sort(byName); saveCollections(collections) }
const collectionNamed = raw => {
    const name = raw.trim().slice(0, LONGEST_NAME).trim()
    const known = collections.find(collection => fold(collection.name) === fold(name))
    if (known) return known
    const made = { id: crypto.randomUUID().toUpperCase(), name, createdAt: Date.now() }
    keep([...collections, made])
    return made
}
const nameCollection = (collection, some = []) => {
    const dialog = $('naming')
    const isTaken = () => collections.some(other => other !== collection && fold(other.name) === fold($('name').value.trim()))
    dialog.querySelector('h2').textContent = collection ? 'Rename collection' : 'New collection'
    $('name').value = collection?.name ?? ''
    $('taken').hidden = true
    $('name').oninput = () => { $('taken').hidden = !isTaken() }
    const free = collection ? [] : SUGGESTED.filter(name => !collections.some(other => fold(other.name) === fold(name)))
    $('suggestions').replaceChildren(...free.map(name => make('button', { type: 'button', onclick: () => { $('name').value = name; $('name').oninput() } }, name)))
    dialog.querySelector('form').onsubmit = event => { if (event.submitter?.value === 'save' && isTaken()) { event.preventDefault(); $('taken').hidden = false } }
    dialog.returnValue = ''
    dialog.onclose = async () => {
        const name = $('name').value.trim()
        if (dialog.returnValue !== 'save' || !name) return
        if (collection) keep(collections.map(other => other === collection ? { ...collection, name } : other))
        else {
            const made = collectionNamed(name)
            if (some.length) return setMembers(some, made.id, true)
            filter = made.id
        }
        draw()
    }
    dialog.showModal()
}
const deleteCollection = async collection => {
    const members = books.filter(({ collectionIDs = [] }) => collectionIDs.includes(collection.id))
    const text = members.length === 1 ? 'The 1 book in it stays in your library.' : `The ${members.length} books in it stay in your library.`
    if (await ask(`Delete ${collection.name}?`, text, ['Delete']) !== 'Delete') return
    keep(collections.filter(other => other !== collection))
    await setMembers(members, collection.id, false)
}

// MARK: Search

$('query').oninput = draw
$('search-shelf').onsubmit = event => {
    event.preventDefault()
    if (order.length === 1) open(books.find(({ id }) => id === order[0]))
}
const setSearch = isOpen => {
    document.body.classList.toggle('searching', isOpen)
    if (isOpen) $('query').focus()
    else { $('query').value = ''; $('query').blur(); draw() }
}
$('show-search').onclick = () => setSearch(!document.body.classList.contains('searching'))
addEventListener('keydown', event => {
    if (document.querySelector('dialog[open]')) return
    const mod = event.metaKey || event.ctrlKey, key = event.key.toLowerCase()
    if (mod && key === 'f') { event.preventDefault(); setSearch(true) }
    if (mod && key === 'o') { event.preventDefault(); $('picker').click() }
    if (event.key === 'Escape') {
        if (document.body.classList.contains('searching')) setSearch(false)
        else if (picked) stopPicking()
        else { filter = 'all'; draw() }
    }
})

// MARK: Adding books

// The files that Adobe, Apple and Readium put in an EPUB they've locked. A zip lists its files' names
// plainly at its end.
const LOCKS = ['META-INF/rights.xml', 'META-INF/sinf.xml', 'META-INF/license.lcpl']
const isLocked = async file => {
    const names = new TextDecoder('latin1').decode(await file.slice(Math.max(0, file.size - 2 ** 20)).arrayBuffer())
    return LOCKS.some(lock => names.includes(lock))
}
const blobOf = async base64 => {
    if (!base64) return null
    const bytes = Uint8Array.from(atob(base64), char => char.charCodeAt(0))
    // The shelf needs a small picture, not the book's full-size one.
    const picture = await createImageBitmap(new Blob([bytes])).catch(() => null)
    if (!picture) return null
    const canvas = document.createElement('canvas')
    const scale = Math.min(1, 480 / picture.width)
    canvas.width = Math.max(1, Math.round(picture.width * scale))
    canvas.height = Math.max(1, Math.round(picture.height * scale))
    canvas.getContext('2d').drawImage(picture, 0, 0, canvas.width, canvas.height)
    return new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', 0.85))
}
const reasonFor = error => {
    if (/password-required/.test(error?.message)) return 'needs a password, which Readme can\'t ask for.'
    if (error?.name === 'QuotaExceededError') return 'doesn\'t fit in the space this device allows.'
    if (error?.message === 'locked') return 'is copy-protected, so only the shop\'s own app can open it.'
    return 'isn\'t an EPUB or PDF that Readme can read.'
}
// Adds a file as a book, and answers its ID and whether it was here already.
const add = async (file, name) => {
    const id = await digestOf(file)
    if (books.some(book => book.id === id)) return { id, isKnown: true }
    try {
        const details = await readmeBridge.details(await serve(id, file))
        if (details.format === 'epub' && await isLocked(file)) throw new Error('locked')
        await addBook({
            id, format: details.format, author: details.author, title: details.title || name.replace(/\.(epub|pdf)$/i, ''),
            cover: await blobOf(details.cover), pageAspect: details.pageAspect, added: Date.now(),
            collectionIDs: collections.some(collection => collection.id === filter) ? [filter] : [],
        }, file)
        return { id, isKnown: false }
    } finally {
        stopServing(id)
    }
}
let adding = Promise.resolve()
const addFiles = files => adding = adding.then(async () => {
    if (!files.length) return
    // Asks the device not to clear the books when it runs low on space.
    navigator.storage?.persist?.().catch(() => {})
    const lines = []
    let known = 0, added = null
    for (const [index, picked] of files.entries()) {
        say(files.length > 1 ? `Adding ${index + 1} of ${files.length}…` : 'Adding…', 0)
        try {
            if (/\.readmelibrary$/i.test(picked.name)) {
                lines.push(await importLibrary(picked))
                await refresh()
                continue
            }
            // A copy, as the picked file can go away once this page does.
            const answer = await add(new Blob([await picked.arrayBuffer()]), picked.name)
            if (answer.isKnown) known++
            else added = answer.id
        } catch (error) {
            console.warn(error)
            lines.push(/\.readmelibrary$/i.test(picked.name) ? error.message : `“${picked.name}” ${reasonFor(error)}`)
        }
        await refresh()
    }
    if (known) lines.push(known === 1 ? 'That book is on your shelf already.' : `${known} of those books are on your shelf already.`)
    say(lines.filter(Boolean).join('\n'), 9)
    return added
}).catch(error => { console.warn(error); say('Something went wrong adding those files.') })

$('picker').onchange = () => {
    const files = [...$('picker').files]
    $('picker').value = ''
    addFiles(files)
}
document.addEventListener('dragover', event => { event.preventDefault(); document.body.classList.add('dropping') })
document.addEventListener('dragleave', event => { if (!event.relatedTarget) document.body.classList.remove('dropping') })
document.addEventListener('drop', event => {
    event.preventDefault()
    document.body.classList.remove('dropping')
    addFiles([...event.dataTransfer.files])
})
// A book opened with Readme from the computer's files, once it's installed.
globalThis.launchQueue?.setConsumer(async ({ files }) => {
    if (!files?.length) return
    const ready = await Promise.all(files.map(file => file.getFile()))
    await loaded
    await addFiles(ready)
    if (ready.length === 1) {
        const id = await digestOf(ready[0])
        if (await bookOf(id)) open({ id })
    }
})

// MARK: The library as a file

const exportBooks = async some => {
    say('Gathering your books…', 0)
    try {
        const { blob, count, missing } = await writeBundle(some, collections, fileOf)
        say(null)
        const file = new File([blob], `${count === 1 ? some[0].title.replace(/[/\\:*?"<>|]/g, ' ').slice(0, 80) : 'Readme'}.readmelibrary`, { type: 'application/octet-stream' })
        const size = blob.size < 2 ** 20 ? 'under 1 MB' : `${Math.round(blob.size / 2 ** 20)} MB`
        const text = `${count === 1 ? '1 book' : `${count} books`}, ${size}, with highlights and places. Readme opens it on any device.${missing ? ` ${missing} couldn't be read.` : ''}`
        // Asked again because a browser saves or shares only straight from a click.
        if (await askThen('Your file is ready', text, 'Save', () => handOver(file))) picked = null
        draw()
    } catch (error) {
        console.warn(error)
        say(error.message)
    }
}
const askThen = (title, text, name, act) => {
    const answer = ask(title, text, [name])
    const button = $('ask').querySelector('.list button')
    button.classList.add('main')
    button.addEventListener('click', act)
    return answer
}
const importLibrary = async file => {
    const bundle = await openBundle(file)
    const here = bundle.ids.filter(id => books.some(book => book.id === id))
    let isCombining = false
    if (here.length) {
        const answer = await ask(here.length === 1 ? '1 of these books is here already' : `${here.length} of these books are here already`,
            'Combine adds the highlights you don\'t have and keeps the place that\'s further along. Nothing of yours is replaced.', ['Combine', 'Keep mine'])
        if (!answer) return null
        isCombining = answer === 'Combine'
    }
    const count = { added: 0, combined: 0, kept: 0, failed: 0 }
    const join = (book, names) => [...new Set([...book?.collectionIDs ?? [], ...names.filter(name => typeof name === 'string' && name.trim()).map(name => collectionNamed(name).id)])]
    for (const [index, id] of bundle.ids.entries()) {
        say(`Importing ${index + 1} of ${bundle.ids.length}…`, 0)
        try {
            const mine = await bookOf(id)
            if (mine && !isCombining) { count.kept++; continue }
            const contents = await bundle.contentsOf(id)
            if (!contents) throw new Error('unreadable')
            if (mine) {
                await updateBook(id, { ...changesForCombining(mine, contents), collectionIDs: join(mine, contents.collections) })
                count.combined++
                continue
            }
            // A copy of its own, checked against its name.
            const book = new Blob([await contents.file.arrayBuffer()])
            if (await digestOf(book) !== id) throw new Error('not the book it says it is')
            await add(book, contents.title)
            await updateBook(id, { ...changesForNew(contents), collectionIDs: join(null, contents.collections) })
            count.added++
        } catch (error) {
            console.warn(error)
            count.failed++
        }
    }
    const parts = [
        count.added && (count.added === 1 ? 'added 1 book' : `added ${count.added} books`), count.combined && `combined ${count.combined}`,
        count.kept && `left ${count.kept} as they were`, count.failed && `${count.failed} couldn't be read`,
    ].filter(Boolean).join(', ')
    return parts ? parts[0].toUpperCase() + parts.slice(1) : 'Nothing to import'
}

// MARK: Starting

const start = async () => {
    await refresh()
    if (await renameOldBooks()) await refresh()
    // Files shared to Readme from another app, which the service worker keeps for it (sw.js).
    if (new URLSearchParams(location.search).has('shared') && globalThis.caches) {
        history.replaceState(null, '', './')
        const cache = await caches.open('shared')
        const files = await Promise.all((await cache.keys()).map(async key => {
            const response = await cache.match(key)
            return new File([await response.blob()], decodeURIComponent(new URL(key.url).pathname.split('/').pop().replace(/^\d+-/, '')))
        }))
        await caches.delete('shared')
        addFiles(files)
    }
}
const loaded = start().catch(error => {
    console.warn(error)
    say('Readme can\'t save books here. If this is a Private tab, open it in a normal one.', 0)
})
// Going back from a book can show this page as it was left, so its places are read again.
addEventListener('pageshow', event => { if (event.persisted) refresh() })
