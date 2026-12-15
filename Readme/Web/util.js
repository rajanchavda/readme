// Small helpers shared by bridge.js, the format adapters and the renderers.

export const withTimeout = (promise, ms, label) => {
    let timer
    const timeout = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${label} timed out`)), ms)
    })
    return Promise.race([promise, timeout]).finally(() => clearTimeout(timer))
}

export const finite = (value, fallback = 0) => Number.isFinite(value) ? value : fallback
