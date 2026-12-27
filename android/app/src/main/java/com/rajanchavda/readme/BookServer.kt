package com.rajanchavda.readme

import android.content.res.AssetManager
import android.net.Uri
import android.webkit.WebResourceResponse
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.util.UUID

/**
 * Answers every request the reader page makes (BookScheme.swift, BookScheme.cs): the bundled web
 * folder, plus the open book at a path that changes with each open. Anything else is refused.
 *
 * The Mac and Windows apps use a `readme-book://` scheme. Android's WebView won't let a page of a
 * made-up scheme fetch or load modules, so this is an https address, in a domain that can't exist.
 */
class BookServer(private val assets: AssetManager) {
    private class Served(val path: String, val file: File)

    // Set on the main thread, read on the web view's.
    @Volatile private var book: Served? = null

    /** Makes [file] available to the page and returns the URL to fetch it from. */
    fun serve(file: File): String {
        val served = Served("/book/${UUID.randomUUID()}", file)
        book = served
        return ORIGIN + served.path
    }

    fun respond(url: Uri): WebResourceResponse {
        if (url.scheme != "https" || url.authority != HOST) return status(403, "Blocked")
        val path = url.path ?: return status(404, "Not Found")
        return try {
            if (path.startsWith("/book/")) respondBook(path, url.encodedQuery) else respondWeb(path)
        } catch (_: IOException) {
            status(404, "Not Found")
        }
    }

    private fun respondWeb(path: String): WebResourceResponse {
        // AssetManager refuses paths that leave the assets, but nothing here needs one that tries.
        if (path.split('/').any { it == ".." }) return status(404, "Not Found")
        val headers = if (path == READER_PATH) mapOf("Content-Security-Policy" to CONTENT_SECURITY_POLICY) else emptyMap()
        return ok(mimeType(path), assets.open("web$path"), headers)
    }

    private fun respondBook(path: String, query: String?): WebResourceResponse {
        val file = book?.takeIf { it.path == path }?.file ?: return status(404, "Not Found")
        return when (val read = BookRead.parse(query)) {
            BookRead.Whole -> ok("application/octet-stream", file.inputStream())
            BookRead.Length -> ok("text/plain", ByteArrayInputStream(file.length().toString().toByteArray()))
            is BookRead.Range -> RandomAccessFile(file, "r").use {
                val (from, to) = read.clamp(it.length())
                val bytes = ByteArray((to - from).toInt())
                it.seek(from)
                it.readFully(bytes)
                ok("application/octet-stream", ByteArrayInputStream(bytes))
            }
            BookRead.Invalid -> status(400, "Bad Request")
        }
    }

    private fun ok(type: String, body: InputStream, headers: Map<String, String> = emptyMap()) =
        WebResourceResponse(type, if (type.startsWith("text/")) "utf-8" else null, 200, "OK",
            headers + ("Cache-Control" to "no-store"), body)

    private fun status(code: Int, reason: String) =
        WebResourceResponse("text/plain", "utf-8", code, reason, emptyMap(), ByteArrayInputStream(ByteArray(0)))

    private fun mimeType(path: String) = when (path.substringAfterLast('.')) {
        "html" -> "text/html"
        "js", "mjs" -> "text/javascript"
        "css" -> "text/css"
        "wasm" -> "application/wasm"
        "ttf" -> "font/ttf"
        else -> "application/octet-stream"
    }

    companion object {
        private const val HOST = "readme-book.invalid"
        const val ORIGIN = "https://$HOST"
        const val READER_PATH = "/reader.html"
        /** The other apps' policy, for this origin. foliate requires a book's scripts to be blocked by it. */
        const val CONTENT_SECURITY_POLICY = "default-src 'self' blob:; script-src 'self' 'wasm-unsafe-eval'; " +
            "worker-src 'self' blob:; connect-src 'self' blob:; img-src 'self' blob: data:; " +
            "style-src 'self' blob: 'unsafe-inline'; font-src 'self' blob: data:"
    }
}
