const parseViewport = str => str
    ?.split(/[,;\s]/) // NOTE: technically, only the comma is valid
    ?.filter(x => x)
    ?.map(x => x.split('=').map(x => x.trim()))

const getViewport = (doc, viewport) => {
    // use `viewBox` for SVG
    if (doc.documentElement.localName === 'svg') {
        const [, , width, height] = doc.documentElement
            .getAttribute('viewBox')?.split(/\s/) ?? []
        return { width, height }
    }

    // get `viewport` `meta` element
    const meta = parseViewport(doc.querySelector('meta[name="viewport"]')
        ?.getAttribute('content'))
    if (meta) return Object.fromEntries(meta)

    // fallback to book's viewport
    if (typeof viewport === 'string') return parseViewport(viewport)
    if (viewport?.width && viewport.height) return viewport

    // if no viewport (possibly with image directly in spine), get image size
    const img = doc.querySelector('img')
    if (img) return { width: img.naturalWidth, height: img.naturalHeight }

    // just show *something*, i guess...
    console.warn(new Error('Missing viewport properties'))
    return { width: 1000, height: 2000 }
}

// Readme: the spine's shadow, as the app draws it (SpineShadow.swift): 32 points into each page, its
// colour's share at each stop, from the page side (0%) to the spine (100%).
const CREASE_REACH = 32
const CREASE_FALLOFF = [[0, 0], [37.5, 14], [62.5, 32], [81.25, 50], [100, 68]]

