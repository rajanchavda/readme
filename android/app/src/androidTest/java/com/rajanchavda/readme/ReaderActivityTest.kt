package com.rajanchavda.readme

import android.graphics.Bitmap
import android.graphics.Point
import android.os.SystemClock
import android.util.Log
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import java.io.File
import kotlin.math.abs
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Reads a book with real touches, and keeps a picture of each step for a person to look at. */
@RunWith(AndroidJUnit4::class)
class ReaderActivityTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private lateinit var scenario: ActivityScenario<ReaderActivity>

    @Before fun open() {
        scenario = ActivityScenario.launch(ReaderActivity::class.java)
        waitFor("the EPUB to open") { it.location != null || it.error != null }
        assertEquals(null, read { it.error })
        settle()
    }

    @After fun close() {
        device.unfreezeRotation()
        scenario.close()
    }

    private fun <T> read(what: (ReaderActivity) -> T): T {
        var value: Result<T>? = null
        scenario.onActivity { value = runCatching { what(it) } }
        return value!!.getOrThrow()
    }

    private fun waitFor(what: String, seconds: Int = 30, until: (ReaderActivity) -> Boolean) {
        val end = SystemClock.elapsedRealtime() + seconds * 1000
        while (!read(until)) {
            if (SystemClock.elapsedRealtime() > end) {
                shoot("failed")
                throw AssertionError("Waited $seconds seconds for $what")
            }
            SystemClock.sleep(50)
        }
    }

    private fun settle() {
        waitFor("the turn to end") { !it.isTurning }
        SystemClock.sleep(500)
    }

    /**
     * How far through the book the page on show starts. Not its page number: an EPUB's are the same
     * length on any screen, so on a phone two pages running can both be "page 1".
     */
    private fun place() = read(::placeOf)

    private fun placeOf(activity: ReaderActivity) = activity.location!!.getDouble("fraction")

    /** A point in the book, by its share of the way across and down. */
    private fun at(x: Double, y: Double): Point = read {
        val corner = IntArray(2).also(it.book::getLocationOnScreen)
        Point(corner[0] + (it.book.width * x).toInt(), corner[1] + (it.book.height * y).toInt())
    }

    /** The middle of a word about halfway down the page, where a long press is sure to select one. */
    private fun word(): Point {
        var share: Result<Any?>? = null
        scenario.onActivity { activity ->
            activity.book.call(WORD) { share = it }
        }
        waitFor("a word on the page", 5) { share != null }
        val found = share!!.getOrThrow() as JSONObject
        return at(found.getDouble("x"), found.getDouble("y"))
    }

    private fun swipe(from: Double, to: Double, steps: Int = 20) {
        val a = at(from, 0.5)
        val b = at(to, 0.5)
        device.swipe(a.x, a.y, b.x, b.y, steps)
    }

    private fun shoot(name: String) {
        val folder = instrumentation.targetContext.getExternalFilesDir("shots")!!
        val picture = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(folder, "$name.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun report(what: String) = Log.i("ReadmeCheck", "$what: ${read { "${it.timings} columns=${it.columns} ${it.location}" }}")

    @Test fun turnsPagesByFinger() {
        report("opened")
        shoot("epub-1-opened")
        val first = place()
        swipe(0.8, 0.2)
        settle()
        val second = place()
        assertTrue("a swipe left goes on: $first to $second", second > first)
        report("swiped on")
        shoot("epub-2-next")
        swipe(0.2, 0.8)
        settle()
        assertEquals("a swipe right goes back", first, place(), SAME)
        report("swiped back")

        // Pulled a little way, held, and let go.
        val a = at(0.6, 0.5)
        val b = at(0.5, 0.5)
        device.swipe(arrayOf(a, b, b, b), 30)
        settle()
        assertEquals("a small pull falls back", first, place(), SAME)

        at(0.95, 0.5).let { device.click(it.x, it.y) }
        waitFor("a tap at the edge to turn") { abs(placeOf(it) - second) < SAME }
        settle()
        at(0.05, 0.5).let { device.click(it.x, it.y) }
        waitFor("a tap at the other edge to go back") { abs(placeOf(it) - first) < SAME }
    }

    @Test fun showsAPageHalfTurned() {
        // Past the first pages, where there's a full page of text.
        repeat(3) { swipe(0.8, 0.2); settle() }
        val from = at(0.9, 0.5)
        val to = at(0.45, 0.5)
        val finger = Thread { device.swipe(arrayOf(from, to, to, to, to, to, to), 60) }
        finger.start()
        waitFor("a turn to start") { it.isTurning }
        SystemClock.sleep(1500)
        shoot("epub-3-turning")
        finger.join()
        settle()
    }

    @Test fun highlightsWordsPickedByALongPress() {
        repeat(3) { swipe(0.8, 0.2); settle() }
        val before = place()
        val word = word()
        device.swipe(word.x, word.y, word.x, word.y, 200)
        waitFor("words to be selected", 10) { it.selection != null }
        SystemClock.sleep(500)
        shoot("epub-4-selected")
        assertEquals("selecting doesn't turn the page", before, place(), SAME)
        val yellow = device.wait(Until.findObject(By.desc("Yellow")), 5000)
        assertNotNull("the highlight bar", yellow)
        yellow.click()
        waitFor("the highlight to be made", 5) { it.highlightCount == 1 && it.selection == null }
        SystemClock.sleep(500)
        shoot("epub-5-highlighted")
        swipe(0.8, 0.2)
        settle()
        assertTrue("the page still turns afterwards", place() > before)
    }

    @Test fun laysTheBookOutAgainWhenTurnedRound() {
        repeat(3) { swipe(0.8, 0.2); settle() }
        val wasWide = read { it.book.width > it.book.height }
        if (device.isNaturalOrientation) device.setOrientationLeft() else device.setOrientationNatural()
        waitFor("the screen to turn round") { (it.book.width > it.book.height) != wasWide }
        SystemClock.sleep(3000)
        report("turned round")
        shoot("epub-6-turned-round")
        val at = place()
        swipe(0.8, 0.2)
        settle()
        assertTrue("the page turns", place() > at)
    }

    @Test fun readsAPdf() {
        scenario.onActivity { it.openSample("pdf-book.pdf") }
        waitFor("the PDF to start opening") { it.location == null }
        waitFor("the PDF to open") { it.location != null || it.error != null }
        assertEquals(null, read { it.error })
        SystemClock.sleep(1500)
        report("PDF opened")
        val first = place()
        swipe(0.8, 0.2)
        settle()
        assertTrue("a swipe goes on", place() > first)
        report("PDF swiped on")
        shoot("pdf-1-next")
        swipe(0.2, 0.8)
        settle()
        assertEquals("and back", first, place(), SAME)
        report("PDF swiped back")
    }

    private companion object {
        const val SAME = 1e-6

        /** The word nearest the middle of the page on show, as shares of the way across and down. */
        const val WORD = """(() => {
            const doc = readmeBridge.currentDocument()
            const frame = doc.defaultView.frameElement.getBoundingClientRect()
            const words = [...doc.querySelectorAll('p')].flatMap(p => {
                const text = p.firstChild
                if (text?.nodeType !== 3) return []
                return [...text.data.matchAll(/\w{4,}/g)].map(match => {
                    const range = doc.createRange()
                    range.setStart(text, match.index)
                    range.setEnd(text, match.index + match[0].length)
                    const r = range.getBoundingClientRect()
                    return { x: (r.left + r.width / 2 + frame.left) / innerWidth, y: (r.top + r.height / 2 + frame.top) / innerHeight }
                })
            }).filter(({ x, y }) => x > 0.1 && x < 0.9 && y > 0.4 && y < 0.7)
            return words[Math.floor(words.length / 2)]
        })()"""
    }
}
