// A picture of a passage, to copy, save or share: QuotePicture.swift's rules and measures, drawn on a
// canvas. Measures are in units, of which a shape is `units` wide.
import { THEMES, FONTS, shade } from './look.js'
import { $, make, say, handOver } from './ui.js'

const SHAPES = {
    square: { width: 1080, height: 1080, units: 440 },
    tall: { width: 1080, height: 1350, units: 384 },
    wide: { width: 1920, height: 1080, units: 512 },
}
const MARGIN = 38, TITLE = 17, AUTHOR = 15, GAP = 16, LINE = 1.42
const AUTOMATIC = 36, SMALLEST = 14
const MOST_CHARACTERS = 3000

const tidy = text => (text ?? '').split(/\s+/).filter(Boolean).join(' ')
const isRightToLeft = text => /^[^\p{L}]*[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFF]/u.test(text)

// Words, or for a script without spaces the places a browser would break it.
const piecesOf = text => {
    if (!globalThis.Intl?.Segmenter || !/[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/.test(text)) return text.split(/(?<= )/)
    return [...new Intl.Segmenter(undefined, { granularity: 'word' }).segment(text)].map(({ segment }) => segment)
}
const wrap = (context, text, width) => {
    const lines = []
    let line = ''
    for (const piece of piecesOf(text)) {
        if (!line || context.measureText((line + piece).trimEnd()).width <= width) line += piece
        else { lines.push(line.trimEnd()); line = piece }
        // A word wider than the line is broken where it must be.
        while (context.measureText(line.trimEnd()).width > width && line.length > 1) {
            let end = line.length - 1
            while (end > 1 && context.measureText(line.slice(0, end)).width > width) end--
            lines.push(line.slice(0, end))
            line = line.slice(end)
        }
    }
    if (line.trim()) lines.push(line.trimEnd())
    return lines
}
const shorten = (context, text, width) => {
    if (context.measureText(text).width <= width) return text
    while (text && context.measureText(`${text}…`).width > width) text = text.slice(0, -1)
    return `${text.trimEnd()}…`
}

export const drawQuote = (canvas, quote, look) => {
    const shape = SHAPES[look.shape]
    const unit = shape.width / shape.units
    const { page, ink, soft } = THEMES[look.theme]
    const { family } = FONTS[look.font]
    canvas.width = shape.width
    canvas.height = shape.height
    const context = canvas.getContext('2d')
    context.fillStyle = page
    context.fillRect(0, 0, shape.width, shape.height)
    context.textBaseline = 'alphabetic'

    const inner = shape.width - 2 * MARGIN * unit
    const author = tidy(quote.author)
    const authorTop = shape.height - MARGIN * unit - (author ? AUTHOR * 1.3 * unit : 0)
    const titleTop = authorTop - TITLE * 1.25 * unit
    const top = MARGIN * unit
    const room = titleTop - GAP * unit - top

    const text = tidy(quote.text)
    const passage = text.slice(0, MOST_CHARACTERS)
    let size = look.size ?? AUTOMATIC, lines
    for (;; size = Math.max(SMALLEST, size * 0.95)) {
        context.font = `400 ${size * unit}px ${family}`
        lines = wrap(context, passage, inner)
        if (lines.length * size * unit * LINE <= room || size <= SMALLEST) break
    }
    const height = size * unit * LINE
    const fits = Math.max(1, Math.floor(room / height + 0.001))
    const isCut = lines.length > fits || passage.length < text.length
    if (isCut) {
        lines = lines.slice(0, fits)
        const last = lines.length - 1
        lines[last] = shorten(context, lines[last].replace(/[\s.,;:、。，；：…]+$/, '') + '…', inner)
        if (!lines[last].endsWith('…')) lines[last] += '…'
    }

    const draw = (words, font, fontSize, color, y, lineHeight, wash, fromRight) => {
        context.font = font
        const { width, fontBoundingBoxAscent: up, fontBoundingBoxDescent: down } = context.measureText(words)
        const x = fromRight ? shape.width - MARGIN * unit - width : MARGIN * unit
        if (wash) {
            context.save()
            context.globalAlpha = 0.3
            context.fillStyle = wash
            const from = Math.round(y), to = Math.round(y + lineHeight)
            context.fillRect(Math.round(x - 3 * unit), from, Math.round(width + 6 * unit), to - from)
            context.restore()
        }
        context.fillStyle = color
        context.direction = fromRight ? 'rtl' : 'ltr'
        context.textAlign = 'left'
        context.fillText(words, x, y + (lineHeight - (up + down)) / 2 + up)
    }
    const wash = look.isColored && quote.color ? shade(quote.color, look.theme) : null
    const start = top + (room - lines.length * height) / 2
    const fromRight = isRightToLeft(text)
    lines.forEach((line, i) => draw(line, `400 ${size * unit}px ${family}`, size * unit, ink, start + i * height, height, wash, fromRight))
    const titleFont = `600 ${TITLE * unit}px ${family}`, authorFont = `italic 400 ${AUTHOR * unit}px ${family}`
    context.font = titleFont
    draw(shorten(context, tidy(quote.title), inner), titleFont, TITLE * unit, ink, titleTop, TITLE * 1.25 * unit)
    if (author) {
        context.font = authorFont
        draw(shorten(context, author, inner), authorFont, AUTHOR * unit, soft, authorTop, AUTHOR * 1.3 * unit)
    }
    return { size, isCut }
}

export const quoteFileName = title => {
    const name = title.replace(/[\p{Cc}/\\:*?"<>|]/gu, ' ').split(' ').filter(Boolean).join(' ').replace(/^[. ]+/, '').slice(0, 100).trim()
    return name ? `${name} quote.png` : 'Quote.png'
}

// The sheet: the choices and the picture they make.
const choice = { shape: 'square', size: null, isColored: true }
export const showQuote = async (quote, theme, font) => {
    const canvas = $('picture').querySelector('canvas')
    Object.assign(choice, { theme, font, size: null })
    const update = async () => {
        await Promise.all(['400', '600', 'italic 400'].map(style => document.fonts.load(`${style} 20px ${FONTS[choice.font].family}`).catch(() => {})))
        const { size, isCut } = drawQuote(canvas, quote, choice)
        $('quote-size').value = size
        $('cut').hidden = !isCut
        for (const [group, value] of [['quote-themes', choice.theme], ['quote-shapes', choice.shape], ['quote-fonts', choice.font]])
            for (const button of $(group).children) button.setAttribute('aria-pressed', String(button.dataset.value === value))
        // Made ahead, as copying and sharing have to start straight from the click.
        canvas.toBlob(blob => { picture = blob })
    }
    let picture = null
    $('quote-fonts').replaceChildren(...Object.entries(FONTS).map(([id, { name }]) => {
        const button = make('button', {}, name)
        button.dataset.value = id
        return button
    }))
    for (const [group, key] of [['quote-themes', 'theme'], ['quote-shapes', 'shape'], ['quote-fonts', 'font']])
        $(group).onclick = event => {
            const { value } = event.target.dataset
            if (value) { choice[key] = value; update() }
        }
    $('quote-size').oninput = () => { choice.size = Number($('quote-size').value); update() }
    $('quote-colored').hidden = !quote.color
    const box = $('quote-colored').querySelector('input')
    box.checked = choice.isColored
    box.onchange = () => { choice.isColored = box.checked; update() }
    $('quote-copy').onclick = async () => {
        try {
            await navigator.clipboard.write([new ClipboardItem({ 'image/png': picture })])
            say('Picture copied')
            $('quote').close()
        } catch (error) {
            console.warn(error)
            say('This browser can\'t copy pictures. Save it instead.')
        }
    }
    $('quote-save').onclick = () => handOver(new File([picture], quoteFileName(quote.title), { type: 'image/png' }))
    await update()
    $('quote').showModal()
}
