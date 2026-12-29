// Keeps the whole app on the phone, so it opens with no connection. files.js names every file and a
// version made from their contents, so a changed file is a new version, which replaces the old one whole.
importScripts('files.js')
const CACHE = `readme-${VERSION}`

self.addEventListener('install', event => event.waitUntil((async () => {
    const cache = await caches.open(CACHE)
    await cache.addAll(FILES.map(file => new Request(file, { cache: 'no-cache' })))
    await self.skipWaiting()
})()))

self.addEventListener('activate', event => event.waitUntil((async () => {
    for (const key of await caches.keys()) if (key.startsWith('readme-') && key !== CACHE) await caches.delete(key)
    await self.clients.claim()
})()))

self.addEventListener('fetch', event => {
    if (event.request.method !== 'GET' || new URL(event.request.url).origin !== location.origin) return
    event.respondWith((async () => {
        const cache = await caches.open(CACHE)
        return await cache.match(event.request, { ignoreSearch: true }) ?? fetch(event.request)
    })())
})
