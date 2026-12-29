import { withTimeout } from '../util.js'

const pdfjsPath = path => new URL(`vendor/pdfjs/${path}`, import.meta.url).toString()

import './vendor/pdfjs/pdf.mjs'
const pdfjsLib = globalThis.pdfjsLib
pdfjsLib.GlobalWorkerOptions.workerSrc = pdfjsPath('pdf.worker.mjs')

const fetchText = async url => await (await fetch(url)).text()

// https://raw.githubusercontent.com/mozilla/pdf.js/refs/tags/v5.5.207/web/text_layer_builder.css
const textLayerBuilderCSS = await fetchText(pdfjsPath('text_layer_builder.css'))

// https://raw.githubusercontent.com/mozilla/pdf.js/refs/tags/v5.5.207/web/annotation_layer_builder.css
const annotationLayerBuilderCSS = await fetchText(pdfjsPath('annotation_layer_builder.css'))

// Readme: PDF.js waits for an animation frame between chunks of drawing, and a hidden page (the
// curl's offscreen view, an import) gets none, so its drawing never finished. Hidden pages draw
// without waiting. Visible ones keep waiting, so a heavy page doesn't hold up the reader.
// `_internalRenderTask._useRequestAnimationFrame` is PDF.js 5.5.207's; PDFSpikeTests catch a change.
const draw = (page, params) => {
    const task = page.render(params)
    if (document.hidden && task._internalRenderTask) task._internalRenderTask._useRequestAnimationFrame = false
    return task
}

// Readme: what each page's document is drawing, so a newer drawing (a zoom, a resize) cancels the
// one under way, and the text and link layers are drawn once, not added to at every redraw.
const drawing = new WeakMap()

// Readme: what a page that can't be drawn shows instead, in place of the page.
const COULD_NOT_DISPLAY = 'This page could not be displayed'
const showError = doc => {
    const note = doc.createElement('p')
    note.className = 'readme-page-error'
    note.textContent = COULD_NOT_DISPLAY
    doc.body.replaceChildren(note)
}

// Answers false when a newer drawing has taken over, which leaves the page's text as it was or part
// drawn, so nothing may be looked for in it (fixed-layout.js `#render`).
const render = async (page, doc, zoom) => {
    const state = drawing.get(doc) ?? {}
    drawing.set(doc, state)
    const generation = (state.generation ?? 0) + 1
    state.generation = generation
    state.task?.cancel()
    state.textLayer?.cancel()
    const isCurrent = () => state.generation === generation
    try {
        await renderLayers(page, doc, zoom, state, isCurrent)
    } catch (error) {
        if (error?.name === 'RenderingCancelledException' || error?.name === 'AbortException' || !isCurrent()) return false
        console.warn('Could not draw a page', error)
        showError(doc)
    } finally {
        if (isCurrent()) {
            state.task = null
            state.textLayer = null
        }
    }
    return isCurrent()
}

// Readme: the most pixels one page's canvas is drawn with. Past it, a canvas costs memory and drawing
// time a reader can't see, and WebKit can refuse it outright, leaving the page blank.
export const MAX_CANVAS_PIXELS = 16 * 1024 * 1024

// Readme: the scale a page's pixels are drawn at, for a page laid out at `zoom`: the screen's pixels,
// but no more than two for each point, as a third is beyond the eye, and no more than
// MAX_CANVAS_PIXELS in all, as a poster at 400% would be hundreds of millions.
const pixelScale = (page, zoom) => {
    const { width, height } = page.getViewport({ scale: 1 })
    const wanted = zoom * Math.min(devicePixelRatio, 2)
    return Math.min(wanted, Math.sqrt(MAX_CANVAS_PIXELS / Math.max(1, width * height)))
}

