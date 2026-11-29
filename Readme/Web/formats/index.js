// The formats the reader opens, each an adapter module (see formats/epub.js and docs/formats.md).
// The first whose `sniff` says yes to a book's first bytes opens it.
import * as epub from './epub.js'
import * as pdf from './pdf.js'

const adapters = [epub, pdf]

// Adapters from outside the bundle, such as the tests' own format, pushed onto this array by a
// script that runs before the reader page's modules.
for (const adapter of globalThis.readmeFormatQueue ?? []) adapters.push(adapter)

// The adapter for `blob`, from its first bytes, or null if no format knows them.
export const formatOf = async blob => {
    const size = Math.max(...adapters.map(adapter => adapter.headerSize ?? 0))
    const bytes = new Uint8Array(await blob.slice(0, size).arrayBuffer())
    return adapters.find(adapter => adapter.sniff(bytes)) ?? null
}
