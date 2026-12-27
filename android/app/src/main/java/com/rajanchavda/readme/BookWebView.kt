package com.rajanchavda.readme

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Rect
import android.view.ActionMode
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject

/** The web view the book is drawn in, driven through `readmeBridge` (BookWebView.swift, BookWebView.cs). */
@SuppressLint("SetJavaScriptEnabled", "ViewConstructor")
class BookWebView(context: Context, private val server: BookServer) : WebView(context) {
    /** What the page tells the app, but for `ready` and replies to [call]. */
    var onMessage: (JSONObject) -> Unit = {}
    var onReady: () -> Unit = {}
    var onRendererGone: () -> Unit = {}

    private val replies = mutableMapOf<Int, (Result<Any?>) -> Unit>()
    private var lastCall = 0

    init {
        settings.javaScriptEnabled = true
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.setSupportZoom(false)
        // The reader has its own text size. The system's would scale the book behind the layout's back.
        settings.textZoom = 100
        overScrollMode = View.OVER_SCROLL_NEVER
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
        webViewClient = Client()
        check(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            "Android System WebView is too old. Update it in the Play Store."
        }
        WebViewCompat.addWebMessageListener(this, "readmeAndroid", setOf(BookServer.ORIGIN)) { _, message, _, isMainFrame, _ ->
            // Only the reader page may talk to the app, not a book's own pages in their frames.
            if (isMainFrame) message.data?.let { receive(JSONObject(it)) }
        }
    }

    fun load() {
        replies.clear()
        loadUrl(BookServer.ORIGIN + BookServer.READER_PATH)
    }

    /** Runs [expression] in the page, waits for its promise and hands back its value on the main thread. */
    fun call(expression: String, done: (Result<Any?>) -> Unit = {}) {
        val id = ++lastCall
        replies[id] = done
        evaluateJavascript("""
            Promise.resolve().then(() => ($expression)).then(
                value => ({ ok: true, value: value ?? null }),
                error => ({ ok: false, error: String(error?.message ?? error) }),
            ).then(reply => readmeAndroid.postMessage(JSON.stringify({ type: 'reply', id: $id, ...reply })))
        """.trimIndent(), null)
    }

    private fun receive(message: JSONObject) {
        when (message.optString("type")) {
            "ready" -> onReady()
            "reply" -> replies.remove(message.getInt("id"))?.invoke(
                if (message.getBoolean("ok")) Result.success(message.get("value").takeIf { it != JSONObject.NULL })
                else Result.failure(IllegalStateException(message.getString("error"))))
            else -> onMessage(message)
        }
    }

    // Selecting words shows Readme's own bar, so the system's floating one is kept, as ending it would
    // end the selection, but left with nothing in it to show.
    override fun startActionMode(callback: ActionMode.Callback, type: Int): ActionMode? =
        super.startActionMode(EmptyActionMode(callback), type)

    private class EmptyActionMode(private val inner: ActionMode.Callback) : ActionMode.Callback2() {
        override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
            val created = inner.onCreateActionMode(mode, menu)
            menu.clear()
            return created
        }
        override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean {
            inner.onPrepareActionMode(mode, menu)
            menu.clear()
            return true
        }
        override fun onActionItemClicked(mode: ActionMode, item: MenuItem) = inner.onActionItemClicked(mode, item)
        override fun onDestroyActionMode(mode: ActionMode) = inner.onDestroyActionMode(mode)
        override fun onGetContentRect(mode: ActionMode, view: View, outRect: Rect) =
            if (inner is ActionMode.Callback2) inner.onGetContentRect(mode, view, outRect)
            else super.onGetContentRect(mode, view, outRect)
    }

    private inner class Client : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest) = server.respond(request.url)

        // foliate puts each chapter in a frame of its own, at a blob: address. Nothing else may be gone to.
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
            request.isForMainFrame || request.url.scheme !in setOf("blob", "about")

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            onRendererGone()
            return true
        }
    }

    companion object {
        /** [value] as a JavaScript literal. */
        fun js(value: Any?): String = when (value) {
            null -> "null"
            is String -> JSONObject.quote(value)
            else -> value.toString()
        }
    }
}
