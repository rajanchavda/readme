// How a book looks: the reader's choices, the style sheet they make, and how wide the book is. The rules
// are ReadingCSS.swift's, SpreadLayout.swift's and BookFrame.swift's.
export const THEMES = {
    paper: { page: '#F8F5EE', ink: '#2B261F', soft: '#8A7C66', desk: '#3A332C', spine: '70, 50, 25', ribbon: '#B03A33' },
    sepia: { page: '#EFE0C4', ink: '#33291B', soft: '#8D7650', desk: '#4A3A28', spine: '80, 50, 15', ribbon: '#A3392B' },
    night: { page: '#26272A', ink: '#BDB9AF', soft: '#6F6D66', desk: '#17181A', spine: '0, 0, 0', ribbon: '#B5534B' },
}
// Each colour's shade on each theme's page (HighlightColor.swift).
export const HIGHLIGHTS = {
    yellow: { paper: '#f2c744', sepia: '#e39a00', night: '#d9a63a' },
    green: { paper: '#4fb36a', sepia: '#3f9e58', night: '#4fae6a' },
    blue: { paper: '#3d8fd1', sepia: '#3a86c8', night: '#4a9be0' },
    pink: { paper: '#e8618c', sepia: '#d9487a', night: '#e0668f' },
}
export const FLASH = { paper: '#8a5cd6', sepia: '#8a5cd6', night: '#a884e8' }
export const shade = (color, theme = resolvedTheme()) => (HIGHLIGHTS[color] ?? HIGHLIGHTS.yellow)[theme]

const hasNewYork = /Mac|iPhone|iPad/.test(navigator.platform)
export const FONTS = {
    ebGaramond: { name: 'EB Garamond', family: '"EB Garamond", Georgia, serif', width: 0.365 },
    literata: { name: 'Literata', family: '"Literata", Georgia, serif', width: 0.458 },
    // New York is Apple's own, and other devices have their own serif in its place.
    newYork: { name: hasNewYork ? 'New York' : 'System', family: 'ui-serif, "New York", Georgia, serif', width: 0.448 },
}
export const LINES = { narrow: 45, regular: 52, wide: 60 }
export const SIZES = { min: 12, max: 40, step: 2 }

const saved = (() => {
    try { return JSON.parse(localStorage.getItem('look')) ?? {} } catch { return {} }
})()
// A phone scrolls unless its reader has chosen pages, and anything bigger turns pages unless they've
// chosen to scroll. By the screen, not the window, so a small window on a computer isn't a phone.
const isPhoneScreen = Math.min(screen.width, screen.height) < 500
export const look = {
    theme: saved.theme === 'auto' || Object.hasOwn(THEMES, saved.theme) ? saved.theme : 'auto',
    size: saved.size >= SIZES.min && saved.size <= SIZES.max ? saved.size : 20,
    font: Object.hasOwn(FONTS, saved.font) ? saved.font : 'ebGaramond',
    line: Object.hasOwn(LINES, saved.line) ? saved.line : 'regular',
    // Null until it's chosen. `flow` is what the first versions saved, and there 'pages' says nothing, as
    // it was saved along with any other choice.
    chosenFlow: ['pages', 'scroll'].includes(saved.chosenFlow) ? saved.chosenFlow : saved.flow === 'scroll' ? 'scroll' : null,
    get flow() { return this.chosenFlow ?? (isPhoneScreen ? 'scroll' : 'pages') },
}
export const saveLook = () => {
    const { flow, ...choices } = look
    try { localStorage.setItem('look', JSON.stringify(choices)) } catch (error) { console.warn(error) }
}

export const dark = matchMedia('(prefers-color-scheme: dark)')
export const resolvedTheme = () => look.theme === 'auto' ? dark.matches ? 'night' : 'paper' : look.theme

export const columnWidth = () => LINES[look.line] * FONTS[look.font].width * look.size
const holding = columns => Math.ceil(columnWidth() / (0.93 / columns - 0.07)) + 1

