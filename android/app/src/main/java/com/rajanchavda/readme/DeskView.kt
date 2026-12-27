package com.rajanchavda.readme

import android.content.Context
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.ViewConfiguration
import android.widget.FrameLayout
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Holds the book and what lies over it, and turns its pages by the finger. The page gets every touch
 * until one goes sideways, and none of that one after. This is told here rather than in the page, as
 * a page busy with its layout can be too late to tell, and the frame that was touched may be gone
 * before the finger is.
 */
class DeskView(context: Context) : FrameLayout(context) {
    /** Whether a finger going sideways now would turn the page: not while words are selected. */
    var canSwipe: () -> Boolean = { true }
    /** A swipe began, to the left or not. */
    var onSwipe: (Boolean) -> Unit = {}
    /** The finger moved, by this many pixels across since it came down. */
    var onDrag: (Float) -> Unit = {}
    /** It lifted, at this many pixels a second. */
    var onLift: (Float) -> Unit = {}

    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var isUndecided = false
    private var isTaken = false
    private var hasToldPage = false
    private var startX = 0f
    private var startY = 0f
    private var tracker: VelocityTracker? = null

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                isUndecided = true
                hasToldPage = false
                startX = event.x
                startY = event.y
                tracker = VelocityTracker.obtain().apply { addMovement(event) }
            }
            MotionEvent.ACTION_MOVE -> {
                tracker?.addMovement(event)
                if (isUndecided) decide(event)
                if (isTaken) onDrag(event.x - startX)
            }
            MotionEvent.ACTION_POINTER_DOWN -> isUndecided = false
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val wasTaken = isTaken
                isUndecided = false
                isTaken = false
                tracker?.run {
                    addMovement(event)
                    computeCurrentVelocity(1000)
                    if (wasTaken) onLift(if (event.actionMasked == MotionEvent.ACTION_UP) xVelocity else 0f)
                    recycle()
                }
                tracker = null
                if (wasTaken) return true
            }
        }
        if (!isTaken) return super.dispatchTouchEvent(event)
        // The page is told its touch ended, once, so it isn't left waiting for the rest.
        if (!hasToldPage) {
            hasToldPage = true
            val cancel = MotionEvent.obtain(event).apply { action = MotionEvent.ACTION_CANCEL }
            super.dispatchTouchEvent(cancel)
            cancel.recycle()
        }
        return true
    }

    /** Once the finger has gone far enough to tell: a swipe goes sideways, before a long press selects words. */
    private fun decide(event: MotionEvent) {
        val dx = event.x - startX
        val dy = event.y - startY
        if (hypot(dx, dy) < slop) return
        isUndecided = false
        val isLongPress = event.eventTime - event.downTime >= ViewConfiguration.getLongPressTimeout()
        if (abs(dx) <= abs(dy) || isLongPress || !canSwipe()) return
        isTaken = true
        onSwipe(dx < 0)
    }
}