const renderLayers = async (page, doc, zoom, state, isCurrent) => {
    // The page is laid out at the screen's pixels and shown at 1 / devicePixelRatio of that, as
    // upstream does; its canvas is drawn at `pixelScale` and stretched to the same size.
    const scale = zoom * devicePixelRatio
    const viewport = page.getViewport({ scale })
    const pixels = page.getViewport({ scale: pixelScale(page, zoom) })

    // the canvas must be in the `PDFDocument`'s `ownerDocument`
    // (`globalThis.document` by default); that's where the fonts are loaded
    const canvas = document.createElement('canvas')
    canvas.height = Math.floor(pixels.height)
    canvas.width = Math.floor(pixels.width)
    canvas.style.width = `${viewport.width}px`
    canvas.style.height = `${viewport.height}px`
    canvas.style.display = 'block'
    const canvasContext = canvas.getContext('2d')
    state.task = draw(page, { canvasContext, viewport: pixels })
    await state.task.promise
    if (!isCurrent()) return
    // Readme: the scale changes only with the new canvas, so the old drawing never shows at the new
    // size while this one is drawn.
    doc.documentElement.style.transform = `scale(${1 / devicePixelRatio})`
    doc.documentElement.style.transformOrigin = 'top left'
    doc.documentElement.style.setProperty('--scale-factor', scale)
    // Readme: a page measured in bigger units (/UserUnit) is drawn that much bigger (the viewport's
    // transform), and its text and links are laid out by the same factor, as PDF.js's viewer does.
    doc.documentElement.style.setProperty('--user-unit', page.userUnit ?? 1)
    doc.querySelector('#canvas').replaceChildren(doc.adoptNode(canvas))

    const container = doc.querySelector('.textLayer')
    const textContentSource = await page.streamTextContent()
    if (!isCurrent()) return
    // Readme: the last drawing's text goes first, so there's one copy of each line.
    container.replaceChildren()
    const textLayer = new pdfjsLib.TextLayer({ textContentSource, container, viewport })
    state.textLayer = textLayer
    await textLayer.render()
    if (!isCurrent()) return

    // hide "offscreen" canvases appended to docuemnt when rendering text layer
    // https://github.com/mozilla/pdf.js/blob/642b9a5ae67ef642b9a8808fd9efd447e8c350e2/web/pdf_viewer.css#L51-L58
    for (const canvas of document.querySelectorAll('.hiddenCanvasElement'))
        Object.assign(canvas.style, {
            position: 'absolute',
            top: '0',
            left: '0',
            width: '0',
            height: '0',
            display: 'none',
        })

    // fix text selection
    // https://github.com/mozilla/pdf.js/blob/642b9a5ae67ef642b9a8808fd9efd447e8c350e2/web/text_layer_builder.js#L105-L107
    const endOfContent = doc.createElement('div')
    endOfContent.className = 'endOfContent'
    container.append(endOfContent)
    // Readme: PDF.js's own selection handling, for WebKit and Chromium (see `handleSelection`).
    handleSelection(doc)

    const div = doc.querySelector('.annotationLayer')
    // Readme: a link inside the book is an `<a>` whose href is its destination as JSON, and foliate's
    // view follows it on the click, through `book.resolveHref` and the `link` event Readme handles
    // (bridge.js), as it does an EPUB's links. Its own onclick does nothing more, so the link isn't
    // followed twice. A web address is an `external-link`, which Readme never follows.
    // Readme: the rest of PDF.js's link service does nothing. A named action (Next Page, as LaTeX
    // beamer puts on every slide), an attachment, a layer switch or a script isn't followed.
    const linkService = {
        goToDestination: () => {},
        getDestinationHash: dest => JSON.stringify(dest),
        addLinkAttributes: (link, url) => link.href = url,
        getAnchorUrl: () => '',
        executeNamedAction: () => {},
        executeSetOCGState: () => {},
    }
    // Readme: the page and its words are drawn by now, so links that can't be laid out lose only
    // themselves, never the page.
    try {
        const annotations = await page.getAnnotations()
        if (!isCurrent()) return
        div.replaceChildren()
        // Readme: a form's fields are drawn on the canvas as filled in, and get no inputs over them, as
        // Readme never writes into a PDF.
        await new pdfjsLib.AnnotationLayer({ page, viewport, div, linkService })
            .render({ annotations, renderForms: false })
    } catch (error) {
        if (isCurrent()) console.warn('Could not lay out a page\'s links', error)
    }
}

