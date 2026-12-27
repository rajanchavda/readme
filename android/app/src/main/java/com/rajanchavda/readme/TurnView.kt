package com.rajanchavda.readme

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.view.View
import kotlin.math.PI
import kotlin.math.sin

/**
 * Draws a page turning, over the book: [turning], a picture of the page, rolls up from its right edge
 * around a cylinder. What it uncovers is [under], or the web view beneath when that's null.
 *
 * A first version: with two pages across it rolls the whole spread, not the one page over the spine.
 */
class TurnView(context: Context) : View(context) {
    var turning: Bitmap? = null
        private set
    private var under: Bitmap? = null
    private var paper = 0

    /** 0 with the page flat, 1 with it gone off the left. */
    var progress = 0f
        set(value) {
            field = value.coerceIn(0f, 1f)
            invalidate()
        }

    private val picture = Paint(Paint.FILTER_BITMAP_FLAG)
    private val shade = Paint()
    private val mesh = FloatArray((COLUMNS + 1) * 2 * 2)

    fun show(turning: Bitmap, under: Bitmap?, paper: Int, progress: Float) {
        this.turning = turning
        this.under = under
        this.paper = paper or OPAQUE
        this.progress = progress
        visibility = VISIBLE
    }

    fun hide() {
        visibility = GONE
        turning = null
        under = null
    }

    override fun onDraw(canvas: Canvas) {
        val page = turning ?: return
        under?.let { canvas.drawBitmap(it, 0f, 0f, null) }
        if (progress <= 0f) return canvas.drawBitmap(page, 0f, 0f, null)
        if (progress >= 1f) return
        val width = width.toFloat()
        val height = height.toFloat()
        val radius = width * RADIUS_SHARE
        // Where the paper leaves the desk. The roll reaches a radius to its right.
        val fold = width - progress * (width + radius)
        val halfTurn = (PI * radius).toFloat()
        fun rolled(x: Float): Float {
            val along = x - fold
            return when {
                along <= 0 -> x
                along < halfTurn -> fold + radius * sin(along / radius)
                else -> fold - (along - halfTurn)
            }
        }
        for (i in 0..COLUMNS) {
            val x = rolled(width * i / COLUMNS)
            mesh[i * 2] = x
            mesh[i * 2 + 1] = 0f
            mesh[(COLUMNS + 1 + i) * 2] = x
            mesh[(COLUMNS + 1 + i) * 2 + 1] = height
        }
        // The roll's shadow on the page it uncovers.
        gradient(canvas, fold + radius * 0.6f, fold + radius * 2f, height, SHADOW, 0)
        canvas.drawBitmapMesh(page, COLUMNS, 1, mesh, 0, null, 0, picture)
        // The back of the paper, with the print faint through it, from its free edge round to the roll's side.
        val edge = rolled(width)
        val side = fold + radius
        if (edge < side && width - fold > halfTurn / 2) {
            gradient(canvas, edge - radius * 0.7f, edge, height, 0, SHADOW)
            shade.shader = null
            shade.color = (paper and 0xFFFFFF) or (0xE6 shl 24)
            canvas.drawRect(edge, 0f, side, height, shade)
            gradient(canvas, fold - radius * 0.5f, side, height, 0, SHADOW)
        }
    }

    private fun gradient(canvas: Canvas, from: Float, to: Float, height: Float, start: Int, end: Int) {
        shade.color = OPAQUE
        shade.shader = LinearGradient(from, 0f, to, 0f, start, end, Shader.TileMode.CLAMP)
        canvas.drawRect(from, 0f, to, height, shade)
    }

    private companion object {
        const val COLUMNS = 60
        const val RADIUS_SHARE = 0.07f
        const val SHADOW = 0x33000000
        const val OPAQUE = 0xFF000000.toInt()
    }
}
