// The page curl. The page being turned is folded back along a line: what's past the line is cut off it,
// and its other side, paper, lies turned over it, with the next page showing underneath. The pages are
// the live ones (reader.js), cut and turned by CSS, and the paper and its shading are drawn on two
// canvases, one under the turned page's text and one over it.
//
// `progress` is 0 with the earlier page flat and 1 with it turned right over.
const LIFT_SHARE = 0.16
const SHADOW = 34

// The part of convex `polygon` on the side of the line where `side(point)` is at least 0.
const cut = (polygon, side) => polygon.flatMap((point, i) => {
    const next = polygon[(i + 1) % polygon.length]
    const a = side(point), b = side(next)
    const kept = a >= 0 ? [point] : []
    if (a * b < 0) kept.push([point[0] + (next[0] - point[0]) * a / (a - b), point[1] + (next[1] - point[1]) * a / (a - b)])
    return kept
})
const pathOf = polygon => polygon.length ? `M${polygon.map(([x, y]) => `${x.toFixed(2)} ${y.toFixed(2)}`).join('L')}Z` : 'M0 0Z'
const trace = (context, polygon) => {
    context.beginPath()
    polygon.forEach(([x, y], i) => i ? context.lineTo(x, y) : context.moveTo(x, y))
    context.closePath()
}

// The fold for a book `width` by `height`. `fromTop` is whether the page is lifted by its top corner.
export const foldAt = (progress, { width, height, columns, isRightToLeft, fromTop }) => {
    const hinge = columns === 2 ? width / 2 : isRightToLeft ? width : 0
    const pageWidth = columns === 2 ? width / 2 : width
    // 1 when the page turns leftwards, over a hinge at its left.
    const way = isRightToLeft ? -1 : 1
    const corner = [hinge + way * pageWidth, fromTop ? 0 : height]
    const across = pageWidth * (1 - 2 * progress)
    // The corner rises as it comes over, but never so far that the page would tear from the spine.
    const rise = Math.min(LIFT_SHARE * height, 0.45 * Math.sqrt(Math.max(0, pageWidth ** 2 - across ** 2)))
    const lifted = [hinge + way * across, corner[1] + (fromTop ? rise : -rise)]
    const length = Math.hypot(corner[0] - lifted[0], corner[1] - lifted[1]) || 1
    const normal = [(corner[0] - lifted[0]) / length, (corner[1] - lifted[1]) / length]
    const middle = [(corner[0] + lifted[0]) / 2, (corner[1] + lifted[1]) / 2]
    const past = ([x, y]) => (x - middle[0]) * normal[0] + (y - middle[1]) * normal[1]
    const reflect = ([x, y]) => {
        const distance = past([x, y])
        return [x - 2 * distance * normal[0], y - 2 * distance * normal[1]]
    }
    const page = [[hinge, 0], [corner[0], 0], [corner[0], height], [hinge, height]]
    const turned = progress <= 0 ? [] : cut(page, past)
    return { hinge, way, pageWidth, normal, middle, past, reflect, turned, kept: progress <= 0 ? page : cut(page, point => -past(point)) }
}