// Readme: PDF.js's selection handling, from its TextLayerBuilder (web/text_layer_builder.js at
// v5.5.207), for one page's document. Outside Firefox, a pointer over a gap between the words
// (over `.endOfContent`) stretches the selection to the end of the page. So while a selection is
// being made, `.endOfContent` sits just after the words whose end is moving (or before them, when it's
// the start), which holds the jump to those words, and goes back to the end of the layer when the
// pointer or key lets go. The layer is the same element through every redraw; `.endOfContent` is
// made anew each time, so both are looked up when needed.
const selectionHandled = new WeakSet()
const handleSelection = doc => {
    if (selectionHandled.has(doc)) return
    selectionHandled.add(doc)
    const layerOf = () => doc.querySelector('.textLayer')
    const reset = () => {
        const layer = layerOf()
        if (!layer) return
        const end = layer.querySelector('.endOfContent')
        if (end) {
            layer.append(end)
            end.style.width = ''
            end.style.height = ''
        }
        layer.classList.remove('selecting')
    }
    let isPointerDown = false
    let previous = null
    doc.addEventListener('pointerdown', event => {
        isPointerDown = true
        const layer = layerOf()
        if (layer?.contains(event.target)) layer.classList.add('selecting')
    })
    doc.addEventListener('pointerup', () => {
        isPointerDown = false
        reset()
    })
    doc.defaultView?.addEventListener('blur', () => {
        isPointerDown = false
        reset()
    })
    doc.addEventListener('keyup', () => {
        if (!isPointerDown) reset()
    })
    doc.addEventListener('selectionchange', () => {
        const layer = layerOf()
        const selection = doc.getSelection()
        if (!layer || !selection?.rangeCount) return reset()
        const range = selection.getRangeAt(0)
        if (!range.intersectsNode(layer)) return reset()
        layer.classList.add('selecting')
        const end = layer.querySelector('.endOfContent')
        if (!end) return
        // Which end of the selection moved since the last change.
        const movesStart = previous && (range.compareBoundaryPoints(Range.END_TO_END, previous) === 0
            || range.compareBoundaryPoints(Range.START_TO_END, previous) === 0)
        let anchor = movesStart ? range.startContainer : range.endContainer
        if (anchor.nodeType === Node.TEXT_NODE) anchor = anchor.parentNode
        // A selection ending at the very start of a node ends, as shown, in the text before it.
        if (!movesStart && range.endOffset === 0) {
            do {
                while (anchor && anchor !== layer && !anchor.previousSibling) anchor = anchor.parentNode
                if (!anchor || anchor === layer) break
                anchor = anchor.previousSibling
            } while (!anchor.childNodes.length)
        }
        previous = range.cloneRange()
        if (!anchor || anchor === layer || anchor === end || anchor.parentElement?.closest('.textLayer') !== layer) return
        end.style.width = layer.style.width
        end.style.height = layer.style.height
        anchor.parentElement.insertBefore(end, movesStart ? anchor : anchor.nextSibling)
    })
}

// Readme: `scale`, for the cover.
const renderPage = async (page, getImageBlob, scale = 1) => {
    const viewport = page.getViewport({ scale })
    if (getImageBlob) {
        const canvas = document.createElement('canvas')
        canvas.height = viewport.height
        canvas.width = viewport.width
        const canvasContext = canvas.getContext('2d')
        await draw(page, { canvasContext, viewport }).promise
        return new Promise(resolve => canvas.toBlob(resolve))
    }
    // Readme: `dir="ltr"`, as foliate makes a page's document right to left for a book in such a
    // language (view.js `#onLoad`), and the canvas, wider than the frame until it's scaled down,
    // would then overflow to the left, out of sight.
    const src = URL.createObjectURL(new Blob([`
        <!DOCTYPE html>
        <html lang="en" dir="ltr">
        <meta charset="utf-8">
        <meta name="viewport" content="width=${viewport.width}, height=${viewport.height}">
        <style>
        html, body {
            margin: 0;
            padding: 0;
        }
        /*
        https://github.com/mozilla/pdf.js/commit/bd05b255fabfc313b194bfe9a17ccded4d90fb5a
        */
        :root {
          --user-unit: 1;
          --total-scale-factor: calc(var(--scale-factor) * var(--user-unit));
          --scale-round-x: 1px;
          --scale-round-y: 1px;
        }
        ${textLayerBuilderCSS}
        ${annotationLayerBuilderCSS}
        /* Readme: a page turned by /Rotate has its text and annotation layers laid out unturned and
        turned by these, from PDF.js's web/pdf_viewer.css (v5.5.207), which isn't bundled: without
        them the words to select run across a page whose drawing runs up it. */
        [data-main-rotation="90"] { transform: rotate(90deg) translateY(-100%); }
        [data-main-rotation="180"] { transform: rotate(180deg) translate(-100%, -100%); }
        [data-main-rotation="270"] { transform: rotate(270deg) translateX(-100%); }
        .readme-page-error {
            margin: 0;
            padding-top: 40vh;
            text-align: center;
            font: 16px -apple-system, "Segoe UI", sans-serif;
            color: #777;
        }
        </style>
        <div id="canvas"></div>
        <div class="textLayer"></div>
        <div class="annotationLayer"></div>
    `], { type: 'text/html' }))
    const onZoom = ({ doc, scale }) => render(page, doc, scale)
    return { src, onZoom }
}