export class FixedLayout extends HTMLElement {
    static observedAttributes = ['zoom']
    #root = this.attachShadow({ mode: 'closed' })
    #observer = new ResizeObserver(() => this.#render())
    #spreads
    #index = -1
    defaultViewport
    spread
    #portrait = false
    #left
    #right
    #center
    #side
    #zoom
    constructor() {
        super()

        const sheet = new CSSStyleSheet()
        this.#root.adoptedStyleSheets = [sheet]
        // Readme: the pages are centred by their auto margins (see #render), not by
        // `justify-content`, which would cut off the left of a page zoomed wider than the view.
        sheet.replaceSync(`:host {
            width: 100%;
            height: 100%;
            display: flex;
            justify-content: flex-start;
            align-items: center;
            overflow: auto;
            scrollbar-width: none;
        }
        /* Readme: no scroll bars over a zoomed page, which would also take room from fit width. */
        :host::-webkit-scrollbar {
            display: none;
        }`)

        this.#observer.observe(this)
    }
    attributeChangedCallback(name, _, value) {
        switch (name) {
            case 'zoom':
                this.#zoom = value !== 'fit-width' && value !== 'fit-page'
                    ? parseFloat(value) : value
                this.#render()
                break
        }
    }
    async #createFrame({ index, src: srcOption }) {
        const srcOptionIsString = typeof srcOption === 'string'
        const src = srcOptionIsString ? srcOption : srcOption?.src
        const onZoom = srcOptionIsString ? null : srcOption?.onZoom
        const element = document.createElement('div')
        element.setAttribute('dir', 'ltr')
        const iframe = document.createElement('iframe')
        element.append(iframe)
        Object.assign(iframe.style, {
            border: '0',
            display: 'none',
            overflow: 'hidden',
        })
        // `allow-scripts` is needed for events because of WebKit bug
        // https://bugs.webkit.org/show_bug.cgi?id=218086
        iframe.setAttribute('sandbox', 'allow-same-origin allow-scripts')
        iframe.setAttribute('scrolling', 'no')
        iframe.setAttribute('part', 'filter')
        this.#root.append(element)
        if (!src) return { blank: true, element, iframe }
        return new Promise(resolve => {
            iframe.addEventListener('load', () => {
                const doc = iframe.contentDocument
                this.dispatchEvent(new CustomEvent('load', { detail: { doc, index } }))
                const { width, height } = getViewport(doc, this.defaultViewport)
                const frame = {
                    element, iframe, doc, index,
                    width: parseFloat(width),
                    height: parseFloat(height),
                    onZoom,
                }
                // Readme: each page has an overlayer over it for highlights, as each section of
                // a paginated book does, and a footer cell for its page number.
                element.style.position = 'relative'
                this.dispatchEvent(new CustomEvent('create-overlayer', {
                    detail: {
                        doc, index,
                        attach: overlayer => {
                            frame.overlayer = overlayer
                            element.append(overlayer.element)
                        },
                    },
                }))
                const foot = document.createElement('div')
                foot.setAttribute('part', 'foot')
                Object.assign(foot.style, {
                    position: 'absolute', insetInline: '0', bottom: '0',
                    padding: '0 1.4em 0.9em', font: '12px -apple-system, "Segoe UI", sans-serif',
                    pointerEvents: 'none',
                })
                element.append(foot)
                frame.foot = foot
                // Readme: the spine's shadow on this page's inner edge, for when the pages are
                // zoomed and pan, and the app's own shadow, which stays put, is hidden (#render).
                const crease = document.createElement('div')
                crease.setAttribute('part', 'crease')
                Object.assign(crease.style, {
                    position: 'absolute', top: '0', bottom: '0', width: `${CREASE_REACH}px`,
                    pointerEvents: 'none', display: 'none',
                })
                element.append(crease)
                frame.crease = crease
                resolve(frame)
            }, { once: true })
            iframe.src = src
        })
    }
    #render(side = this.#side) {
        if (!side) return
        const left = this.#left ?? {}
        const right = this.#center ?? this.#right ?? {}
        const target = side === 'left' ? left : right
        const { width, height } = this.getBoundingClientRect()
        const portrait = this.spread !== 'both' && this.spread !== 'portrait'
            && height > width
        this.#portrait = portrait
        const blankWidth = left.width ?? right.width ?? 0
        const blankHeight = left.height ?? right.height ?? 0

        // Readme: a number is a multiple of fit page (2 is twice the size that fits), rather than
        // of the page's own size, so the reader's zoom means the same in any window.
        const fitPage = (portrait || this.#center
            ? Math.min(
                width / (target.width ?? blankWidth),
                height / (target.height ?? blankHeight))
            : Math.min(
                width / ((left.width ?? blankWidth) + (right.width ?? blankWidth)),
                height / Math.max(
                    left.height ?? blankHeight,
                    right.height ?? blankHeight))) || 1
        const scale = typeof this.#zoom === 'number' && !isNaN(this.#zoom)
            ? this.#zoom * fitPage
            : (this.#zoom === 'fit-width'
                ? (portrait || this.#center
                    ? width / (target.width ?? blankWidth)
                    : width / ((left.width ?? blankWidth) + (right.width ?? blankWidth)))
                : fitPage
            ) || 1
        this.#scale = scale
        this.#fitPageScale = fitPage

        // Readme: the drawing each page's `onZoom` starts, which `rendered` waits for.
        const drawings = []
        const transform = frame => {
            let { element, iframe, width, height, blank, onZoom } = frame
            if (!iframe) return
            // Readme: a drawing makes the page's text anew (a PDF's text layer), so what's drawn
            // over it is found again in the new text, by the view, once it's there. `rendered`
            // waits for that too (the listeners' `waits`). A drawing a newer one took over, which
            // answers false, leaves its text part drawn, so that's left to the newer one. So is a
            // drawing of a page no longer on show: the same page on show now is another copy, whose
            // text may be part drawn.
            if (onZoom) drawings.push(Promise.resolve(onZoom({ doc: frame.iframe.contentDocument, scale }))
                .then(isDrawn => {
                    if (isDrawn === false || ![this.#left, this.#right, this.#center].includes(frame)) return
                    const waits = []
                    this.dispatchEvent(new CustomEvent('redraw-overlayer', {
                        detail: { index: frame.index, overlayer: frame.overlayer, waits },
                    }))
                    return Promise.allSettled(waits)
                }))
            const iframeScale = onZoom ? scale : 1
            Object.assign(iframe.style, {
                width: `${width * iframeScale}px`,
                height: `${height * iframeScale}px`,
                transform: onZoom ? 'none' : `scale(${scale})`,
                transformOrigin: 'top left',
                display: blank ? 'none' : 'block',
            })
            // Readme: a page drawn at its size (a PDF's) has its overlayer at that size; a page
            // scaled to fit (an EPUB's) has it scaled with the page, so marks land on its words.
            if (frame.overlayer) Object.assign(frame.overlayer.element.style, onZoom
                ? { width: '100%', height: '100%', transform: 'none' }
                : { width: `${width}px`, height: `${height}px`, transform: `scale(${scale})`, transformOrigin: 'top left' })
            Object.assign(element.style, {
                width: `${(width ?? blankWidth) * scale}px`,
                height: `${(height ?? blankHeight) * scale}px`,
                overflow: 'hidden',
                display: 'block',
                flexShrink: '0',
                marginBlock: 'auto',
            })
            if (portrait && frame !== target) {
                element.style.display = 'none'
            }
        }
        if (this.#center) {
            transform(this.#center)
        } else {
            transform(left)
            transform(right)
        }
        // Readme: the pages on show are centred by auto margins either side of them, which, unlike
        // `justify-content: center`, leave a page wider than the view scrollable to its left edge.
        const shown = [...this.#root.children].filter(element => element.style.display !== 'none')
        for (const element of this.#root.children) {
            element.style.marginLeft = element === shown[0] ? 'auto' : '0'
            element.style.marginRight = element === shown[shown.length - 1] ? 'auto' : '0'
        }
        // Readme: two pages side by side, zoomed past fit page (fit width included), draw the
        // spine's shadow on their inner edges, so it pans with them.
        const creased = !this.#center && !portrait && this.#zoom !== undefined && this.#zoom !== 'fit-page'
            && !(typeof this.#zoom === 'number' && !(this.#zoom > 1))
        for (const [frame, towards] of [[this.#left, 'right'], [this.#right, 'left']]) {
            const crease = frame?.crease
            if (!crease) continue
            Object.assign(crease.style, {
                display: creased ? 'block' : 'none',
                left: towards === 'left' ? '0' : 'auto',
                right: towards === 'right' ? '0' : 'auto',
                background: `linear-gradient(to ${towards}, ${CREASE_FALLOFF
                    .map(([at, share]) => `color-mix(in srgb, var(--readme-spine, transparent) ${share}%, transparent) ${at}%`)
                    .join(', ')})`,
            })
        }
        this.#rendered = Promise.allSettled(drawings).then(() => {})
    }
    // Readme: the scale the pages are drawn at, and the one that fits them, for `zoomFactor`.
    #scale = 1
    #fitPageScale = 1
    // Readme: how many times the size that fits the pages are drawn at (fit width is often more).
    get zoomFactor() {
        return this.#scale / this.#fitPageScale
    }
    // Readme: whether the pages are bigger than the view, so it scrolls to show the rest of them.
    get pans() {
        return this.scrollWidth > this.clientWidth + 1 || this.scrollHeight > this.clientHeight + 1
    }
    // Readme: settles once what's on show is drawn, each page's canvas and text included.
    #rendered = Promise.resolve()
    get rendered() {
        return this.#rendered
    }
    // Readme: lays out and draws again now. The resize observer does so too, but a hidden page runs
    // it late if at all.
    render() {
        this.#render()
        return this.#rendered
    }
    // Readme: the pages on show, in order, leaving out a blank side and a page portrait hides.
    #shownFrames() {
        const frames = this.#center ? [this.#center] : [this.#left, this.#right]
        return frames.filter(frame => frame?.iframe && !frame.blank
            && frame.element?.style?.display !== 'none')
    }
    // Readme: whether a turn stays inside the spread, showing its other page, as it does in portrait.
    #turnsWithin(forward) {
        if (this.#center || !this.#portrait) return false
        const frame = forward !== !!this.rtl ? this.#right : this.#left
        return !!frame?.iframe && !frame.blank && frame.element?.style?.display === 'none'
    }
    get atStart() {
        return this.#index <= 0 && !this.#turnsWithin(false)
    }
    get atEnd() {
        return !!this.#spreads && this.#index >= this.#spreads.length - 1 && !this.#turnsWithin(true)
    }
    // Readme: one footer cell under each page on show, for the page number.
    get feet() {
        return this.#shownFrames().map(frame => frame.foot).filter(Boolean)
    }
    // Readme: two pages a spread ('both') or one ('none'), keeping the page on show.
    async setSpread(spread) {
        if (spread === this.spread || !this.book) return
        const section = this.book.sections[this.index]
        this.spread = spread
        this.#spreads = this.#makeSpreads()
        this.#index = -1
        if (!section) return
        const { index, side } = this.getSpreadOf(section)
        await this.goToSpread(index, side, 'anchor')
    }
    async #showSpread({ left, right, center, side }) {
        // Readme: emptied, the view can't scroll, which loses where on zoomed pages it was.
        const { scrollLeft: across, scrollTop: down } = this
        this.#root.replaceChildren()
        this.#left = null
        this.#right = null
        this.#center = null
        if (center) {
            this.#center = await this.#createFrame(center)
            this.#side = 'center'
            this.#render()
        } else {
            this.#left = await this.#createFrame(left)
            this.#right = await this.#createFrame(right)
            this.#side = this.#left.blank ? 'right'
                : this.#right.blank ? 'left' : side
            this.#render()
        }
        // Readme: a new spread, zoomed, is shown where the last one was on its pages, so the reader
        // stays put and the fold a page turned over is where the new spread's is.
        this.scrollTop = down
        this.scrollLeft = across
        // Readme: a page whose highlights were announced (`create-overlayer`) before it was on show
        // couldn't have them drawn, as only the pages on show are drawn on. A PDF page draws them as
        // its drawing finishes (`redraw-overlayer` in #render); an EPUB's page, never drawn again,
        // has them now.
        for (const frame of [this.#center, this.#left, this.#right])
            if (frame?.overlayer && !frame.onZoom) this.dispatchEvent(new CustomEvent('redraw-overlayer', {
                detail: { index: frame.index, overlayer: frame.overlayer, waits: [] },
            }))
    }
    #goLeft() {
        if (this.#center || this.#left?.blank) return
        if (this.#portrait && this.#left?.element?.style?.display === 'none') {
            this.#side = 'left'
            this.#render()
            // Readme: kept where it was on the page, as a new spread is.
            this.#reportLocation('page')
            return true
        }
    }
    #goRight() {
        if (this.#center || this.#right?.blank) return
        if (this.#portrait && this.#right?.element?.style?.display === 'none') {
            this.#side = 'right'
            this.#render()
            // Readme: kept where it was on the page, as a new spread is.
            this.#reportLocation('page')
            return true
        }
    }
    open(book) {
        this.book = book
        const { rendition } = book
        this.spread = rendition?.spread
        this.defaultViewport = rendition?.viewport

        const rtl = book.dir === 'rtl'
        this.rtl = rtl
        this.#spreads = this.#makeSpreads()
    }
    // Readme: from `open`, so `setSpread` can make them again.
    #makeSpreads() {
        const { book } = this
        const rtl = this.rtl
        const ltr = !rtl
        if (this.spread === 'none')
            return book.sections.map(section => ({ center: section }))
        else return book.sections.reduce((arr, section, i) => {
            const last = arr[arr.length - 1]
            const { pageSpread } = section
            const newSpread = () => {
                const spread = {}
                arr.push(spread)
                return spread
            }
            if (pageSpread === 'center') {
                const spread = last.left || last.right ? newSpread() : last
                spread.center = section
            }
            else if (pageSpread === 'left') {
                const spread = last.center || last.left || ltr && i ? newSpread() : last
                spread.left = section
            }
            else if (pageSpread === 'right') {
                const spread = last.center || last.right || rtl && i ? newSpread() : last
                spread.right = section
            }
            else if (ltr) {
                if (last.center || last.right) newSpread().left = section
                else if (last.left || !i) last.right = section
                else last.left = section
            }
            else {
                if (last.center || last.left) newSpread().right = section
                else if (last.right || !i) last.left = section
                else last.right = section
            }
            return arr
        }, [{}])
    }
    get index() {
        const spread = this.#spreads?.[this.#index]
        if (!spread) return -1
        // Readme: a spread of two pages on show is where its first page is, whichever side was gone
        // to, so going back to it and on to it give the same place. Portrait shows one side.
        const first = this.rtl ? spread.right ?? spread.left : spread.left ?? spread.right
        const section = spread.center ?? (!this.#portrait ? first : this.#side === 'left'
            ? spread.left ?? spread.right : spread.right ?? spread.left)
        return this.book.sections.indexOf(section)
    }
    #reportLocation(reason) {
        this.dispatchEvent(new CustomEvent('relocate', { detail:
            { reason, range: null, index: this.index, fraction: 0, size: 1 } }))
    }
    getSpreadOf(section) {
        const spreads = this.#spreads
        for (let index = 0; index < spreads.length; index++) {
            const { left, right, center } = spreads[index]
            if (left === section) return { index, side: 'left' }
            if (right === section) return { index, side: 'right' }
            if (center === section) return { index, side: 'center' }
        }
    }
    async goToSpread(index, side, reason) {
        if (index < 0 || index > this.#spreads.length - 1) return
        if (index === this.#index) {
            this.#render(side)
            return
        }
        this.#index = index
        const spread = this.#spreads[index]
        if (spread.center) {
            const index = this.book.sections.indexOf(spread.center)
            const src = await spread.center?.load?.()
            await this.#showSpread({ center: { index, src } })
        } else {
            const indexL = this.book.sections.indexOf(spread.left)
            const indexR = this.book.sections.indexOf(spread.right)
            const srcL = await spread.left?.load?.()
            const srcR = await spread.right?.load?.()
            const left = { index: indexL, src: srcL }
            const right = { index: indexR, src: srcR }
            await this.#showSpread({ left, right, side })
        }
        this.#reportLocation(reason)
    }
    async select(target) {
        await this.goTo(target)
        // TODO
    }
    async goTo(target) {
        const { book } = this
        const resolved = await target
        const section = book.sections[resolved.index]
        if (!section) return
        const { index, side } = this.getSpreadOf(section)
        await this.goToSpread(index, side)
    }
    async next() {
        const s = this.rtl ? this.#goLeft() : this.#goRight()
        if (!s) return this.goToSpread(this.#index + 1, this.rtl ? 'right' : 'left', 'page')
    }
    async prev() {
        const s = this.rtl ? this.#goRight() : this.#goLeft()
        if (!s) return this.goToSpread(this.#index - 1, this.rtl ? 'left' : 'right', 'page')
    }
    getContents() {
        // Readme: each page on show, with its index and overlayer, as the paginator gives them.
        return this.#shownFrames().map(frame => ({
            doc: frame.iframe.contentDocument,
            index: frame.index,
            overlayer: frame.overlayer,
        }))
    }
    destroy() {
        this.#observer.unobserve(this)
    }
}

customElements.define('foliate-fxl', FixedLayout)
