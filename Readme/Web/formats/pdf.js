// PDF, through foliate's own pdf.js over PDF.js 5.5.207. The format adapter for bridge.js (see
// docs/formats.md). foliate's pdf.js, and PDF.js with it, load only when a PDF opens, so an EPUB never
// pays for them.
//
// A PDF's pages are its own: page n is the nth page of the file, one location each, and the place
// kept for it (the `cfi` field the app stores) is foliate's locator for that page, `epubcfi(/6/2n)`.

import { searchMatcher } from '../foliate/search.js'
import { textWalker } from '../foliate/text-walker.js'

export const id = 'pdf'
export const layout = 'fixed'
export const extension = 'pdf'
export const mimeType = 'application/pdf'
export const capabilities = Object.freeze({
    search: true, highlights: true, textSettings: false, zoom: true, timeLeft: false, spreads: true,
})
// A page's text is PDF.js's text layer, which a newer PDF.js may build differently, so a highlight
// whose CFI no longer leads to its words is found again by them (bridge.js `anchorHighlight`).
export const findsHighlightsByText = true
// PDF.js asks for the parts of the file it needs, so a big PDF is never read whole (see bookfile.js).
export const readsInRanges = true

// `%PDF-` may start anywhere in the first 1,024 bytes, as readers allow junk before it.
export const headerSize = 1024
const MAGIC = [0x25, 0x50, 0x44, 0x46, 0x2d]
export const sniff = bytes => {
    const end = Math.min(bytes.length, headerSize) - MAGIC.length
    for (let start = 0; start <= end; start++)
        if (MAGIC.every((byte, i) => bytes[start + i] === byte)) return true
    return false
}

// What `open` rejects with for a PDF that needs a password. The apps look for it in the error's
// message (BookWebView's `passwordProtected`), so it never changes.
export const PASSWORD_REQUIRED = 'readme:password-required'

// A search match's place: its page's locator with, as the page's id, where the words are in the
// page's text, counted in characters other than white space (`epubcfi(/6/14[readme-words-41-4])`
// is 4 such characters from the 42nd on page 7). foliate goes to the page by it, ignoring the id;
// `matchRange` finds the words in the page's text layer once it's drawn. White space is left out
// because the text layer's spaces between lines aren't the text's.
const WORDS = /\[readme-words-(\d+)-(\d+)\]/
const matchPlace = (index, start, length) => `epubcfi(/6/${2 * (index + 1)}[readme-words-${start}-${length}])`
const isSpace = char => /\s/.test(char)
// Counted in UTF-16 units, as `rangeOfWords` walks them, so a letter beyond the Basic Multilingual
// Plane (a math letter, say) counts as the two it takes there.
const countWords = text => text.replace(/\s+/g, '').length

// The page's text as a document of its own, one text node a piece and a space at each line's end,
// for foliate's search to run over as over an EPUB section's.
const textDocument = pieces => {
    const doc = document.implementation.createHTMLDocument('')
    for (const { str, hasEOL } of pieces) {
        doc.body.append(doc.createTextNode(str))
        if (hasEOL) doc.body.append(doc.createTextNode(' '))
    }
    return doc
}

// How many characters other than white space come before `range`'s start, and are in it.
const wordsSpan = (doc, range) => {
    const before = doc.createRange()
    before.setStart(doc.body, 0)
    before.setEnd(range.startContainer, range.startOffset)
    return [countWords(before.toString()), countWords(range.toString())]
}

// The range in `root` holding `length` characters other than white space, from the `start`th on.
const rangeOfWords = (doc, root, start, length) => {
    const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT)
    const range = doc.createRange()
    let seen = 0
    let started = false
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        for (let offset = 0; offset < node.data.length; offset++) {
            if (isSpace(node.data[offset])) continue
            if (seen === start) {
                range.setStart(node, offset)
                started = true
            }
            if (started && seen === start + length - 1) {
                range.setEnd(node, offset + 1)
                return range
            }
            seen++
        }
    }
    return null
}

// How many pages from the start are read to tell whether a PDF has text (see `hasText`).
const TEXT_PAGES = 5

// The page index a place is on: foliate's locator for a page, `epubcfi(/6/2n)`, is page n - 1.
const indexOfPlace = (view, cfi) => {
    try {
        const index = view.resolveNavigation(cfi)?.index
        return Number.isInteger(index) ? index : null
    } catch {
        return null
    }
}