// Where the book lies in a window `width` by `height`, less `insets`, and how many pages go across. A
// phone's page fills the window; anything bigger has the book on a desk, as the Mac and Windows apps do.
export const bookFrame = (width, height, insets, { pageAspect, isZoomed, isFullscreen } = {}) => {
    const isPhone = Math.min(width, height) < 500
    const margin = isPhone ? 0 : isFullscreen ? Math.round(Math.min(width, height) * 0.03) : 34
    const area = {
        x: insets.left + margin, y: insets.top + margin,
        width: Math.max(0, width - insets.left - insets.right - 2 * margin),
        height: Math.max(0, height - insets.top - insets.bottom - 2 * margin),
    }
    const centred = (wide, columns) => ({
        ...area, columns, width: wide, x: Math.round(area.x + (area.width - wide) / 2), isPhone,
    })
    if (look.flow === 'scroll') return centred(isPhone ? area.width : Math.min(area.width, pageAspect ? 1000 : Math.max(680, holding(1))), 1)
    if (pageAspect) {
        const columns = Math.min(area.height, area.width / (2 * pageAspect)) >= 0.6 * area.height ? 2 : 1
        return centred(isZoomed || isPhone ? area.width : Math.min(area.width, Math.round(columns * pageAspect * area.height)), columns)
    }
    const spread = isPhone ? area.width : Math.min(area.width, Math.max(isFullscreen ? 1500 : 980, holding(2)))
    const columns = area.height <= area.width && spread * 0.93 / 2 - spread * 0.07 >= columnWidth() ? 2 : 1
    if (columns === 2 || isPhone) return centred(spread, columns)
    return centred(Math.min(area.width, Math.max(isFullscreen ? 747 : 560, holding(1))), 1)
}

// The fonts as blobs, because a chapter's own page may not be served by the service worker offline.
const FILES = {
    ebGaramond: ['EB Garamond', '400 800', 'EBGaramond.ttf', 'EBGaramond-Italic.ttf'],
    literata: ['Literata', '200 900', 'Literata.ttf', 'Literata-Italic.ttf'],
}
const faces = new Map()
const loadFaces = async font => {
    const [family, weights, ...files] = FILES[font]
    const rules = await Promise.all(files.map(async (file, index) => {
        const response = await fetch(new URL(`../Readme/Web/fonts/${file}`, import.meta.url))
        if (!response.ok) throw new Error(`No font ${file}`)
        const url = URL.createObjectURL(await response.blob())
        return `@font-face { font-family: "${family}"; src: url("${url}"); font-style: ${index ? 'italic' : 'normal'}; font-weight: ${weights}; font-display: block; }`
    }))
    return rules.join('\n')
}
const facesOf = font => {
    if (!FILES[font]) return ''
    if (!faces.has(font)) faces.set(font, loadFaces(font).catch(error => {
        console.warn(error)
        faces.delete(font)
        return ''
    }))
    return faces.get(font)
}

export const readingCSS = async () => {
    const { page, ink, soft } = THEMES[resolvedTheme()]
    const text = 'p, li, blockquote, dd, dt, td, th, div, span, a, em, i, b, strong, cite, q, small, h1, h2, h3, h4, h5, h6'
    return `${await facesOf(look.font)}
        html { -webkit-text-size-adjust: 100% !important; text-size-adjust: 100% !important; -webkit-tap-highlight-color: transparent; }
        html, body { background: ${page} !important; color: ${ink} !important; }
        body {
            font-family: ${FONTS[look.font].family} !important;
            font-size: ${look.size}px !important;
            line-height: 1.55 !important;
            hyphens: auto; -webkit-hyphens: auto;
        }
        body :is(${text}) { font-family: inherit !important; line-height: 1.55 !important; color: ${ink} !important; }
        body :is(p, li, blockquote, dd) { text-align: justify; }
        body, body * { overflow-wrap: anywhere !important; word-break: normal !important; max-inline-size: 100% !important; }
        body :is(table, td, th, col, colgroup) { width: auto !important; }
        body * { text-wrap-mode: wrap !important; }
        body pre { white-space: break-spaces !important; }
        @supports not (text-wrap-mode: wrap) { body *:not(pre, pre *) { white-space: normal !important; } }
        ::selection { background: ${soft}66; }`
}
