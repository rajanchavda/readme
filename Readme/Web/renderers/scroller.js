// <readme-scroller>: a book as one long scroll, every section or fixed page under the last. It has the
// interface of foliate's own renderers (foliate/paginator.js and fixed-layout.js), so foliate's view and
// bridge.js use it as they do those. Only what's near the view is loaded; the rest holds its place with
// a height, guessed until it's been laid out.
import { getVisibleRange } from '../foliate/paginator.js'

// How far past the view, in view heights, sections are loaded and kept.
const LOAD_REACH = 1.25
const KEEP_REACH = 4
const SCROLL_END_MS = 120
// Before any section has been laid out: its height for each byte of it, at a phone's width.
const PIXELS_PER_BYTE = 0.6
const PAGE_GAP = 10
const WIDEST_PAGE = 1000
const READING_LINE = 24

const setImportant = (element, styles) => {
    for (const [name, value] of Object.entries(styles)) element.style.setProperty(name, value, 'important')
}

const viewportOf = (doc, fallback) => {
    const numbers = text => Object.fromEntries((text ?? '').split(/[,;\s]+/).map(pair => pair.split('=')))
    const box = doc.documentElement.getAttribute('viewBox')?.split(/[\s,]+/)
    const meta = numbers(doc.querySelector('meta[name="viewport"]')?.getAttribute('content'))
    const found = box ? { width: box[2], height: box[3] } : meta.width ? meta
        : typeof fallback === 'string' ? numbers(fallback) : fallback ?? {}
    const image = doc.querySelector('img')
    return {
        width: parseFloat(found.width) || image?.naturalWidth || 1000,
        height: parseFloat(found.height) || image?.naturalHeight || 1414,
    }
}

class Scroller extends HTMLElement {
    static observedAttributes = ['gap', 'max-inline-size']
    #root = this.attachShadow({ mode: 'closed' })
    #parts = []
    #css = ''
    #index = -1
    #zoom = 1
    #perByte = PIXELS_PER_BYTE
    #scrollTimer
    #renderQueued = false
    #moving = 0
    #width = 0
    #drawings = new Set()
    #observer = new ResizeObserver(() => this.render())

