// Keeps the whole app on the phone, so it opens with no connection. files.js names every file and a
// version made from their contents, so a changed file is a new version, which replaces the old one whole.
// The version is in the address too (make_files.py puts it there), as a browser may otherwise answer with
// the list it kept from the last version.
importScripts('files.js?3e2fbdd8ed9c')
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

// A book shared to Readme from another app: kept for the shelf to add (shelf.js).
const takeShared = async request => {
    const cache = await caches.open('shared')
    const files = (await request.formData()).getAll('books')
    await Promise.all(files.map((file, index) =>
        cache.put(new URL(`shared/${index}-${encodeURIComponent(file.name)}`, location.href), new Response(file))))
    return Response.redirect('./?shared', 303)
}

self.addEventListener('fetch', event => {
    if (event.request.method === 'POST' && new URL(event.request.url).pathname.endsWith('/share')) {
        event.respondWith(takeShared(event.request))
        return
    }
    if (event.request.method !== 'GET' || new URL(event.request.url).origin !== location.origin) return
    event.respondWith((async () => {
        const cache = await caches.open(CACHE)
        return await cache.match(event.request, { ignoreSearch: true }) ?? fetch(event.request)
    })())
})
