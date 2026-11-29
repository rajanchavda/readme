// The renderer for books of fixed pages, around foliate's fixed-layout.js. It gets the same interface
// as renderers/reflowable.js (atStart, atEnd, render(), rendered, contents(), feet, setStyles, goTo) in Phase
// 3 of the PDF plan. No format opens with it yet.

export const makeRenderer = () => {
    throw new Error('Books of fixed pages are not supported yet')
}