    constructor() {
        super()
        const sheet = document.createElement('style')
        sheet.textContent = `
            :host { display: block; position: relative; width: 100%; height: 100%; overflow: auto; overflow-anchor: none;
                overscroll-behavior: contain; -webkit-overflow-scrolling: touch; }
            .part { position: relative; margin: 0 auto; overflow: hidden; }
            .part.skipped { display: none; }
            iframe { display: block; border: 0; width: 100%; height: 100%; }`
        this.#root.append(sheet)
        this.addEventListener('scroll', () => {
            this.#load()
            clearTimeout(this.#scrollTimer)
            this.#scrollTimer = setTimeout(() => { if (!this.#moving) this.#report('scroll') }, SCROLL_END_MS)
        }, { passive: true })
    }
    attributeChangedCallback() {
        // The gap and the width come one after the other, for one layout.
        if (this.#renderQueued) return
        this.#renderQueued = true
        queueMicrotask(() => { this.#renderQueued = false; this.render() })
    }
    open(book) {
        this.book = book
        this.isFixed = book.rendition?.layout === 'pre-paginated'
        this.#parts = book.sections.map((section, index) => {
            const element = document.createElement('div')
            element.className = section.linear === 'no' ? 'part skipped' : 'part'
            this.#root.append(element)
            return { index, section, element, height: 0, state: 'empty', size: null }
        })
        this.#observer.observe(this)
    }
    destroy() {
        this.#observer.disconnect()
        for (const part of this.#parts) this.#unload(part)
    }

    // MARK: Sizes

    get zoom() { return this.#zoom }
    get #pageWidth() { return Math.min(this.clientWidth, WIDEST_PAGE) * this.#zoom }
    // The width beside the text, as bridge.js shares it out for one column (`spread`).
    get #gap() {
        const share = parseFloat(this.getAttribute('gap')) / 100
        return share > 0 && share < 1 ? share / (1 - share) * this.clientWidth : this.clientWidth * 0.08
    }
    #setHeight(part, height) {
        height = Math.ceil(height)
        if (height === part.height) return
        // A part above the view that turns out taller or shorter mustn't move what's being read.
        const top = part.element.offsetTop
        const isAbove = top + part.height <= this.scrollTop + 1
        const change = height - part.height
        part.height = height
        part.element.style.height = `${height}px`
        if (isAbove && change && part.element.offsetParent !== null) this.scrollTop += change
    }
    #guess(part) {
        if (this.isFixed) {
            const known = part.size ?? this.#parts.find(other => other.size)?.size
            const aspect = known ? known.width / known.height : this.book.pageAspect || 0.707
            return this.#pageWidth / aspect
        }
        return Math.max(80, (part.section.size ?? 0) * this.#perByte)
    }
    // Lays everything out again: loaded parts at once, and the rest by guess.
    render() {
        if (!this.book || !this.clientWidth) return Promise.resolve()
        const first = this.#index < 0
        const { index, offset } = this.#spot()
        this.#width = this.clientWidth
        for (const part of this.#parts) {
            if (this.isFixed) Object.assign(part.element.style, { width: `${this.#pageWidth}px`, marginBottom: `${PAGE_GAP}px` })
            if (part.state === 'ready') this.#layOut(part)
            else this.#setHeight(part, this.#guess(part))
        }
        if (!first) this.#putAt(index, offset)
        this.#load()
        return this.rendered
    }
    async setZoom(zoom) {
        const across = (this.scrollLeft + this.clientWidth / 2) / this.scrollWidth
        this.#zoom = this.isFixed ? zoom : 1
        this.render()
        this.scrollLeft = across * this.scrollWidth - this.clientWidth / 2
        await this.rendered
    }
    get rendered() { return Promise.allSettled([...this.#drawings]).then(() => {}) }

    // The part at the top of the view, and how far down it the view starts, as a share of its height.
    #spot() {
        const line = this.scrollTop + (this.isFixed ? this.clientHeight / 3 : READING_LINE)
        const parts = this.#parts.filter(part => part.element.offsetParent !== null || !part.element.classList.contains('skipped'))
        const part = parts.findLast(part => part.element.offsetTop <= line) ?? parts[0]
        if (!part) return { index: 0, offset: 0 }
        return { index: part.index, offset: part.height ? (this.scrollTop - part.element.offsetTop) / part.height : 0 }
    }
    #putAt(index, offset) {
        const part = this.#parts[index]
        this.scrollTop = part.element.offsetTop + offset * part.height
    }

    // MARK: Loading

    #near(part, reach) {
        const { clientHeight: height, scrollTop: top } = this
        const { offsetTop } = part.element
        return offsetTop < top + height * (1 + reach) && offsetTop + part.height > top - height * reach
    }
    #load() {
        for (const part of this.#parts) {
            if (part.element.classList.contains('skipped')) continue
            if (part.state === 'empty' && this.#near(part, LOAD_REACH)) this.#loadPart(part)
            else if (part.state === 'ready' && part.index !== this.#index && !this.#near(part, KEEP_REACH)) this.#unload(part)
        }
    }
    #loadPart(part) {
        if (part.state !== 'empty') return part.loading
        part.state = 'loading'
        part.loading = this.#fill(part).catch(error => {
            console.warn(`Failed to load section ${part.index}`, error)
            part.state = 'failed'
        })
        return part.loading
    }
    async #fill(part) {
        const loaded = await part.section.load()
        const src = typeof loaded === 'string' ? loaded : loaded?.src
        if (!src) { part.state = 'failed'; return }
        part.onZoom = typeof loaded === 'string' ? null : loaded.onZoom
        const iframe = document.createElement('iframe')
        // `allow-scripts` as foliate's own renderers have it, for a WebKit bug. The page's policy blocks them.
        iframe.setAttribute('sandbox', 'allow-same-origin allow-scripts')
        iframe.setAttribute('scrolling', 'no')
        iframe.setAttribute('part', 'filter')
        part.element.append(iframe)
        await new Promise(resolve => {
            iframe.addEventListener('load', resolve, { once: true })
            iframe.src = src
        })
        const doc = iframe.contentDocument
        Object.assign(part, { iframe, doc })
        if (!this.isFixed) {
            part.style = doc.createElement('style')
            part.style.textContent = this.#css
            ;(doc.head ?? doc.documentElement).append(part.style)
        } else part.size = viewportOf(doc, this.book.rendition?.viewport)
        this.dispatchEvent(new CustomEvent('load', { detail: { doc, index: part.index } }))
        part.state = 'ready'
        this.#layOut(part)
        this.dispatchEvent(new CustomEvent('create-overlayer', { detail: {
            doc, index: part.index,
            attach: overlayer => {
                part.overlayer = overlayer
                part.element.append(overlayer.element)
                this.#fitOverlay(part)
            },
        } }))
        // foliate announces the overlay before it's attached, when nothing can be drawn on it yet.
        if (!part.onZoom) this.#redrawOverlay(part)
        if (!this.isFixed) {
            part.observer = new ResizeObserver(() => this.#measure(part))
            part.observer.observe(doc.body)
            await Promise.race([doc.fonts.ready, new Promise(resolve => setTimeout(resolve, 1500))])
            this.#measure(part)
        }
    }
    #unload(part) {
        if (part.state !== 'ready') return
        part.observer?.disconnect()
        part.iframe.remove()
        part.overlayer?.element.remove()
        part.section.unload?.()
        Object.assign(part, { state: 'empty', iframe: null, doc: null, overlayer: null, observer: null, style: null, onZoom: null })
    }
    #redrawOverlay(part) {
        const waits = []
        this.dispatchEvent(new CustomEvent('redraw-overlayer', {
            detail: { index: part.index, overlayer: part.overlayer, waits },
        }))
        return Promise.allSettled(waits)
    }
    #layOut(part) {
        const { doc, iframe } = part
        if (this.isFixed) {
            const { width, height } = part.size
            const scale = this.#pageWidth / width
            if (part.scale === scale && part.drawnIn === doc) return
            Object.assign(part, { scale, drawnIn: doc })
            this.#setHeight(part, height * scale)
            if (part.onZoom) {
                const drawing = Promise.resolve(part.onZoom({ doc, scale })).then(isDrawn => {
                    if (isDrawn !== false && part.doc === doc) return this.#redrawOverlay(part)
                }).catch(error => console.warn(error)).finally(() => this.#drawings.delete(drawing))
                this.#drawings.add(drawing)
            } else Object.assign(iframe.style, {
                width: `${width}px`, height: `${height}px`, transform: `scale(${scale})`, transformOrigin: 'top left',
            })
            this.#fitOverlay(part)
            return
        }
        const gap = this.#gap
        setImportant(doc.documentElement, {
            'box-sizing': 'border-box', 'display': 'flow-root', 'padding': `32px ${gap / 2}px`, 'margin': '0',
            'width': 'auto', 'height': 'auto', 'min-height': '0', 'max-height': 'none', 'max-width': 'none',
            'overflow': 'hidden', 'position': 'static', 'overflow-wrap': 'break-word', 'column-width': 'auto',
        })
        setImportant(doc.body, {
            'margin': '0', 'padding-inline': '0', 'width': 'auto', 'height': 'auto', 'min-height': '0',
            'max-width': 'none', 'max-height': 'none',
        })
        for (const image of doc.body.querySelectorAll('img, svg, video')) setImportant(image, {
            'max-height': `${Math.round(this.clientHeight * 0.9)}px`, 'max-width': '100%', 'object-fit': 'contain',
        })
        this.#measure(part)
    }
    #measure(part) {
        if (part.state !== 'ready' || !part.doc?.body) return
        const { height } = part.doc.documentElement.getBoundingClientRect()
        if (!height) return
        this.#setHeight(part, height)
        if (part.section.size > 2000) this.#perByte = height / part.section.size
        this.#fitOverlay(part)
        this.#load()
    }
    #fitOverlay({ overlayer, onZoom, size, scale }) {
        if (!overlayer) return
        if (this.isFixed && !onZoom) Object.assign(overlayer.element.style, {
            width: `${size.width}px`, height: `${size.height}px`, transform: `scale(${scale})`, transformOrigin: 'top left',
        })
        overlayer.redraw()
    }

    // MARK: Moving

    async goTo(target) {
        const { index, anchor } = await target ?? {}
        const part = this.#parts[index]
        if (!part) return
        this.#moving++
        try {
            part.element.classList.remove('skipped')
            await (part.state === 'empty' ? this.#loadPart(part) : part.loading)
            const place = this.#placeOf(part, anchor)
            const put = () => {
                const y = this.#offsetOf(part, place)
                this.scrollTop = part.element.offsetTop + (y > 0 ? Math.max(0, y - READING_LINE) : 0)
            }
            this.#index = index
            put()
            this.#load()
            // What's just above may load taller or shorter than its guess, and is allowed for as it does.
            await Promise.all(this.#parts.filter(other => other.state === 'loading').map(other => other.loading))
            put()
        } finally {
            this.#moving--
        }
        this.#report('navigation')
    }
    #placeOf({ doc, index }, anchor) {
        if (typeof anchor !== 'function') return anchor
        // A place saved for a whole fixed page says nothing about where on it.
        try { return doc ? anchor(doc) : null } catch (error) {
            if (!this.isFixed) console.warn(`No such place in section ${index}`, error)
            return null
        }
    }
    #offsetOf(part, place) {
        if (typeof place === 'number') return place >= 1 ? Math.max(0, part.height - this.clientHeight + READING_LINE) : place * part.height
        const range = place?.startContainer?.nodeType === 1 && place.collapsed
            ? place.startContainer.childNodes[place.startOffset] ?? place.startContainer : place
        const rects = range?.getClientRects ? [...range.getClientRects()] : []
        const rect = rects.find(({ width, height }) => width > 0 && height > 0) ?? rects[0] ?? range?.getBoundingClientRect?.()
        if (!rect) return 0
        return rect.top * (this.isFixed && !part.onZoom ? part.scale : 1)
    }
    async #scrollBy(distance) {
        if (this.#index < 0) return this.goTo({ index: this.#parts.findIndex(part => part.section.linear !== 'no') })
        const before = this.scrollTop
        this.#moving++
        const isStill = matchMedia('(prefers-reduced-motion: reduce)').matches
        this.scrollBy({ top: distance, behavior: isStill ? 'instant' : 'smooth' })
        let last = NaN
        for (let i = 0; i < 40 && last !== this.scrollTop; i++) {
            last = this.scrollTop
            await new Promise(resolve => setTimeout(resolve, 60))
        }
        this.#moving--
        if (this.scrollTop !== before) this.#report('page')
    }
    next(distance) { return this.#scrollBy(distance ?? this.clientHeight * 0.88) }
    prev(distance) { return this.#scrollBy(-(distance ?? this.clientHeight * 0.88)) }
    get atStart() { return this.scrollTop <= 1 }
    get atEnd() {
        const last = this.#parts.findLast(part => !part.element.classList.contains('skipped'))
        return !!last && last.state !== 'empty' && last.state !== 'loading'
            && this.scrollTop + this.clientHeight >= this.scrollHeight - PAGE_GAP - 2
    }
    #report(reason) {
        if (!this.#parts.length || !this.clientHeight) return
        const { index } = this.#spot()
        const part = this.#parts[index]
        this.#index = index
        if (this.isFixed) return this.#relocate({ reason, range: null, index, fraction: 0, size: 1 })
        if (part.state !== 'ready') return
        const start = Math.max(0, this.scrollTop - part.element.offsetTop)
        const end = Math.min(part.height, start + this.clientHeight)
        const range = getVisibleRange(part.doc, start, end, ({ top, bottom }) => ({ left: top, right: bottom }))
        this.#relocate({ reason, range, index, fraction: start / part.height, size: Math.min(1, (end - start) / part.height) })
    }
    #relocate(detail) { this.dispatchEvent(new CustomEvent('relocate', { detail })) }

    // MARK: What's here

    indexesOnShow() {
        return this.#parts.filter(part => part.state === 'ready' && this.#near(part, 0)).map(part => part.index)
    }
    getContents() {
        const ready = this.#parts.filter(part => part.state === 'ready')
        // The section being read first, as bridge.js takes the first for the page on show.
        return ready.sort((a, b) => (b.index === this.#index) - (a.index === this.#index) || a.index - b.index)
            .map(({ doc, index, overlayer }) => ({ doc, index, overlayer }))
    }
    setStyles(css) {
        this.#css = css
        for (const part of this.#parts) if (part.style) {
            part.style.textContent = css
            part.doc.fonts.ready.then(() => this.#measure(part))
            this.#measure(part)
        }
    }
    focusView() { this.#parts[this.#index]?.doc?.defaultView.focus() }
}

customElements.define('readme-scroller', Scroller)
