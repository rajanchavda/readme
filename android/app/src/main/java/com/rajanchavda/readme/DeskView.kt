package com.rajanchavda.readme

import android.content.Context
import android.view.MotionEvent
import android.view.VelocityTracker
import android.widget.FrameLayout

/**
 * Holds the book and what lies over it, and follows the finger through a turn. The page gets every
 * touch until it says one is a swipe ([takeFinger]), and none of that one after.
 */
class DeskView(context: Context) : FrameLayout(context) {
    /** The finger moved, by this many pixels across since it came down. */
    var onDrag: (Float) -> Unit = {}
    /** It lifted, at this many pixels a second. */
    var onLift: (Float) -> Unit = {}

    private var isDown = false
    private var isTaken = false
    private var hasToldPage = false
    private var startX = 0f
    private var lastX = 0f
    private var speed = 0f
    private var tracker: VelocityTracker? = null

    /**
     * Takes the finger over from the page. It may have lifted by the time the page has worked out
     * what it was doing, as a flick's has, so what it did is told all the same.
     */
    fun takeFinger() {
        onDrag(lastX - startX)
        if (!isDown) return onLift(speed)
        isTaken = true
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val wasTaken = isTaken
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                isDown = true
                hasToldPage = false
                startX = event.x
                lastX = event.x
                speed = 0f
                tracker = VelocityTracker.obtain().apply { addMovement(event) }
            }
            MotionEvent.ACTION_MOVE -> {
                lastX = event.x
                tracker?.addMovement(event)
                if (isTaken) onDrag(lastX - startX)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                tracker?.run {
                    addMovement(event)
                    computeCurrentVelocity(1000)
                    if (event.actionMasked == MotionEvent.ACTION_UP) speed = xVelocity
                    recycle()
                }
                tracker = null
                isDown = false
                isTaken = false
                if (wasTaken) onLift(speed)
            }
        }
        if (!wasTaken) return super.dispatchTouchEvent(event)
        // The page is told its touch ended, once, so it isn't left waiting for the rest.
        if (hasToldPage) return true
        hasToldPage = true
        val cancel = MotionEvent.obtain(event).apply { action = MotionEvent.ACTION_CANCEL }
        super.dispatchTouchEvent(cancel)
        cancel.recycle()
        return true
    }
}
