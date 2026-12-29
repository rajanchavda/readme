// The `.readmelibrary` file, which carries books and what was done in them between Readmes on any
// device: docs/readmelibrary-format.md is the contract. A zip with every entry stored.
const LOCAL = 0x04034b50, CENTRAL = 0x02014b50, END = 0x06054b50
const ID = /^[0-9a-f]{64}$/
const MOST_JSON = 64 * 2 ** 20
const FORMATS = { epub: 'book.epub', pdf: 'book.pdf' }

const TABLE = Uint32Array.from({ length: 256 }, (_, n) => {
    for (let bit = 0; bit < 8; bit++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1
    return n
})
const checksum = async blob => {
    let crc = 0xffffffff
    // In pieces, so a big book is never held whole.
    for (let from = 0; from < blob.size; from += 2 ** 22) {
        const bytes = new Uint8Array(await blob.slice(from, from + 2 ** 22).arrayBuffer())
        for (let i = 0; i < bytes.length; i++) crc = TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8)
    }
    return (crc ^ 0xffffffff) >>> 0
}

const zip = async entries => {
    const parts = [], central = []
    let offset = 0
    const date = new Date()
    const time = date.getHours() << 11 | date.getMinutes() << 5 | date.getSeconds() >> 1
    const day = date.getFullYear() - 1980 << 9 | date.getMonth() + 1 << 5 | date.getDate()
    for (const [name, blob] of entries) {
        const nameBytes = new TextEncoder().encode(name)
        const crc = await checksum(blob)
        // What the two headers share, from the version needed on.
        const shared = new DataView(new ArrayBuffer(26))
        ;[[0, 20], [2, 0x0800], [4, 0], [6, time], [8, day]].forEach(([at, value]) => shared.setUint16(at, value, true))
        ;[[10, crc], [14, blob.size], [18, blob.size]].forEach(([at, value]) => shared.setUint32(at, value, true))
        shared.setUint16(22, nameBytes.length, true)
        const signature = new DataView(new ArrayBuffer(4))
        signature.setUint32(0, LOCAL, true)
        parts.push(signature, shared, nameBytes, blob)
        const start = new DataView(new ArrayBuffer(6)), rest = new DataView(new ArrayBuffer(14))
        start.setUint32(0, CENTRAL, true)
        start.setUint16(4, 20, true)
        rest.setUint32(10, offset, true)
        central.push(start, shared, rest, nameBytes)
        offset += 30 + nameBytes.length + blob.size
        if (offset > 0xffffffff) throw new Error('These books are more than 4 GB together. Export them in smaller groups.')
    }
    const size = central.reduce((sum, part) => sum + part.byteLength, 0)
    const end = new DataView(new ArrayBuffer(22))
    end.setUint32(0, END, true)
    end.setUint16(8, entries.length, true)
    end.setUint16(10, entries.length, true)
    end.setUint32(12, size, true)
    end.setUint32(16, offset, true)
    return new Blob([...parts, ...central, end], { type: 'application/octet-stream' })
}

const unzip = async file => {
    const broken = () => new Error('This file isn\'t a Readme library.')
    const tail = await file.slice(Math.max(0, file.size - 65557)).arrayBuffer()
    const view = new DataView(tail)
    let at = tail.byteLength - 22
    while (at >= 0 && view.getUint32(at, true) !== END) at--
    if (at < 0) throw broken()
    const count = view.getUint16(at + 10, true), size = view.getUint32(at + 12, true), start = view.getUint32(at + 16, true)
    const directory = new DataView(await file.slice(start, start + size).arrayBuffer())
    const entries = new Map()
    let p = 0
    for (let i = 0; i < count; i++) {
        if (p + 46 > directory.byteLength || directory.getUint32(p, true) !== CENTRAL) throw broken()
        const lengths = [28, 30, 32].map(field => directory.getUint16(p + field, true))
        const name = new TextDecoder().decode(new Uint8Array(directory.buffer, p + 46, lengths[0]))
        entries.set(name, {
            method: directory.getUint16(p + 10, true), size: directory.getUint32(p + 20, true),
            offset: directory.getUint32(p + 42, true),
        })
        p += 46 + lengths[0] + lengths[1] + lengths[2]
    }
    const read = async name => {
        const entry = entries.get(name)
        if (!entry || entry.method !== 0) return null
        const header = new DataView(await file.slice(entry.offset, entry.offset + 30).arrayBuffer())
        if (header.byteLength < 30 || header.getUint32(0, true) !== LOCAL) return null
        const from = entry.offset + 30 + header.getUint16(26, true) + header.getUint16(28, true)
        return file.slice(from, from + entry.size)
    }
    const json = async name => {
        const blob = await read(name)
        if (!blob || blob.size > MOST_JSON) return null
        try { return JSON.parse(await blob.text()) } catch { return null }
    }
    return { entries, read, json }
}

// Dates are whole seconds, as the Mac's reader wants them.
const dateOf = time => time ? new Date(Math.floor(time / 1000) * 1000).toISOString().replace('.000Z', 'Z') : undefined
const timeOf = date => { const time = Date.parse(date ?? ''); return Number.isFinite(time) ? time : undefined }
const jsonBlob = value => new Blob([JSON.stringify(value)])