// Readme: what a page that couldn't even be read shows, at the size of a letter page.
const errorPage = () => ({
    src: URL.createObjectURL(new Blob([`<!DOCTYPE html><html lang="en"><meta charset="utf-8">
        <meta name="viewport" content="width=612, height=792">
        <style>html, body { margin: 0; background: #fff; }
        p { margin: 0; padding-top: 360px; text-align: center; font: 16px -apple-system, "Segoe UI", sans-serif; color: #777; }</style>
        <p class="readme-page-error">${COULD_NOT_DISPLAY}</p>`], { type: 'text/html' })),
})

// Readme: how many pages are kept drawn-ready. Each holds its page's resources in PDF.js, so a long
// read would otherwise keep every page visited. Two spreads either side and the curl's need fit.
export const PAGE_CACHE_SIZE = 12

const makeTOCItem = item => ({
    label: item.title,
    href: JSON.stringify(item.dest),
    subitems: item.items.length ? item.items.map(makeTOCItem) : null,
})

// Readme: how long a page has to be read before it shows as one that couldn't be. A part of the
// file that can't be read (the file moved away, the scheme answering an error) never reaches PDF.js,
// which goes on waiting for it, so without this the page, and the reader with it, would wait forever.
// Under bridge.js's COMMAND_MS, so a page turn ends on the error page rather than timing out.
export const PAGE_MS = 10000

