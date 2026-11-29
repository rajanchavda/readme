// PDF, through foliate's own pdf.js over PDF.js 5.5.207. The format adapter for bridge.js (see
// docs/formats.md). foliate's pdf.js, and PDF.js with it, load only when a PDF opens, so an EPUB never
// pays for them. The reading rules (places, pages, search) come in Phase 3 of the PDF plan.

export const id = 'pdf'
export const layout = 'fixed'
export const extension = 'pdf'
export const mimeType = 'application/pdf'
export const capabilities = Object.freeze({
    search: true, highlights: true, textSettings: false, zoom: true, timeLeft: false, spreads: true,
})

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
    return { book }
}
