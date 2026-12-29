import { allBooks, addBook, removeBook, serve, stopServing } from './books.js'
import { showTheme } from './look.js'
import '../Readme/Web/bridge.js'

const $ = id => document.getElementById(id)
showTheme()

// MARK: Installing

const isInstalled = navigator.standalone === true || matchMedia('(display-mode: standalone)').matches
if (!isInstalled) {
    $('install').textContent = /iPhone|iPad|Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 0
        ? 'To install: tap Share, then Add to Home Screen. Open Readme from its icon before you add books, because the installed app keeps its own shelf.'
        : 'This is the test version of Readme for phones. Books stay on this device.'
    $('install').hidden = false
}
if ('serviceWorker' in navigator)
    navigator.serviceWorker.register('sw.js').catch(error => console.warn('No offline reading', error))

// MARK: The shelf

const covers = []
const tile = book => {
    const item = document.createElement('article')
    item.className = 'book'
    const link = document.createElement('a')
    link.href = `read.html?book=${encodeURIComponent(book.id)}`
    const cover = document.createElement(book.cover ? 'img' : 'span')
    cover.className = 'cover'
    if (book.cover) {
        cover.src = URL.createObjectURL(book.cover)
        cover.alt = ''
        covers.push(cover.src)
    } else cover.textContent = book.title
    const title = document.createElement('strong')
    title.textContent = book.title
    const about = document.createElement('small')
    const read = book.opened ? `${book.finished ? 100 : Math.round((book.fraction ?? 0) * 100)}%` : 'New'
    about.textContent = [read, book.author].filter(Boolean).join(' · ')
    link.append(cover, title, about)
    const more = document.createElement('button')
    more.className = 'more'
    more.textContent = '⋯'
    more.setAttribute('aria-label', `More for ${book.title}`)
    more.onclick = () => showActions(book)
    item.append(link, more)
    return item
}

const showShelf = async () => {
    const books = await allBooks()
    books.sort((a, b) => (b.opened ?? b.added) - (a.opened ?? a.added))
    for (const url of covers.splice(0)) URL.revokeObjectURL(url)
    $('books').replaceChildren(...books.map(tile))
    $('empty').hidden = books.length > 0
}

const showActions = book => {
    $('actions').querySelector('h2').textContent = book.title
    $('remove').onclick = async () => {
        $('actions').close()
        await removeBook(book.id)
        await showShelf()
    }
    $('actions').showModal()
}
$('cancel').onclick = () => $('actions').close()
$('actions').onclick = event => { if (event.target === $('actions')) $('actions').close() }

// MARK: Adding books

const say = text => {
    $('status').textContent = text
    $('status').hidden = !text
}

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
    // A phone's shelf needs a small picture, not the book's full-size one.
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
    if (/password-required/.test(error?.message)) return 'needs a password, which Readme can\'t ask for yet.'
    if (error?.name === 'QuotaExceededError') return 'doesn\'t fit in the space this phone allows.'
    if (error?.message === 'locked') return 'is copy-protected, so only the shop\'s own app can open it.'
    return 'isn\'t an EPUB or PDF that Readme can read.'
}

const add = async picked => {
    const id = crypto.randomUUID()
    // A copy, as the picked file can go away once this page does.
    const file = new Blob([await picked.arrayBuffer()])
    try {
        const details = await readmeBridge.details(await serve(id, file))
        if (details.format === 'epub' && await isLocked(file)) throw new Error('locked')
        await addBook({
            id, format: details.format, author: details.author,
            title: details.title || picked.name.replace(/\.(epub|pdf)$/i, ''),
            cover: await blobOf(details.cover), pageAspect: details.pageAspect, added: Date.now(),
        }, file)
    } finally {
        stopServing(id)
    }
}

$('picker').onchange = async () => {
    const files = [...$('picker').files]
    $('picker').value = ''
    if (!files.length) return
    $('picker').disabled = true
    // Asks the phone not to clear the books when it runs low on space.
    navigator.storage?.persist?.().catch(() => {})
    const problems = []
    for (const [index, file] of files.entries()) {
        say(files.length > 1 ? `Adding ${index + 1} of ${files.length}…` : 'Adding…')
        try {
            await add(file)
        } catch (error) {
            console.warn(error)
            problems.push(`“${file.name}” ${reasonFor(error)}`)
        }
        await showShelf()
    }
    say(problems.join('\n'))
    $('picker').disabled = false
}

// Going back from a book can show this page as it was left, so its places are read again.
addEventListener('pageshow', () => showShelf().catch(error => {
    console.warn(error)
    say('Readme can\'t save books here. If this is a Private tab, open it in a normal one.')
}))
