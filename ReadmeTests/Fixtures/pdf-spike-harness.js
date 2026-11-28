// Phase 0 of the PDF plan: the body of an async function, run in the reader page with `url` (the
// served PDF), `wrapWorker` and `wantPNG` in scope. Opens the PDF with foliate's makePDF over ranged
// reads and draws page 1 into a frame, as foliate-fxl does, then reports what it saw. Shared by
// ReadmeTests/PDFSpikeTests.swift and windows/Spike, so both platforms run the same checks.
const logs = [], violations = [], workerLogs = [], steps = []
globalThis.spike = { logs, violations, workerLogs, steps }
const step = name => steps.push(`${Math.round(performance.now())} ${name}`)
addEventListener('error', e => logs.push(`uncaught: ${e.message}`))
addEventListener('unhandledrejection', e => logs.push(`unhandled: ${e.reason}`))
for (const kind of ['log', 'info', 'warn', 'error']) {
    const original = console[kind]
    console[kind] = (...args) => { logs.push(`${kind}: ${args.join(' ')}`); original.apply(console, args) }
}
document.addEventListener('securitypolicyviolation', e => violations.push(`${e.violatedDirective} ${e.blockedURI}`))
// WebKit keeps no resource timing for a custom scheme, so requests are noted as they're made.
// PDF.js fetches only over http(s); on readme-book: it uses XMLHttpRequest, from the page.
const requested = []
const open = XMLHttpRequest.prototype.open
XMLHttpRequest.prototype.open = function (method, url, ...rest) {
    requested.push(new URL(url, location.href).href)
    return open.call(this, method, url, ...rest)
}
const workers = []
if (wrapWorker) {
    const Original = globalThis.Worker
    globalThis.Worker = class extends Original {
        constructor(src, options) {
            const target = JSON.stringify(new URL(src, location.href).href)
            const wrapper = `
                const send = line => postMessage({ targetName: 'readme-spike', line })
                for (const kind of ['log', 'info', 'warn', 'error']) {
                    const original = console[kind]
                    console[kind] = (...args) => { send(kind + ': ' + args.join(' ')); original.apply(console, args) }
                }
                self.addEventListener('securitypolicyviolation', e => send('csp: ' + e.violatedDirective + ' ' + e.blockedURI))
                self.addEventListener('message', e => {
                    if (e.data?.targetName === 'readme-spike-ask') postMessage({
                        targetName: 'readme-spike',
                        resources: performance.getEntriesByType('resource').map(entry => entry.name),
                    })
                })
                send('spike wrapper running')
                await import(${target})`
            super(URL.createObjectURL(new Blob([wrapper], { type: 'text/javascript' })), options)
            this.addEventListener('message', e => {
                if (e.data?.targetName === 'readme-spike' && e.data.line) workerLogs.push(e.data.line)
            })
            workers.push(this)
        }
    }
}
step('import')
const { makePDF } = await import('./foliate/pdf.js')
step('imported')
const { pdfjsLib } = globalThis
const length = Number(await (await fetch(url + '?length')).text())
let reads = 0, bytesRead = 0
const file = {
    size: length,
    slice: (from, to) => ({
        arrayBuffer: async () => {
            reads++
            step(`read ${from}-${to}`)
            const response = await fetch(`${url}?from=${from}&to=${to}`)
            if (!response.ok) throw new Error(`range ${from}-${to}: ${response.status}`)
            const buffer = await response.arrayBuffer()
            bytesRead += buffer.byteLength
            return buffer
        },
    }),
}
const started = performance.now()
const book = await makePDF(file)
step('opened')
const opened = performance.now()
const { src, onZoom } = await book.sections[0].load()
step('loaded')
const frame = document.createElement('iframe')
frame.style.cssText = 'position: fixed; left: 0; top: 0; width: 612px; height: 792px; border: 0'
document.body.append(frame)
await new Promise(resolve => { frame.onload = resolve; frame.src = src })
step('frame')
await onZoom({ doc: frame.contentDocument, scale: 1 })
step('drawn')
const rendered = performance.now()
globalThis.spikeBook = { book, frame }
const canvas = frame.contentDocument.querySelector('#canvas canvas')
const { data, width, height } = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height)
let inked = 0
for (let i = 0; i < data.length; i += 4)
    if (data[i] < 200 || data[i + 1] < 200 || data[i + 2] < 200) inked++
const sample = (fx, fy) => {
    const i = (Math.floor(fy * height) * width + Math.floor(fx * width)) * 4
    return [data[i], data[i + 1], data[i + 2]]
}
// Worker messages can trail the render by a turn.
await new Promise(resolve => setTimeout(resolve, 200))
const ask = worker => new Promise(resolve => {
    const listener = e => {
        if (!e.data?.resources) return
        worker.removeEventListener('message', listener)
        resolve(e.data.resources)
    }
    worker.addEventListener('message', listener)
    worker.postMessage({ targetName: 'readme-spike-ask' })
    setTimeout(() => resolve(['no answer']), 2000)
})
const resources = [...requested, ...(await Promise.all(workers.map(ask))).flat()]
return {
    origin: location.origin,
    pdfjsThinksSameOrigin: pdfjsLib.PDFWorker._isSameOrigin(location.href, pdfjsLib.GlobalWorkerOptions.workerSrc),
    pages: book.sections.length,
    title: book.metadata.title ?? null,
    text: frame.contentDocument.querySelector('.textLayer').textContent,
    inked: inked / (width * height),
    left: sample(0.3, 0.5), right: sample(0.7, 0.5),
    logs, workerLogs, violations, resources,
    openMs: opened - started, renderMs: rendered - opened,
    reads, bytesRead, length,
    png: wantPNG ? canvas.toDataURL('image/png') : null,
}