export const open = async file => {
    const { makePDF } = await import('../foliate/pdf.js')
    let book
    try {
        book = await makePDF(file)
    } catch (error) {
        // PDF.js names it so; Readme doesn't ask for passwords.
        if (error?.name === 'PasswordException') throw new Error(PASSWORD_REQUIRED)
        throw error
    }
    const count = book.sections.length
    if (!count) {
        book.destroy?.()
        throw new Error('The book has no pages')
    }
    const indexOf = detail => Math.min(count - 1, Math.max(0, Math.trunc(detail?.section?.current ?? 0)))
    // The page's printed label, such as "iii", or null when the PDF gives none or it's just the
    // page's own number.
    const labels = Array.isArray(book.pageLabels) && book.pageLabels.length === count ? book.pageLabels : null
    const labelOf = index => {
        const label = labels?.[index]?.trim()
        return label && label !== String(index + 1) ? label : null
    }

    // Whether the first pages have any text: true, false, or null when a page's text couldn't be
    // read and none was found on the others, so it can't be told. A PDF of scanned pages has none, so
    // nothing to search or highlight; one that's been through OCR has its words as invisible text,
    // which counts. A null is asked again next time.
    let hasText = null
    const readText = async () => {
        let unread = false
        for (let index = 0; index < Math.min(TEXT_PAGES, count); index++) {
            try {
                if ((await book.pageText(index)).some(({ str }) => /\S/.test(str))) return true
            } catch (error) {
                console.warn('Could not read a page\'s text', error)
                unread = true
            }
        }
        return unread ? null : false
    }

    return {
        book,
        hasText: () => hasText ??= readText().then(answer => {
            if (answer === null) hasText = null
            return answer
        }),
        // The share of the book before the spread's first page, so the first page is 0 and the
        // last spread is below 1, as for an EPUB. `isAtEnd` says when the book is finished.
        fraction: detail => indexOf(detail) / count,
        // A PDF has no reading speed to go by.
        chapterMinutesLeft: () => 0,
        page: detail => indexOf(detail) + 1,
        pageCount: () => count,
        pageLabel: detail => labelOf(indexOf(detail)),
        // Every page's label, in order, or null when the PDF numbers its pages plainly.
        pageLabels: () => labels && labels.some((_, index) => labelOf(index)) ? labels.map(l => l.trim()) : null,
        // Go to Page goes straight to the page; there's no layout to measure it by.
        indexOfPage: page => Math.min(count - 1, Math.max(0, Math.trunc(page) - 1)),
        // The marker is on a page. The spread holds it if that page is one of the spread's.
        holdsMarker: (view, marker, { indexes }) => {
            const index = indexOfPlace(view, marker)
            return index !== null && indexes.includes(index)
        },
        selectionFraction: (view, index) => index / count,
        // Where a contents entry leads: the start of its page. Throws for a link that leads nowhere.
        tocFraction: async href => {
            const { index } = await book.resolveHref(href)
            if (!Number.isInteger(index) || index < 0 || index >= count) throw new Error(`No page for ${href}`)
            return index / count
        },
        // Every page's text, ignoring case and accents, as PDF.js reads it, page by page without
        // drawing any. Each match is on its page and under the outline entry the page is in. Stops,
        // with null, between pages once `isCurrent` says a newer search has started.
        search: async (view, query, limit, isCurrent) => {
            const matcher = searchMatcher(textWalker, {
                defaultLocale: book.metadata?.language, matchCase: false, matchDiacritics: false, matchWholeWords: false,
            })
            const matches = []
            for (let index = 0; index < count; index++) {
                let pieces
                try {
                    pieces = await book.pageText(index)
                } catch (error) {
                    console.warn('Could not read a page\'s text', error)
                    continue
                }
                if (!isCurrent()) return null
                const doc = textDocument(pieces)
                const chapter = view.getProgressOf(index, null)?.tocItem?.label?.trim() || null
                for (const { range, excerpt } of matcher(doc, query)) {
                    if (matches.length >= limit) return { matches, isCapped: true }
                    const [start, length] = wordsSpan(doc, range)
                    if (!length) continue
                    matches.push({
                        cfi: matchPlace(index, start, length),
                        pre: excerpt.pre, match: excerpt.match, post: excerpt.post,
                        page: index + 1, pageLabel: labelOf(index), chapter,
                    })
                }
            }
            return { matches, isCapped: false }
        },
        // The words a search match's place leads to, in its page's text layer as drawn (`doc`), or
        // null for any other place.
        matchRange: (cfi, doc) => {
            const [, start, length] = WORDS.exec(cfi ?? '') ?? []
            const layer = doc?.querySelector('.textLayer')
            if (start === undefined || !layer) return null
            return rangeOfWords(doc, layer, Number(start), Number(length))
        },
        // The width over the height of the first page, which the app lays the book out by.
        pageAspect: book.pageAspect ?? null,
    }
}
