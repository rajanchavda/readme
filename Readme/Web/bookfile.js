// The book the app serves at `url` (BookScheme on Mac and Windows), as the format adapter for it wants
// it: the whole file, or, for a format that `readsInRanges`, an object that reads parts of it as
// they're asked for, so a big PDF is never held whole. `?length` answers the file's size and
// `?from=a&to=b` its bytes a to b, half-open like `Blob.slice`.
import { formatOf } from './formats/index.js'

// Enough of the start of a book for every adapter's `sniff`.
const HEADER_BYTES = 4096

const withQuery = (url, query) => {
    const parsed = new URL(url)
    parsed.search = query
    return parsed.toString()
}

const fetchOK = async url => {
    const response = await fetch(url)
    if (!response.ok) throw new Error(`Could not read the book (${response.status})`)
    return response
}

// A File-like book of `size` bytes, read in ranges: what foliate's pdf.js asks of a file (`size`,
// and `slice(a, b).arrayBuffer()`).
const rangedFile = (url, size, name, type) => ({
    name, type, size,
    slice: (from = 0, to = size) => ({
        arrayBuffer: async () => (await fetchOK(withQuery(url, `from=${from}&to=${to}`))).arrayBuffer(),
    }),
})

// The format of the book at `url` and the file to open it from, or a thrown error for a file no
// format knows.
export const openBookFile = async url => {
    const size = Number(await (await fetchOK(withQuery(url, 'length'))).text())
    if (!Number.isFinite(size)) throw new Error('Could not read the book (no size)')
    const header = await (await fetchOK(withQuery(url, `from=0&to=${Math.min(size, HEADER_BYTES)}`))).blob()
    const format = await formatOf(header)
    if (!format) throw new Error('The file is not a book Readme can read')
    const name = `book.${format.extension}`
    if (format.readsInRanges) return { format, file: rangedFile(url, size, name, format.mimeType) }
    const blob = await (await fetchOK(url)).blob()
    return { format, file: new File([blob], name, { type: format.mimeType }) }
}
