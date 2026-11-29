// EPUB, through foliate's own EPUB reader. The format adapter for bridge.js: what's in the zip is
// checked and prepared here, and the reader's places, pages, search and contents follow its text.
// See docs/formats.md.
import { makeBook } from '../foliate/view.js'
import { SectionProgress } from '../foliate/progress.js'
import { searchMatcher } from '../foliate/search.js'
import { textWalker } from '../foliate/text-walker.js'
import { withTimeout, finite } from '../util.js'

export const id = 'epub'
export const layout = 'reflowable'
export const extension = 'epub'
export const mimeType = 'application/epub+zip'
export const capabilities = Object.freeze({
    search: true, highlights: true, textSettings: true, zoom: false, timeLeft: true, spreads: true,
})

// How many of the first bytes `sniff` looks at.
export const headerSize = 4
// A zip's local file header.
export const sniff = bytes => bytes[0] === 0x50 && bytes[1] === 0x4b && bytes[2] === 0x03 && bytes[3] === 0x04

const SECTION_MS = 10000
// The bytes of text in one of foliate's locations, which are the reader's pages. foliate's view
// uses the same for its own `location`.
const LOCATION_SIZE = 1500

const placeholder = (() => {
    const html = '<!doctype html><html><head><title></title></head><body>'
        + '<p style="text-align:center;opacity:.6">This chapter could not be displayed.</p>'
        + '</body></html>'
    return URL.createObjectURL(new Blob([html], { type: 'text/html' }))
})()

const PARSEABLE = ['text/html', 'application/xhtml+xml', 'image/svg+xml', 'text/xml', 'application/xml']

// A section foliate can't display must never reach it. An error while loading leaves its
// paginator without an index, no URL rejects without releasing its turn lock, and a document
// with no <body> makes it throw inside the iframe's load event, so it waits forever.
const isDisplayable = async url => {
    if (typeof url !== 'string' || !url) return false
    const blob = await (await fetch(url)).blob()
    if (PARSEABLE.includes(blob.type)) {
        const doc = new DOMParser().parseFromString(await blob.text(), blob.type)
        return !!doc.body
    }
    return blob.type.startsWith('image/') || blob.type.startsWith('text/')
}

const guardSection = section => {
    const load = section.load
    section.load = async () => {
        try {
            const url = await withTimeout(Promise.resolve().then(load), SECTION_MS, 'section')
            return await isDisplayable(url) ? url : placeholder
        } catch (error) {
            console.warn('Skipping a section', error)
            return placeholder
        }
    }
}

// Hints that could open a connection without passing the app's content rule list. They're
// removed rather than relied on to be blocked. This sees every document foliate loads for a
// section, including ones nested inside it.
const CONNECTION_HINTS = ['preconnect', 'dns-prefetch', 'prefetch', 'preload', 'modulepreload', 'prerender']

const withoutConnectionHints = (data, type) => {
    const doc = new DOMParser().parseFromString(data, type)
    const hints = [...doc.querySelectorAll('link[rel]')].filter(link => link.getAttribute('rel')
        .toLowerCase().split(/\s+/).some(rel => CONNECTION_HINTS.includes(rel)))
    if (!hints.length) return data
    for (const hint of hints) hint.remove()
    return new XMLSerializer().serializeToString(doc)
}

const removeConnectionHints = book => {
    book.transformTarget?.addEventListener('data', ({ detail }) => {
        if (!PARSEABLE.includes(detail.type)) return
        const { type } = detail
        detail.data = Promise.resolve(detail.data).then(data =>
            typeof data === 'string' ? withoutConnectionHints(data, type) : data)
    })
}

const prepareSections = book => {
    if (!book.sections?.length) throw new Error('The book has no chapters')
    // A file missing from the zip has nothing to show, so turning pages goes past it.
    const hasContent = book.sections.filter(section => section.size > 0)
    if (!hasContent.length) throw new Error('The book has no readable chapters')
    for (const section of book.sections) {
        if (!(section.size > 0)) section.linear = 'no'
        guardSection(section)
    }
    // Some books mark their whole spine non-linear, and foliate can't turn pages in those.
    if (hasContent.every(section => section.linear === 'no'))
        for (const section of hasContent) section.linear = 'yes'
}

// How far through its section the start of `range` is, by its share of the section's text.
const fractionInSection = range => {
    const body = range.startContainer.ownerDocument.body
    const total = body?.textContent.length || 1
    const before = range.cloneRange()
    before.selectNodeContents(body)
    before.setEnd(range.startContainer, range.startOffset)
    return Math.min(1, before.toString().length / total)
}

