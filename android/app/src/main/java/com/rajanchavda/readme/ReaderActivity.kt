package com.rajanchavda.readme

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.PixelCopy
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.webkit.WebView
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.io.File
import java.io.IOException
import java.io.InputStream
import kotlin.concurrent.thread
import kotlin.math.abs
import org.json.JSONObject

/**
 * The prototype: one book, open, with pages to turn and words to highlight. It's here to try what's
 * risky on Android (a finger that both turns and selects, and pictures of pages quick enough to curl),
 * so there's no library, and nothing is remembered once it closes.
 */
class ReaderActivity : Activity() {
    private lateinit var root: LinearLayout
    private lateinit var desk: DeskView
    private lateinit var turnView: TurnView
    private lateinit var highlightBar: LinearLayout
    private lateinit var info: TextView
    lateinit var book: BookWebView
        private set
    private val server by lazy { BookServer(assets) }
    private val main = Handler(Looper.getMainLooper())

    private var isPageReady = false
    private var file: File? = null
    private var isOpen = false
    /** Width over height of a page, for a book of fixed pages. */
    private var pageAspect: Double? = null
    private var theme = Theme.Paper
    private var fontSize = 18.0

    // Read by the tests too.
    var location: JSONObject? = null
        private set
    var selection: JSONObject? = null
        private set
    var columns = 0
        private set
    var highlightCount = 0
        private set
    var error: String? = null
        private set
    /** How long each step of the last turns took, in milliseconds. */
    val timings = mutableMapOf<String, Long>()
    val isTurning get() = turn != null

