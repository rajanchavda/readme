// PDF, through foliate's own pdf.js over PDF.js 5.5.207. The format adapter for bridge.js (see
// docs/formats.md). foliate's pdf.js, and PDF.js with it, load only when a PDF opens, so an EPUB never
// pays for them.
//
// A PDF's pages are its own: page n is the nth page of the file, one location each, and the place
// kept for it (the `cfi` field the app stores) is foliate's locator for that page, `epubcfi(/6/2n)`.

export const id = 'pdf'
export const layout = 'fixed'
export const extension = 'pdf'
export const mimeType = 'application/pdf'
// No search until Phase 5 of the PDF plan brings it, so Find is off for a PDF rather than finding nothing.
export const capabilities = Object.freeze({
    search: false, highlights: true, textSettings: false, zoom: true, timeLeft: false, spreads: true,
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

    return {
        book,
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
        // Search comes in Phase 5 of the PDF plan; until then `capabilities.search` keeps Find off.
        search: async () => ({ matches: [], isCapped: false }),
        // The width over the height of the first page, which the app lays the book out by.
        pageAspect: book.pageAspect ?? null,
    }
}