// The same share as `fractionInSection`, for many ranges of one document in reading order, as search
// finds them. It counts the text before each as it goes, rather than again from the top for each,
// which in a long chapter with many matches would take seconds.
const sectionCounter = doc => {
    const body = doc.body
    if (!body) return fractionInSection
    const total = body.textContent.length || 1
    const walker = doc.createTreeWalker(body, NodeFilter.SHOW_TEXT)
    let node = null
    let before = 0
    let lost = false
    return range => {
        const target = range.startContainer
        if (lost || target.nodeType !== Node.TEXT_NODE) return fractionInSection(range)
        while (node !== target) {
            if (node) before += node.data.length
            node = walker.nextNode()
            if (!node) {
                lost = true
                return fractionInSection(range)
            }
        }
        return Math.min(1, (before + range.startOffset) / total)
    }
}

// Opens `file` and answers with the book, for foliate, and its reading rules, for bridge.js.
export const open = async file => {
    const book = await makeBook(file)
    prepareSections(book)
    removeConnectionHints(book)
    const progress = new SectionProgress(book.sections, LOCATION_SIZE, 1600)

    // A TOC entry's place in its section is estimated from the text before it.
    const documents = new Map()
    const documentFor = index => {
        if (!documents.has(index)) documents.set(index, book.sections[index].createDocument())
        return documents.get(index)
    }
    const shareBefore = async (index, anchor) => {
        const doc = await documentFor(index)
        const target = anchor(doc)
        if (!target?.nodeType || !doc.body) return 0
        const range = doc.createRange()
        range.setStart(doc.body, 0)
        range.setEndBefore(target)
        const total = doc.body.textContent.length
        return total ? range.toString().length / total : 0
    }

    return {
        book,
        // How far through the book the spread `detail` (foliate's `relocate` detail) starts. foliate's
        // own `fraction` is where the visible spread ends, so it's above zero on the first page.
        // `time.total` tracks where the spread starts, which is what's reported.
        fraction: detail => {
            const wholeBook = progress.getProgress(0, 0, 0).time.total
            const startOfSection = progress.sectionFractions[detail.section?.current] ?? 0
            const fraction = wholeBook > 0 ? 1 - finite(detail.time?.total, NaN) / wholeBook : NaN
            return Math.min(1, Math.max(0, finite(fraction, startOfSection)))
        },
        chapterMinutesLeft: detail => Math.max(0, finite(detail.time?.section)),
        // foliate's locations: fixed runs of LOCATION_SIZE bytes of text, the same whatever the font or
        // window, which the reader sees as pages. `current` is the one the spread starts in.
        page: detail => Math.trunc(finite(detail?.location?.current)) + 1,
        pageCount: detail => finite(detail?.location?.total, 1),
        // How far into the book a point of a section is, going by the section's share of the text.
        selectionFraction: (view, index, range) => {
            const fractions = view.getSectionFractions()
            const start = fractions[index] ?? 0
            const end = fractions[index + 1] ?? start
            return Math.min(1, start + (end - start) * fractionInSection(range))
        },
        // Where a contents entry leads, as a fraction of the book. Throws for a link that leads nowhere.
        tocFraction: async href => {
            const { index, anchor } = book.resolveHref(href)
            const start = progress.sectionFractions[index] ?? 0
            const end = progress.sectionFractions[index + 1] ?? start
            if (!href.includes('#') || end <= start) return start
            return start + (end - start) * await shareBefore(index, anchor)
        },
        // The readable sections' text, ignoring case and accents. Each match comes with the page it's
        // on, worked out like foliate's own locations, so it doesn't depend on the layout. Stops, with
        // null, between sections once `isCurrent` says a newer search has started.
        search: async (view, query, limit, isCurrent) => {
            const matcher = searchMatcher(textWalker, {
                defaultLocale: book.metadata?.language, matchCase: false, matchDiacritics: false, matchWholeWords: false,
            })
            const matches = []
            for (const [index, section] of book.sections.entries()) {
                if (section.linear === 'no' || !section.createDocument) continue
                const doc = await section.createDocument()
                if (!isCurrent()) return null
                const shareOf = sectionCounter(doc)
                for (const { range, excerpt } of matcher(doc, query)) {
                    if (matches.length >= limit) return { matches, isCapped: true }
                    matches.push({
                        cfi: view.getCFI(index, range),
                        pre: excerpt.pre,
                        match: excerpt.match,
                        post: excerpt.post,
                        page: progress.getProgress(index, shareOf(range)).location.current + 1,
                        chapter: view.getProgressOf(index, range).tocItem?.label?.trim() || null,
                    })
                }
            }
            return { matches, isCapped: false }
        },
    }
}
