// The open book, in copies: the page being read, the pages either side of it, laid out ready under it,
// and for two-page spreads one more, printed on the back of the page that turns. A turn curls one live
// page off another and then only one copy has to move on, so the next turn is ready in a moment.
import { Curl } from './curl.js'

const TURN_MS = 520
// How long a turn waits for its pages before it starts without them, on blank paper that fills in.
const BLANK_AFTER_MS = 50
// And how long a turned page may stay blank before the book is moved the plain way.
const PAGES_WAIT_MS = 8000
// Turns asked for while one is under way, past which more are let go.
const MOST_WAITING = 4
const HURRY = 3

const ease = x => x < 0.5 ? 4 * x ** 3 : 1 - (-2 * x + 2) ** 3 / 2
const easeOut = x => 1 - (1 - x) ** 3
const isStill = matchMedia('(prefers-reduced-motion: reduce)')

class Copy {
    #queue = Promise.resolve()
    layout = -1
    location = null
    // What it was last asked to show, so an answer that comes late is known for one.
    wanted = null
    constructor(pager) {
        this.element = document.createElement('iframe')
        this.element.className = 'copy'
        this.element.title = 'Book'
        this.element.src = `frame.html${pager.scrolls ? '?scroll' : ''}`
        this.loaded = new Promise((resolve, reject) => {
            this.isReady = resolve
            setTimeout(() => reject(new Error('The reader didn\'t load')), 30000)
        })
        this.loaded.catch(() => {})
        // Work under way in a frame that's taken off never ends, so it's given up on instead.
        this.closed = new Promise((_, reject) => { this.giveUp = () => reject(new Error('This copy of the page was closed')) })
        this.closed.catch(() => {})
        pager.stage.prepend(this.element)
    }
    get window() { return this.element.contentWindow }
    get bridge() { return this.window.readmeBridge }
    get frame() { return this.window.readmeFrame }
    // One thing at a time, in order.
    run(work) {
        const result = Promise.race([this.#queue.then(() => this.loaded).then(work), this.closed])
        this.#queue = result.catch(() => {})
        return result
    }
    // Blank paper while it's on its way to a page (frame.html), as it can be on show already.
    setBlank(isBlank) { this.window.document.body.classList.toggle('blank', isBlank) }
    close() { this.element.remove(); this.giveUp() }
}

export class Pager {
    now = null
    next = null
    previous = null
    back = null
    turning = null
    #layout = 0
    #lastForward = true
    #generation = 0
    #waiting = []

    // `options`: `book`, `scrolls`, `style()` for the bridge's css, columns, width and theme,
    // `colors()`, `decorate(copy)` to draw the highlights and marker, and `onPlace(location, byTurning)`.
    constructor(stage, options) {
        this.stage = stage
        Object.assign(this, options)
        this.curl = new Curl(document.getElementById('paper'), document.getElementById('shade'))
    }
    get #copies() { return [this.now, this.next, this.previous, this.back].filter(Boolean) }
    // Zoomed pages, and a reader who asked for less motion, have no curl, so no copies to keep.
    get #curls() { return !this.scrolls && !this.isZoomed && !isStill.matches }
    copyOf(window) { return this.#copies.find(copy => copy.window === window) }
    get location() { return this.now?.location }

    async open(cfi) {
        const copy = this.now = new Copy(this)
        await copy.run(async () => {
            await this.#open(copy, cfi)
            copy.setBlank(false)
        })
        this.#stack()
        // The neighbours come once the page is there to read, and at once, as the first turn can too.
        requestAnimationFrame(() => setTimeout(() => this.sync()))
        return copy.location
    }
    async #open(copy, cfi) {
        const { css, columns, width, theme } = await this.style()
        copy.frame.setColors(this.colors())
        copy.layout = this.#layout
        copy.location = await copy.frame.open(this.book, cfi ?? null, css, columns, width, theme)
        await this.decorate(copy)
        copy.location = copy.bridge.location()
        copy.frame.showRibbon(copy.location.isMarked)
    }
    close() {
        this.#generation++
        this.#waiting = []
        this.#endTurn()
        for (const copy of this.#copies) copy.close()
        this.now = this.next = this.previous = this.back = null
    }

    // MARK: The neighbours

    // Puts the copies either side of the page being read, making any there isn't yet.
    async sync() {
        if (!this.now || this.turning) return
        const generation = ++this.#generation
        if (!this.#curls) {
            for (const name of ['next', 'previous', 'back']) { this[name]?.close(); this[name] = null }
            return
        }
        if (this.columns !== 2 && this.back) { this.back.close(); this.back = null }
        // Those the likeliest turn needs, onward as the last one was, and then the other way's.
        const [ahead, behind] = this.#lastForward ? ['next', 'previous'] : ['previous', 'next']
        for (const names of [this.columns === 2 ? [ahead, 'back'] : [ahead], [behind]]) {
            if (generation !== this.#generation) return
            for (const name of names) this[name] ??= new Copy(this)
            this.#stack()
            await Promise.allSettled(names.map(name => this.#place(this[name], this.#stepOf(name))))
        }
        if (generation === this.#generation && !this.turning) this.#warmUp()
    }
    #geometry(fromTop = false) {
        const box = this.stage.getBoundingClientRect()
        return [{
            width: box.width, height: box.height, columns: this.columns, isRightToLeft: this.now.frame.isRightToLeft(), fromTop,
        }, { x: box.left, y: box.top }, this.colors()]
    }
    // Draws a curl nobody sees, so the first one that's seen doesn't wait for the canvases to be made.
    #warmUp() {
        if (this.isWarm) return
        this.isWarm = true
        this.curl.warmUp(...this.#geometry())
    }
    #stepOf(name) {
        return name === 'next' ? 1 : name === 'previous' ? -1 : this.#lastForward ? 1 : 0
    }
    // Shows in `copy` the page `step` on from the one being read. Answers whether there is one.
    #place(copy, step) {
        const from = this.now.location
        const key = `${from.cfi}|${step}|${this.#layout}`
        if (copy.wanted === key) return copy.ready
        copy.wanted = key
        copy.ready = copy.run(async () => {
            if (copy.wanted !== key) return false
            copy.setBlank(true)
            const isEdge = step > 0 ? from.isAtEnd : step < 0 && from.isAtStart
            if (!copy.location) await this.#open(copy, from.cfi)
            else {
                await this.#restyle(copy)
                if (!isEdge) await copy.bridge.goToCFI(from.cfi)
            }
            if (isEdge) return false
            const moved = !step ? copy.bridge.location()
                : await (step > 0 ? copy.bridge.next() : copy.bridge.previous())
            if (!moved) return false
            await copy.bridge.settled()
            copy.location = copy.bridge.location()
            copy.frame.showRibbon(copy.location.isMarked)
            if (copy.wanted !== key) return false
            copy.setBlank(false)
            return true
        })
        copy.ready.catch(error => console.warn(error))
        return copy.ready
    }
    async #restyle(copy) {
        if (copy.layout === this.#layout) return
        const layout = this.#layout
        const { css, columns, width, theme } = await this.style()
        copy.frame.setColors(this.colors())
        await copy.bridge.applyStyles(css, columns, width, theme)
        copy.layout = layout
    }
    // The copies in order from the bottom: the page being read covers the rest.
    #stack() {
        for (const copy of this.#copies) {
            copy.element.style.zIndex = copy === this.now ? 3 : 1
            copy.element.style.pointerEvents = copy === this.now ? '' : 'none'
            copy.element.toggleAttribute('inert', copy !== this.now)
            copy.element.setAttribute('aria-hidden', String(copy !== this.now))
        }
    }

    // After the look or the size has changed.
    async relayout() {
        this.#waiting = []
        this.#endTurn()
        this.#layout++
        this.#generation++
        const { now } = this
        await now.run(() => this.#restyle(now))
        now.location = now.bridge.location()
        this.onPlace(now.location, false)
        this.sync()
    }
    // The marks changed: every copy draws them.
    async redecorate() {
        for (const copy of this.#copies) if (copy.location) copy.run(async () => {
            await this.decorate(copy)
            copy.location = copy.bridge.location()
            copy.frame.showRibbon(copy.location.isMarked)
        }).catch(error => console.warn(error))
    }
    // The page being read moved by itself: a link, a scroll, a selection dragged past its edge.
    heard(location) {
        this.now.location = location
        this.now.frame.showRibbon(location.isMarked)
        this.onPlace(location, false)
        // The neighbours that are right already stay as they are (`#place`).
        clearTimeout(this.syncTimer)
        this.syncTimer = setTimeout(() => this.sync(), 200)
    }
    // Anything but a turn: `move` gets the bridge of the page being read.
    async jump(move) {
        await this.settleTurn()
        const { now } = this
        const answer = await now.run(() => move(now.bridge))
        const location = now.bridge.location()
        if (location) this.heard(location)
        return answer
    }

    // MARK: Turning

    canTurn(forward) {
        const { location } = this
        return !!location && !(forward ? location.isAtEnd : location.isAtStart)
    }
    // Starts turning the page, if there is one to turn to. Give its progress with `drag`, then `release`
    // it; both may come before the next page is ready to show.
    begin(forward, fromTop = false) {
        if (this.turning || !this.canTurn(forward)) return null
        const turn = this.turning = { forward, fromTop, drag: 0, goes: null, isShown: false }
        turn.done = new Promise(resolve => { turn.finish = resolve })
        clearTimeout(this.syncTimer)
        this.#show(turn).catch(error => {
            // Without its curl, a page still turns.
            console.warn(error)
            return this.#turnPlainly(turn)
        }).catch(error => {
            console.warn(error)
            this.#endTurn(turn)
        })
        return turn
    }
    async turn(forward) {
        // Asked again while a page is turning: that one hurries, and this one follows.
        if (this.turning) {
            if (this.#waiting.length < MOST_WAITING) this.#waiting.push(forward)
            return this.turning.done
        }
        const turn = this.begin(forward)
        if (!turn) return
        this.release(turn, true)
        return turn.done
    }
    async settleTurn() {
        if (this.turning) await Promise.race([this.turning.done, new Promise(resolve => setTimeout(resolve, 1500))])
    }
    async #show(turn) {
        const { forward } = turn
        this.#generation++
        let target = null
        if (this.#curls) {
            const name = forward ? 'next' : 'previous'
            this[name] ??= new Copy(this)
            const waits = [this.#place(this[name], forward ? 1 : -1)]
            if (this.columns === 2) {
                this.back ??= new Copy(this)
                waits.push(this.#place(this.back, forward ? 1 : 0))
            }
            // Stands for `turn.isReady` too, once it's known.
            turn.ready = Promise.all(waits).then(([isThere]) => { turn.isReady = isThere; return isThere })
            turn.ready.catch(error => { console.warn(error); turn.isReady = false })
            const isThere = await Promise.race([turn.ready, new Promise(resolve => setTimeout(resolve, BLANK_AFTER_MS, true))])
            if (isThere) target = this[name]
        }
        if (this.turning !== turn) return
        if (!target) return this.#turnPlainly(turn)

        const { now } = this
        turn.target = target
        turn.earlier = forward ? now : target
        turn.later = forward ? target : now
        turn.back = this.columns === 2 ? this.back : null
        this.curl.begin(...this.#geometry(turn.fromTop))
        this.#draw(turn, this.#progress(turn))
        turn.later.element.style.zIndex = 1
        for (const copy of this.#copies)
            if (![turn.earlier, turn.later, turn.back].includes(copy)) copy.element.style.zIndex = 0
        turn.earlier.element.style.zIndex = 3
        if (turn.back) turn.back.element.style.zIndex = 5
        this.stage.classList.add('turning')
        turn.isShown = true
        if (turn.goes !== null) this.#animate(turn)
    }
    #progress({ forward, drag }) { return forward ? drag : 1 - drag }
    #draw(turn, progress) {
        turn.at = progress
        this.curl.draw(progress, turn.earlier.element, turn.back?.element)
    }
    drag(turn, share) {
        if (this.turning !== turn || turn.goes !== null) return
        turn.drag = Math.min(1, Math.max(0, share))
        if (!turn.isShown || turn.isQueued) return
        turn.isQueued = true
        requestAnimationFrame(() => {
            turn.isQueued = false
            if (this.turning === turn && turn.goes === null) this.#draw(turn, this.#progress(turn))
        })
    }
    release(turn, goes) {
        if (this.turning !== turn || turn.goes !== null) return
        turn.goes = goes
        if (turn.isShown) this.#animate(turn)
    }
    #animate(turn) {
        const from = turn.at
        const to = turn.goes === turn.forward ? 1 : 0
        const duration = Math.max(140, TURN_MS * Math.sqrt(Math.abs(to - from)))
        const curve = from === 0 || from === 1 ? ease : easeOut
        let last = performance.now(), share = 0
        const step = time => {
            if (this.turning !== turn) return
            share = Math.min(1, share + Math.max(0, time - last) * (this.#waiting.length ? HURRY : 1) / duration)
            last = time
            this.#draw(turn, from + (to - from) * curve(share))
            if (share < 1) requestAnimationFrame(step)
            else this.#landed(turn).catch(error => { console.warn(error); this.#endTurn(turn) })
        }
        requestAnimationFrame(step)
    }
    async #landed(turn) {
        const { forward, goes, target } = turn
        if (goes && !turn.isReady) {
            // Blank paper so far: the turn ends when the page is on it.
            const isThere = await Promise.race([turn.ready, new Promise(resolve => setTimeout(resolve, PAGES_WAIT_MS, false))])
                .catch(() => false)
            if (this.turning !== turn) return
            if (!isThere) {
                // Not this copy, then: the page being read moves itself.
                target.wanted = null
                return this.#turnPlainly(turn)
            }
        }
        if (goes) {
            // The page left is the neighbour on the other side already, so only one copy has to move.
            const [ahead, behind] = forward ? ['next', 'previous'] : ['previous', 'next']
            const spare = this[behind]
            this[behind] = this.now
            this.now = target
            this[ahead] = spare
            if (spare) spare.wanted = null
            this[behind].wanted = `${target.location.cfi}|${forward ? -1 : 1}|${this.#layout}`
            this[behind].ready = Promise.resolve(true)
            this.#lastForward = forward
        }
        this.#endTurn(turn)
        if (goes) this.onPlace(this.now.location, true)
        this.#goOn()
    }
    async #turnPlainly(turn) {
        // Waits to hear whether the finger means it.
        while (turn.goes === null && this.turning === turn) await new Promise(resolve => setTimeout(resolve, 30))
        const { now } = this
        if (turn.goes) {
            const landed = await now.run(() => turn.forward ? now.bridge.next() : now.bridge.previous())
            if (landed) now.location = landed
        }
        this.#endTurn(turn)
        if (turn.goes) {
            now.frame.showRibbon(now.location.isMarked)
            this.onPlace(now.location, true)
        }
        this.#goOn()
    }
    // To the next turn waiting, or to get the neighbours ready.
    #goOn() {
        const forward = this.#waiting.shift()
        if (forward !== undefined && this.canTurn(forward)) this.turn(forward)
        else {
            this.#waiting = []
            this.sync()
        }
    }
    #endTurn(turn = this.turning) {
        if (!turn || this.turning !== turn) return
        this.turning = null
        this.#stack()
        this.stage.classList.remove('turning')
        this.curl.end(...this.#copies.map(copy => copy.element))
        turn.finish()
    }
}
