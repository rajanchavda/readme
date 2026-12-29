// What the shelf and the reading page share: making elements, dialogs, and passing words.
export const $ = id => document.getElementById(id)

// `make('button', { className: 'x', onclick }, 'Words', otherElement)`
export const make = (tag, properties = {}, ...children) => {
    const element = Object.assign(document.createElement(tag), properties)
    element.append(...children.filter(child => child !== null && child !== undefined))
    return element
}

// Every dialog closes by a click outside it, as well as by Esc.
export const setUpDialogs = () => {
    for (const dialog of document.querySelectorAll('dialog'))
        dialog.addEventListener('click', event => { if (event.target === dialog) dialog.close() })
}

let noticeTimer
export const say = (text, seconds = 5) => {
    const notice = $('notice')
    clearTimeout(noticeTimer)
    notice.textContent = text ?? ''
    notice.hidden = !text
    if (text && seconds) noticeTimer = setTimeout(() => { notice.hidden = true }, seconds * 1000)
}

// Case and accents aside, as the other apps compare names (ShelfSearch.swift).
export const fold = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()

export const isTouch = () => matchMedia('(pointer: coarse)').matches
export const isMac = /Mac|iPhone|iPad/.test(navigator.platform)

// Hands a file to the person: the share sheet on a phone or tablet, a download elsewhere. Call it
// straight from a click, as a browser allows neither otherwise.
export const handOver = async file => {
    if (isTouch() && navigator.canShare?.({ files: [file] })) {
        try {
            return await navigator.share({ files: [file] })
        } catch (error) {
            if (error.name === 'AbortError') return
            console.warn(error)
        }
    }
    const url = URL.createObjectURL(file)
    const link = make('a', { href: url, download: file.name })
    document.body.append(link)
    link.click()
    link.remove()
    setTimeout(() => URL.revokeObjectURL(url), 60000)
}