// Readme: `options` are for tests: `rangeChunkSize`, to read a small file in several parts, and
// `pageMs`, in place of PAGE_MS.
export const makePDF = async (file, { rangeChunkSize, pageMs = PAGE_MS } = {}) => {
    const transport = new pdfjsLib.PDFDataRangeTransport(file.size, [])
    transport.requestDataRange = (begin, end) => {
        file.slice(begin, end).arrayBuffer().then(chunk => {
            transport.onDataRange(begin, chunk)
        }, error => console.warn('Could not read part of the book', error))
    }
    const pdf = await pdfjsLib.getDocument({
        range: transport,
        ...(rangeChunkSize ? { rangeChunkSize } : {}),
        cMapUrl: pdfjsPath('cmaps/'),
        standardFontDataUrl: pdfjsPath('standard_fonts/'),
        isEvalSupported: false,
        // Readme: the WebAssembly decoders (JPEG 2000, JBIG2) and colour management live in
        // vendor/pdfjs/wasm/, which upstream doesn't ship. And no background fetching of the rest
        // of the file: the reader reads a PDF in ranges so it never holds the whole of a big one.
        wasmUrl: pdfjsPath('wasm/'),
        iccUrl: pdfjsPath('wasm/'),
        disableAutoFetch: true,
    }).promise

    const book = { rendition: { layout: 'pre-paginated' } }

    const { metadata, info } = await pdf.getMetadata() ?? {}
    // TODO: for better results, parse `metadata.getRaw()`
    book.metadata = {
        title: metadata?.get('dc:title') ?? info?.Title,
        author: metadata?.get('dc:creator') ?? info?.Author,
        contributor: metadata?.get('dc:contributor'),
        description: metadata?.get('dc:description') ?? info?.Subject,
        language: metadata?.get('dc:language'),
        publisher: metadata?.get('dc:publisher'),
        subject: metadata?.get('dc:subject'),
        identifier: metadata?.get('dc:identifier'),
        source: metadata?.get('dc:source'),
        rights: metadata?.get('dc:rights'),
    }

    const outline = await pdf.getOutline()
    book.toc = outline?.map(makeTOCItem)

    // Readme: the printed page labels ("iii", "12"), or null when the PDF gives none.
    book.pageLabels = await pdf.getPageLabels().catch(() => null)
    // Readme: the width over the height of the first page, as shown (its rotation applied).
    book.pageAspect = await pdf.getPage(1).then(page => {
        const { width, height } = page.getViewport({ scale: 1 })
        return width > 0 && height > 0 ? width / height : null
    }, () => null)

    // Readme: at most PAGE_CACHE_SIZE pages, the least recently shown going first: its page's
    // resources are let go and its document's URL revoked. A frame showing it keeps its document.
    const cache = new Map()
    const evict = () => {
        while (cache.size > PAGE_CACHE_SIZE) {
            const [index, entry] = cache.entries().next().value
            cache.delete(index)
            URL.revokeObjectURL(entry.src)
            entry.page?.cleanup()
        }
    }
    book.sections = Array.from({ length: pdf.numPages }).map((_, i) => ({
        id: i,
        load: async () => {
            const cached = cache.get(i)
            if (cached) {
                cache.delete(i)
                cache.set(i, cached)
                return cached.value
            }
            let page
            try {
                page = await withTimeout(pdf.getPage(i + 1), pageMs, 'page')
            } catch (error) {
                console.warn('Could not read a page', error)
                return errorPage()
            }
            const value = await renderPage(page)
            cache.set(i, { value, src: value.src, page })
            evict()
            return value
        },
        size: 1000,
    }))
    // Readme: for tests, which pages are kept.
    book.cachedPages = () => [...cache.keys()]
    // Readme: a page's text as PDF.js reads it, without drawing the page: its pieces in order, each
    // with whether a line ends after it. They're what the page's text layer is made of, so search
    // can find words on a page that isn't on show. A page not kept ready lets go of what it read.
    book.pageText = async index => {
        const page = await withTimeout(pdf.getPage(index + 1), pageMs, 'page')
        try {
            // Read by hand, as PDF.js's `getTextContent` loops over the stream with `for await`, which
            // not every WebKit can do, and there no PDF had any text to search.
            const items = []
            const reader = page.streamTextContent().getReader()
            for (let part = await reader.read(); !part.done; part = await reader.read()) items.push(...part.value.items)
            return items.filter(item => typeof item.str === 'string')
                .map(({ str, hasEOL }) => ({ str, hasEOL: !!hasEOL }))
        } finally {
            if (!cache.has(index)) page.cleanup()
        }
    }
    book.isExternal = uri => /^\w+:/i.test(uri)
    // Readme: a destination's page may be its page object or, as some writers give it, the page's
    // index, which PDF.js's own viewer takes too. One that isn't there (a named destination the file
    // lacks) throws, as a link that leads nowhere; the contents keep such an entry, leading nowhere,
    // rather than failing to open the book.
    const pageIndexOf = async href => {
        const parsed = JSON.parse(href)
        const dest = typeof parsed === 'string'
            ? await pdf.getDestination(parsed) : parsed
        const page = Array.isArray(dest) ? dest[0] : null
        if (Number.isInteger(page)) {
            if (page < 0 || page >= pdf.numPages) throw new Error(`No page ${page} in the book`)
            return page
        }
        if (page == null) throw new Error(`No destination for ${href}`)
        return pdf.getPageIndex(page)
    }
    book.resolveHref = async href => ({ index: await pageIndexOf(href) })
    book.splitTOCHref = async href => [await pageIndexOf(href).catch(() => null), null]
    book.getTOCFragment = doc => doc.documentElement
    // Readme: the cover is page 1 with its long side at 1,200 px, the size the library keeps covers
    // at (CoverImage.maxSide), rather than at 72 dpi, which is blurry on a large display.
    book.getCover = async () => {
        const page = await pdf.getPage(1)
        const { width, height } = page.getViewport({ scale: 1 })
        return renderPage(page, true, 1200 / Math.max(width, height))
    }
    book.destroy = () => {
        for (const { src } of cache.values()) URL.revokeObjectURL(src)
        cache.clear()
        return pdf.destroy()
    }
    return book
}
