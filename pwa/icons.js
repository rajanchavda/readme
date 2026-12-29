// The toolbar's line icons, drawn on a 24-unit square.
const PATHS = {
    back: 'M15 5l-7 7 7 7',
    contents: 'M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01',
    search: 'M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM16 16l4.5 4.5',
    marker: 'M7 4h10v16l-5-4-5 4z',
    highlights: 'M4 20h7M14.5 4.5l5 5L10 19H5v-5z',
    more: 'M5 12h.01M12 12h.01M19 12h.01',
    fullscreen: 'M14 4h6v6M20 4l-7 7M10 20H4v-6M4 20l7-7',
    add: 'M12 5v14M5 12h14',
    close: 'M6 6l12 12M18 6L6 18',
    keys: 'M3 7h18v10H3zM7 14h10M7 10.5h.01M10.3 10.5h.01M13.6 10.5h.01M17 10.5h.01',
}
export const icon = name => {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    svg.setAttribute('viewBox', '0 0 24 24')
    svg.setAttribute('aria-hidden', 'true')
    svg.classList.add('icon', `icon-${name}`)
    const path = document.createElementNS('http://www.w3.org/2000/svg', 'path')
    path.setAttribute('d', PATHS[name])
    svg.append(path)
    return svg
}
// Puts its icon in every element that names one.
export const drawIcons = root => {
    for (const element of root.querySelectorAll('[data-icon]')) element.prepend(icon(element.dataset.icon))
}
