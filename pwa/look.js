// The text size and theme, and the style sheet they make: ReadingCSS.swift's and SpreadLayout.swift's
// rules, in EB Garamond alone for now.
export const PAGE_COLORS = { paper: '#F8F5EE', sepia: '#EFE0C4', night: '#26272A' }
const INKS = { paper: '#2B261F', sepia: '#33291B', night: '#BDB9AF' }
const SOFTS = { paper: '#8A7C66', sepia: '#8D7650', night: '#6F6D66' }
export const SIZES = { min: 14, max: 34, step: 2 }

const saved = (() => {
    try { return JSON.parse(localStorage.getItem('look')) ?? {} } catch { return {} }
})()
export const look = {
    theme: saved.theme in PAGE_COLORS ? saved.theme : 'paper',
    size: saved.size >= SIZES.min && saved.size <= SIZES.max ? saved.size : 20,
}
export const saveLook = () => {
    try { localStorage.setItem('look', JSON.stringify(look)) } catch (error) { console.warn(error) }
}
export const showTheme = () => {
    document.documentElement.dataset.theme = look.theme
    document.querySelector('meta[name="theme-color"]').content = PAGE_COLORS[look.theme]
}

export const columnWidth = () => 52 * 0.365 * look.size

// Two pages only if each holds a full line, or, for a PDF, if each still fills enough of the height.
export const columnsFor = (width, height, pageAspect) => {
    if (pageAspect) return Math.min(height, width / (2 * pageAspect)) >= 0.6 * height ? 2 : 1
    if (height > width) return 1
    return width * 0.93 / 2 - width * 0.07 >= columnWidth() ? 2 : 1
}

// The fonts as blobs, because a chapter's own page may not be served by the service worker offline.
const FONTS = { normal: 'EBGaramond.ttf', italic: 'EBGaramond-Italic.ttf' }
const fontFaces = Promise.all(Object.entries(FONTS).map(async ([style, file]) => {
    const response = await fetch(new URL(`../Readme/Web/fonts/${file}`, import.meta.url))
    if (!response.ok) return ''
    const url = URL.createObjectURL(await response.blob())
    return `@font-face { font-family: "EB Garamond"; src: url("${url}"); font-style: ${style}; font-weight: 400 800; font-display: block; }`
})).then(faces => faces.join('\n')).catch(() => '')

export const readingCSS = async () => {
    const page = PAGE_COLORS[look.theme], ink = INKS[look.theme]
    const text = 'p, li, blockquote, dd, dt, td, th, div, span, a, em, i, b, strong, cite, q, small, h1, h2, h3, h4, h5, h6'
    return `${await fontFaces}
        html { -webkit-text-size-adjust: 100% !important; }
        html, body { background: ${page} !important; color: ${ink} !important; }
        body {
            font-family: "EB Garamond", Georgia, serif !important;
            font-size: ${look.size}px !important;
            line-height: 1.5 !important;
            hyphens: auto; -webkit-hyphens: auto;
        }
        body :is(${text}) { font-family: inherit !important; line-height: 1.5 !important; color: ${ink} !important; }
        body :is(p, li, blockquote, dd) { text-align: justify; }
        body, body * { overflow-wrap: anywhere !important; word-break: normal !important; max-inline-size: 100% !important; }
        body :is(table, td, th, col, colgroup) { width: auto !important; }
        body * { text-wrap-mode: wrap !important; }
        body pre { white-space: break-spaces !important; }
        @supports not (text-wrap-mode: wrap) { body *:not(pre, pre *) { white-space: normal !important; } }
        ::selection { background: ${SOFTS[look.theme]}66; }`
}