    // MARK: Building

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WebView.setWebContentsDebuggingEnabled(true)
        book = BookWebView(this, server)
        turnView = TurnView(this).apply { visibility = View.GONE }
        highlightBar = LinearLayout(this).apply {
            visibility = View.GONE
            elevation = dp(6f)
            setPadding(dp(6f).toInt(), 0, dp(6f).toInt(), 0)
        }
        desk = DeskView(this).apply {
            onDrag = ::dragged
            onLift = ::lifted
            addView(book)
            addView(turnView)
            addView(highlightBar, FrameLayout.LayoutParams(WRAP, WRAP))
        }
        info = TextView(this).apply {
            gravity = Gravity.CENTER
            textSize = 12f
        }
        val bar = LinearLayout(this).apply {
            gravity = Gravity.CENTER
            for ((label, action) in listOf<Pair<String, () -> Unit>>(
                "Open" to ::pickBook,
                "EPUB" to { openSample("long.epub") },
                "PDF" to { openSample("pdf-book.pdf") },
                "A−" to { resizeText(-2) },
                "A+" to { resizeText(2) },
                "Theme" to { theme = theme.next; applyTheme(); applyLayout() },
            )) addView(barButton(label, action), LinearLayout.LayoutParams(0, WRAP, 1f))
        }
        root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(desk, LinearLayout.LayoutParams(FILL, 0, 1f))
            addView(info, LinearLayout.LayoutParams(FILL, WRAP))
            addView(bar, LinearLayout.LayoutParams(FILL, WRAP))
            setOnApplyWindowInsetsListener { view, insets ->
                val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
                WindowInsets.CONSUMED
            }
        }
        setContentView(root)
        applyTheme()

        book.onReady = { isPageReady = true; openIfReady() }
        book.onMessage = ::hear
        // The system can end the page's process to get its memory back. Start over rather than crash.
        book.onRendererGone = ::recreate
        book.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            if (right - left == oldRight - oldLeft && bottom - top == oldBottom - oldTop) return@addOnLayoutChangeListener
            // Pictures of the old size are no use, so a turn under way is dropped where it is.
            endTurn()
            hideHighlightBar()
            main.post { if (isOpen) { if (wantedColumns() != columns) applyLayout() } else openIfReady() }
        }
        openSample("long.epub")
    }

    override fun onDestroy() {
        turn?.animator?.cancel()
        main.removeCallbacksAndMessages(null)
        desk.removeView(book)
        book.destroy()
        super.onDestroy()
    }

    private fun barButton(label: String, action: () -> Unit) =
        Button(this, null, android.R.attr.borderlessButtonStyle).apply {
            text = label
            isAllCaps = false
            minWidth = 0
            minimumWidth = 0
            setOnClickListener { action() }
        }

    private fun applyTheme() {
        val page = theme.page or OPAQUE
        val ink = theme.ink or OPAQUE
        root.setBackgroundColor(page)
        book.setBackgroundColor(page)
        info.setTextColor(ink)
        val bar = root.getChildAt(2) as LinearLayout
        for (i in 0 until bar.childCount) (bar.getChildAt(i) as Button).setTextColor(ink)
        val light = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
            WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        window.insetsController?.setSystemBarsAppearance(if (theme == Theme.Night) 0 else light, light)
    }

    // MARK: Opening

    fun openSample(name: String) = openCopy { assets.open("samples/$name") }

    private fun pickBook() {
        // Some file apps don't know an EPUB's type, so anything can be picked, and the page says if it can't be read.
        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), PICK_BOOK)
    }

    @Deprecated("The plain Activity's way, which spares the prototype a library")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        val uri: Uri = data?.data?.takeIf { requestCode == PICK_BOOK && resultCode == RESULT_OK } ?: return
        openCopy { contentResolver.openInputStream(uri) ?: throw IOException("The file can't be read") }
    }

    /** Opens a copy of a book, as what a file app hands over can only be read from start to end. */
    private fun openCopy(source: () -> InputStream) {
        val copy = File(cacheDir, "book-${SystemClock.elapsedRealtimeNanos()}")
        thread {
            val failure = try {
                cacheDir.listFiles { old -> old.name.startsWith("book-") }?.forEach { it.delete() }
                source().use { from -> copy.outputStream().use(from::copyTo) }
                null
            } catch (e: IOException) {
                e
            } catch (e: SecurityException) {
                e
            }
            main.post {
                if (isDestroyed) return@post
                if (failure != null) return@post fail(failure)
                endTurn()
                hideHighlightBar()
                file = copy
                location = null
                selection = null
                pageAspect = null
                highlightCount = 0
                error = null
                isOpen = false
                isPageReady = false
                info.text = "Opening…"
                // A page opens one book, so each book gets a new one.
                book.load()
            }
        }
    }

    private fun openIfReady() {
        val file = file ?: return
        if (!isPageReady || isOpen || book.width == 0 || book.height == 0) return
        isPageReady = false
        val started = SystemClock.elapsedRealtime()
        columns = wantedColumns()
        val url = BookWebView.js(server.serve(file))
        book.call("readmeBridge.open($url, null, ${layoutArguments()}).then(location => ({ location, info: readmeBridge.bookInfo() }))") { result ->
            if (this.file != file) return@call
            result.onSuccess { value ->
                val opened = value as JSONObject
                timings["open"] = SystemClock.elapsedRealtime() - started
                location = opened.optJSONObject("location")
                pageAspect = opened.getJSONObject("info").optDouble("pageAspect").takeIf { !it.isNaN() }
                isOpen = true
                showInfo()
                if (wantedColumns() != columns) applyLayout()
            }.onFailure(::fail)
        }
    }

    private fun fail(problem: Throwable) {
        error = problem.message ?: problem.toString()
        info.text = "Couldn't open the book: $error"
    }

    // MARK: Layout

    private fun wantedColumns(): Int {
        // A CSS pixel is a density-independent one.
        val width = book.width / density
        val height = book.height / density
        return pageAspect?.let { SpreadLayout.pdfColumns(width, height, it) } ?: SpreadLayout.columns(width, height, fontSize)
    }

    private fun layoutArguments() = listOf(readingCss(theme, fontSize), columns, SpreadLayout.columnWidth(fontSize), theme.id)
        .joinToString(transform = BookWebView::js)

    private fun applyLayout() {
        if (!isOpen) return
        endTurn()
        hideHighlightBar()
        columns = wantedColumns()
        book.call("readmeBridge.applyStyles(${layoutArguments()}).then(() => readmeBridge.location())") { result ->
            (result.getOrNull() as? JSONObject)?.let { location = it }
            showInfo()
        }
    }

    private fun resizeText(by: Int) {
        fontSize = (fontSize + by).coerceIn(12.0, 36.0)
        applyLayout()
    }

    private fun showInfo() {
        val at = location ?: return
        val times = listOf("picture", "turn", "drawing").mapNotNull { name -> timings[name]?.let { "$name $it ms" } }
        info.text = (listOf("Page ${at.optInt("page")} of ${at.optInt("pageCount")}") + times).joinToString("  ·  ")
    }

    // MARK: What the page says

    private fun hear(message: JSONObject) {
        when (message.optString("type")) {
            "relocate" -> { location = message.optJSONObject("location"); showInfo() }
            "swipe" -> {
                byFinger = begin(forward = message.getDouble("dx") < 0)
                desk.takeFinger()
            }
            "tap" -> tapped(message.getDouble("x"), message.getString("spot"))
            "selection" -> {
                selection = message.takeIf { it.has("cfi") }
                selection?.let(::showHighlightBar) ?: hideHighlightBar()
            }
            "highlight" -> showHighlightBar(message)
        }
    }

    private fun tapped(x: Double, spot: String) {
        if (highlightBar.visibility == View.VISIBLE) return hideHighlightBar()
        if (spot == "own") return
        val share = x * density / book.width
        if (share < EDGE_SHARE) turnPage(forward = false) else if (share > 1 - EDGE_SHARE) turnPage(forward = true)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val forward = when (event.keyCode) {
            KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_PAGE_DOWN, KeyEvent.KEYCODE_SPACE -> true
            KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_PAGE_UP -> false
            else -> return super.dispatchKeyEvent(event)
        }
        if (event.action == KeyEvent.ACTION_DOWN) turnPage(forward)
        return true
    }

    // MARK: Turning

    /**
     * A turn under way. Going forward, a picture of the page lies over the book, which moves on beneath
     * it, and rolls away. Going back, the book moves back under a picture of the page, and a picture of
     * the page before unrolls over that.
     */
    private class Turn(val forward: Boolean) {
        /** The finger's way across the view, as a share of its width. */
        var drag = 0f
        /** Whether there's a picture up to follow the finger with. */
        var isShowing = false
        /** Set when the finger lifts: whether the page goes on over. */
        var goesOver: Boolean? = null
        var animator: ValueAnimator? = null
        val progress get() = if (forward) -drag else 1 - drag
    }
    private var turn: Turn? = null

    fun turnPage(forward: Boolean) = begin(forward)?.let { release(it, goesOver = true) }

    /** The turn the finger is making, until it lifts. */
    private var byFinger: Turn? = null

    private fun dragged(dx: Float) {
        val turn = byFinger ?: return
        turn.drag = dx / book.width
        if (turn.isShowing) turnView.progress = turn.progress
    }

    private fun lifted(pixelsPerSecond: Float) {
        val turn = byFinger ?: return
        byFinger = null
        val way = if (turn.forward) -1 else 1
        val speed = pixelsPerSecond / density * way
        release(turn, goesOver = speed > FLICK_SPEED || (speed > -FLICK_SPEED && turn.drag * way > TURN_SHARE))
    }

    private fun begin(forward: Boolean): Turn? {
        val at = location ?: return null
        if (!isOpen || turn != null || at.optBoolean(if (forward) "isAtEnd" else "isAtStart")) return null
        hideHighlightBar()
        val turn = Turn(forward)
        this.turn = turn
        val started = SystemClock.elapsedRealtime()
        copyPage { page ->
            if (this.turn !== turn) return@copyPage
            timings["picture"] = SystemClock.elapsedRealtime() - started
            if (page == null) {
                // Without a picture the page simply changes, if it's wanted.
                move(forward) { }
                endTurn()
                return@copyPage
            }
            turnView.show(page, null, theme.page, 0f)
            val moving = SystemClock.elapsedRealtime()
            move(forward) {
                if (this.turn !== turn) return@move
                timings["turn"] = SystemClock.elapsedRealtime() - moving
                if (forward) return@move showInfo()
                val drawing = SystemClock.elapsedRealtime()
                turnView.show(drawPage(), page, theme.page, 1f)
                timings["drawing"] = SystemClock.elapsedRealtime() - drawing
                showInfo()
                showing(turn)
            }
            if (forward) showing(turn)
        }
        return turn
    }

    private fun release(turn: Turn, goesOver: Boolean) {
        if (this.turn !== turn) return
        turn.goesOver = goesOver
        if (turn.isShowing) settle(turn, goesOver)
    }

    private fun showing(turn: Turn) {
        turn.isShowing = true
        turnView.progress = turn.progress
        turn.goesOver?.let { settle(turn, it) }
    }

    private fun settle(turn: Turn, goesOver: Boolean) {
        val from = turnView.progress
        val to = if (goesOver == turn.forward) 1f else 0f
        turn.animator = ValueAnimator.ofFloat(from, to).apply {
            duration = (TURN_MS * abs(to - from)).toLong().coerceAtLeast(80)
            addUpdateListener { turnView.progress = it.animatedValue as Float }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    if (this@ReaderActivity.turn !== turn) return
                    // A page let go falls back, and the book beneath goes back with it before it's uncovered.
                    if (goesOver) endTurn() else move(!turn.forward) { if (this@ReaderActivity.turn === turn) endTurn() }
                }
            })
            start()
        }
    }

    private fun endTurn() {
        val ending = turn
        turn = null
        ending?.animator?.cancel()
        turnView.hide()
    }

    /** Turns the book itself, and calls [done] once what it landed on will be in the next frame drawn. */
    private fun move(forward: Boolean, done: () -> Unit) {
        book.call(if (forward) "readmeBridge.next()" else "readmeBridge.previous()") { result ->
            (result.getOrNull() as? JSONObject)?.let { location = it }
            book.postVisualStateCallback(0, object : WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) = done()
            })
        }
    }

    /** A picture of the page as it is on the screen, from the graphics chip. */
    private fun copyPage(done: (Bitmap?) -> Unit) {
        val at = IntArray(2).also(book::getLocationInWindow)
        val area = Rect(at[0], at[1], at[0] + book.width, at[1] + book.height)
        val picture = Bitmap.createBitmap(book.width, book.height, Bitmap.Config.ARGB_8888)
        try {
            PixelCopy.request(window, area, picture, { done(picture.takeIf { _ -> it == PixelCopy.SUCCESS }) }, main)
        } catch (_: IllegalArgumentException) {
            // The window has nothing drawn yet.
            done(null)
        }
    }

    /** A picture of the page though something covers it, drawn by the processor, which is slower. */
    private fun drawPage(): Bitmap =
        Bitmap.createBitmap(book.width, book.height, Bitmap.Config.ARGB_8888).also { book.draw(Canvas(it)) }

    // MARK: Highlights

    /** The bar over selected words, or over a highlight that was tapped. Both messages have a `cfi` and a `rect`. */
    private fun showHighlightBar(target: JSONObject) {
        val cfi = target.getString("cfi")
        val words = target.optString("text")
        highlightBar.removeAllViews()
        highlightBar.background = GradientDrawable().apply {
            setColor(if (theme == Theme.Night) 0xFF3A3B3F.toInt() else Color.WHITE)
            cornerRadius = dp(12f)
        }
        fun add(label: String, color: Int, name: String, action: () -> Unit) = highlightBar.addView(
            barButton(label, action).apply {
                setTextColor(color)
                contentDescription = name
                if (label == DOT) textSize = 26f
            },
            LinearLayout.LayoutParams(if (label == DOT) dp(48f).toInt() else WRAP, WRAP))
        for ((name, color) in HIGHLIGHT_COLORS) add(DOT, color or OPAQUE, name) {
            // Without words it's a highlight being given another colour.
            if (words.isNotEmpty()) highlightCount++
            val text = words.ifEmpty { null }
            book.call("readmeBridge.addHighlight(${BookWebView.js(cfi)}, ${BookWebView.js(text)}, ${BookWebView.js("#%06X".format(color))})")
            putAway()
        }
        val ink = theme.ink or OPAQUE
        if (words.isNotEmpty()) add("Copy", ink, "Copy") {
            getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Readme", words))
            putAway()
        } else add("Remove", ink, "Remove") {
            highlightCount--
            book.call("readmeBridge.removeHighlight(${BookWebView.js(cfi)})")
            putAway()
        }
        highlightBar.visibility = View.VISIBLE
        val unlimited = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        highlightBar.measure(unlimited, unlimited)
        val rect = target.getJSONObject("rect")
        val top = rect.getDouble("y") * density
        val bottom = top + rect.getDouble("height") * density
        val middle = (rect.getDouble("x") + rect.getDouble("width") / 2) * density
        val gap = dp(12f)
        val above = top - highlightBar.measuredHeight - gap
        // Below the words, past the selection's handles, when there's no room above.
        val y = if (above >= 0) above else bottom + gap * 3
        highlightBar.x = (middle - highlightBar.measuredWidth / 2.0)
            .coerceIn(0.0, maxOf(0, book.width - highlightBar.measuredWidth).toDouble()).toFloat()
        highlightBar.y = y.coerceIn(0.0, maxOf(0, book.height - highlightBar.measuredHeight).toDouble()).toFloat()
    }

    private fun putAway() {
        hideHighlightBar()
        selection = null
        book.call("readmeBridge.clearSelection()")
    }

    private fun hideHighlightBar() {
        highlightBar.visibility = View.GONE
    }

    private val density get() = resources.displayMetrics.density.toDouble()
    private fun dp(value: Float) = value * resources.displayMetrics.density

    private companion object {
        const val PICK_BOOK = 1
        const val FILL = LinearLayout.LayoutParams.MATCH_PARENT
        const val WRAP = LinearLayout.LayoutParams.WRAP_CONTENT
        const val OPAQUE = 0xFF000000.toInt()
        const val DOT = "⬤"
        /** How far in from each side a tap turns the page. */
        const val EDGE_SHARE = 0.25
        /** How far across a page has to be pulled to go over. */
        const val TURN_SHARE = 0.3f
        /** How fast a finger has to go to flick it over, in density-independent pixels a second. */
        const val FLICK_SPEED = 300.0
        const val TURN_MS = 420f
        /** The shades the other apps give a new highlight on paper (HighlightColor.swift). */
        val HIGHLIGHT_COLORS = listOf("Yellow" to 0xF2C744, "Green" to 0x4FB36A, "Blue" to 0x3D8FD1, "Pink" to 0xE8618C)
    }
}