export const writeBundle = async (books, collections, fileOf) => {
    const entries = [], ids = []
    let missing = 0
    for (const book of books) {
        const file = await fileOf(book.id)
        if (!file) { missing++; continue }
        ids.push(book.id)
        const names = collections.filter(({ id }) => book.collectionIDs?.includes(id)).map(({ name }) => name)
        const folder = `books/${book.id}/`
        entries.push([`${folder}book.json`, jsonBlob({
            title: book.title, author: book.author ?? undefined, addedAt: dateOf(book.added), lastReadAt: dateOf(book.opened),
            pinnedAt: dateOf(book.pinnedAt), collections: names.length ? names : undefined, finishedAt: dateOf(book.finishedAt),
        })])
        entries.push([`${folder}highlights.json`, jsonBlob(book.highlights ?? [])])
        if (book.marker) entries.push([`${folder}marker.json`, jsonBlob({ ...book.marker, chapterTitle: book.marker.chapterTitle ?? undefined })])
        if (book.cfi) entries.push([`${folder}position.json`, jsonBlob({
            cfi: book.cfi, fraction: book.fraction ?? 0, chapterTitle: book.chapterTitle ?? undefined,
            chapterMinutesLeft: book.chapterMinutesLeft ?? 0, isAtStart: !!book.isAtStart, isAtEnd: !!book.isAtEnd,
            page: book.page ?? 1, pageCount: book.pageCount ?? 1,
        })])
        entries.push([folder + FORMATS[book.format], file])
    }
    if (!ids.length) throw new Error('There are no books to export.')
    const manifest = {
        formatVersion: books.some(book => ids.includes(book.id) && book.format !== 'epub') ? 2 : 1,
        exportedAt: dateOf(Date.now()), bookIDs: ids,
    }
    return { blob: await zip([['manifest.json', jsonBlob(manifest)], ...entries]), count: ids.length, missing }
}

// Opens a bundle and checks it whole. Answers its books' IDs and `contentsOf(id)`.
export const openBundle = async file => {
    const { entries, read, json } = await unzip(file)
    const manifest = await json('manifest.json')
    if (!Number.isInteger(manifest?.formatVersion) || !Array.isArray(manifest.bookIDs)) throw new Error('This file isn\'t a Readme library.')
    if (manifest.formatVersion > 2) throw new Error('This library was made by a newer Readme. Reload this app to update it.')
    const formatOf = id => Object.keys(FORMATS).find(format => entries.has(`books/${id}/${FORMATS[format]}`))
    for (const id of manifest.bookIDs)
        if (!ID.test(id) || !entries.has(`books/${id}/book.json`) || !formatOf(id)) throw new Error('This Readme library is damaged.')
    return {
        ids: manifest.bookIDs,
        contentsOf: async id => {
            const folder = `books/${id}/`
            const info = await json(`${folder}book.json`)
            if (typeof info?.title !== 'string') return null
            const [highlights, marker, position] = await Promise.all(['highlights', 'marker', 'position'].map(name => json(`${folder}${name}.json`)))
            const isPlace = place => typeof place?.cfi === 'string' && Number.isFinite(place.fraction)
            return {
                file: await read(folder + FORMATS[formatOf(id)]),
                title: info.title, author: info.author ?? null, collections: Array.isArray(info.collections) ? info.collections : [],
                added: timeOf(info.addedAt), opened: timeOf(info.lastReadAt), pinnedAt: timeOf(info.pinnedAt), finishedAt: timeOf(info.finishedAt),
                highlights: Array.isArray(highlights) ? highlights.filter(mark => isPlace(mark) && typeof mark.text === 'string' && typeof mark.id === 'string') : [],
                marker: isPlace(marker) ? marker : null,
                position: isPlace(position) ? position : null,
            }
        },
    }
}

const placeOf = ({ cfi, fraction, chapterTitle = null, chapterMinutesLeft = 0, isAtStart, isAtEnd, page, pageCount }) =>
    ({ cfi, fraction, chapterTitle, chapterMinutesLeft, isAtStart, isAtEnd, page, pageCount })

// What a book new here takes from the bundle.
export const changesForNew = ({ title, author, added, opened, pinnedAt, finishedAt, highlights, marker, position }) => ({
    title, author, added: added ?? Date.now(), opened, pinnedAt, finishedAt, highlights, marker, ...position ? placeOf(position) : {},
})
// What one here already does, by Combine: its highlights add up, the further place wins, and its own
// marker, pin and finish date stay.
export const changesForCombining = (book, { opened, finishedAt, highlights, marker, position }) => {
    const mine = book.highlights ?? []
    const all = [...mine, ...highlights.filter(mark => !mine.some(({ id, cfi }) => id === mark.id || cfi === mark.cfi))]
    return {
        highlights: all.sort((a, b) => a.fraction - b.fraction),
        marker: book.marker ?? marker, finishedAt: book.finishedAt ?? finishedAt,
        opened: Math.max(book.opened ?? 0, opened ?? 0) || undefined,
        ...position && (!book.cfi || position.fraction > book.fraction) ? placeOf(position) : {},
    }
}