export class Curl {
    #paper
    #shade
    #context = []
    constructor(paper, shade) {
        this.#paper = paper
        this.#shade = shade
    }
    // Lays the canvases out over the stage at `box`, with room all round for a page that rises past it.
    begin(geometry, box, colors, view = { width: innerWidth, height: innerHeight }) {
        Object.assign(this, { geometry, box, colors, isWarming: false })
        const scale = Math.min(devicePixelRatio, 2)
        this.#context = [this.#paper, this.#shade].map(canvas => {
            // Kept from turn to turn, as making them takes long enough to see.
            const width = Math.round(view.width * scale), height = Math.round(view.height * scale)
            if (canvas.width !== width || canvas.height !== height) Object.assign(canvas, { width, height })
            canvas.style.display = 'block'
            const context = canvas.getContext('2d')
            context.setTransform(scale, 0, 0, scale, box.x * scale, box.y * scale)
            return context
        })
        this.view = view
    }
    end(...pages) {
        for (const canvas of [this.#paper, this.#shade]) canvas.style.display = 'none'
        for (const page of pages) if (page) page.style.clipPath = page.style.transform = page.style.transformOrigin = ''
    }
    // Draws one out of sight.
    warmUp(...layout) {
        const canvases = [this.#paper, this.#shade]
        for (const canvas of canvases) canvas.style.opacity = 0
        this.begin(...layout)
        this.draw(0.3, document.createElement('div'))
        this.isWarming = true
        requestAnimationFrame(() => requestAnimationFrame(() => {
            for (const canvas of canvases) canvas.style.opacity = ''
            // Unless a turn has begun on them meanwhile.
            if (this.isWarming) this.end()
        }))
    }
    // `earlier` is the page turning, and `back`, on a two-page spread, a copy of the later spread, whose
    // near page is printed on its other side.
    draw(progress, earlier, back) {
        const { width, height, columns } = this.geometry
        const fold = foldAt(progress, this.geometry)
        const { hinge, way, normal, middle, reflect, turned, kept } = fold
        const [paper, shade] = this.#context
        for (const context of [paper, shade])
            context.clearRect(-this.box.x, -this.box.y, this.view.width, this.view.height)

        const still = columns === 2 ? pathOf(way > 0
            ? [[0, 0], [hinge, 0], [hinge, height], [0, height]]
            : [[hinge, 0], [width, 0], [width, height], [hinge, height]]) : ''
        earlier.style.clipPath = `path("${still}${pathOf(kept)}")`
        if (!turned.length) {
            if (back) back.style.clipPath = 'path("M0 0Z")'
            return
        }

        const flap = turned.map(reflect)
        // How far the page's edge is from the fold: how big the curl is.
        const reach = Math.max(1, ...turned.map(fold.past))
        const lifted = Math.sin(Math.PI * Math.min(1, Math.max(0, progress)))
        const at = distance => [middle[0] + normal[0] * distance, middle[1] + normal[1] * distance]
        const gradient = (context, from, to, stops) => {
            const made = context.createLinearGradient(...at(from), ...at(to))
            for (const [offset, color] of stops) made.addColorStop(offset, color)
            return made
        }

        // The shadow the lifted page throws on the one being uncovered.
        paper.save()
        trace(paper, turned)
        paper.clip()
        const fall = Math.min(reach, SHADOW * (0.5 + 1.5 * lifted))
        paper.fillStyle = gradient(paper, 0, fall, [[0, `rgba(0,0,0,${0.34 * lifted + 0.04})`], [0.4, `rgba(0,0,0,${0.12 * lifted})`], [1, 'rgba(0,0,0,0)']])
        paper.fillRect(0, 0, width, height)
        paper.restore()

        // The turned page's own paper, and its shadow on the page it comes over. A single page has nothing
        // to land on, so it goes as it finishes turning.
        const solid = columns === 2 ? 1 : 1 - Math.max(0, (progress - 0.8) / 0.2)
        paper.save()
        paper.globalAlpha = solid
        paper.shadowColor = `rgba(0,0,0,${0.32 * lifted})`
        paper.shadowBlur = SHADOW * Math.min(devicePixelRatio, 2) * 0.8
        trace(paper, flap)
        paper.fillStyle = this.colors.page
        paper.fill()
        paper.restore()

        if (back) {
            const flat = ([x, y]) => [2 * hinge - x, y]
            const [origin, right, down] = [[0, 0], [1, 0], [0, 1]].map(point => reflect(flat(point)))
            back.style.transformOrigin = '0 0'
            back.style.transform = `matrix(${right[0] - origin[0]}, ${right[1] - origin[1]}, ${down[0] - origin[0]}, ${down[1] - origin[1]}, ${origin[0]}, ${origin[1]})`
            back.style.clipPath = `path("${pathOf(turned.map(flat))}")`
        }

        // The roll of the paper: dark at the fold, a sheen just past it, and a soft shade to its edge.
        shade.save()
        shade.globalAlpha = solid
        trace(shade, flap)
        shade.clip()
        const dark = this.colors.isDark ? 1.5 : 1
        const roll = 0.35 + 0.65 * lifted
        shade.fillStyle = gradient(shade, 0, -reach, [
            [0, `rgba(0,0,0,${0.26 * dark * roll})`], [0.07, `rgba(0,0,0,${0.1 * dark * roll})`],
            [0.16, `rgba(255,255,255,${(this.colors.isDark ? 0.07 : 0.4) * roll})`], [0.32, `rgba(0,0,0,${0.03 * dark * roll})`],
            [1, `rgba(0,0,0,${0.13 * dark * lifted})`],
        ])
        shade.fillRect(-width, -height, width * 3, height * 3)
        shade.restore()

        // And the page still lying down darkens a little as it bends up into the fold.
        shade.save()
        trace(shade, kept)
        shade.clip()
        shade.fillStyle = gradient(shade, 0, -Math.min(60, reach), [[0, `rgba(0,0,0,${0.1 * dark * lifted})`], [1, 'rgba(0,0,0,0)']])
        shade.globalCompositeOperation = 'destination-over'
        shade.fillRect(0, 0, width, height)
        shade.restore()
    }
}
