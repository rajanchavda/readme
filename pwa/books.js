// The shelf's storage, on this device alone: each book's details in one IndexedDB store and its file
// in another, so listing the shelf never loads a file. Also how the shared reader (Readme/Web) gets a
// book: it fetches one from the apps' own scheme with the queries in BookRead.swift, and here `fetch`
// answers those from the store.
const DATABASE = 'readme'
const ORIGIN = 'https://readme-book.invalid/'

const asPromise = request => new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
})

let database = null
const openDatabase = () => database ??= (() => {
    const request = indexedDB.open(DATABASE, 1)
    request.onupgradeneeded = () => {
        request.result.createObjectStore('books', { keyPath: 'id' })
        request.result.createObjectStore('files')
    }
    return asPromise(request)
})()

// Runs `change` over both stores, and resolves once it's safely written.
const write = async change => {
    const transaction = (await openDatabase()).transaction(['books', 'files'], 'readwrite')
    const done = new Promise((resolve, reject) => {
        transaction.oncomplete = () => resolve()
        transaction.onabort = () => reject(transaction.error)
    })
    change(transaction.objectStore('books'), transaction.objectStore('files'))
    return done
}

const read = async (store, run) => asPromise(run((await openDatabase()).transaction(store).objectStore(store)))

export const allBooks = () => read('books', store => store.getAll())
export const bookOf = id => read('books', store => store.get(id))
export const addBook = (book, file) => write((books, files) => { books.put(book); files.put(file, book.id) })
export const removeBook = id => write((books, files) => { books.delete(id); files.delete(id) })
export const updateBook = (id, changes) => write(books => {
    const request = books.get(id)
    // A book removed from the shelf meanwhile stays removed.
    request.onsuccess = () => { if (request.result) books.put({ ...request.result, ...changes }) }
})

// Files the reader may ask for, by id: one being added isn't in the store yet.
const served = new Map()
export const serve = async (id, file) => {
    served.set(id, file ?? await read('files', store => store.get(id)))
    if (!served.get(id)) throw new Error('The book\'s file is missing')
    return ORIGIN + id
}
export const stopServing = id => served.delete(id)

const realFetch = globalThis.fetch.bind(globalThis)
globalThis.fetch = async (input, options) => {
    const address = String(input?.url ?? input)
    if (!address.startsWith(ORIGIN)) return realFetch(input, options)
    const url = new URL(address)
    const file = served.get(url.pathname.slice(1))
    if (!file) return new Response(null, { status: 404 })
    if (url.searchParams.has('length')) return new Response(String(file.size))
    if (url.searchParams.has('from'))
        return new Response(file.slice(Number(url.searchParams.get('from')), Number(url.searchParams.get('to'))))
    return new Response(file)
}
