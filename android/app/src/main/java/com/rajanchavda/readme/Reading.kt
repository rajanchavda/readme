package com.rajanchavda.readme

/** A theme's colours, as the other apps have them (ReadingCSS.swift, ReadingCss.cs). */
enum class Theme(val page: Int, val ink: Int, val soft: Int) {
    Paper(0xF8F5EE, 0x2B261F, 0x8A7C66),
    Sepia(0xEFE0C4, 0x33291B, 0x8D7650),
    Night(0x26272A, 0xBDB9AF, 0x6F6D66);

    val id get() = name.lowercase()
    val next get() = entries[(ordinal + 1) % entries.size]
}

/** How many pages go across, and how wide their lines are (SpreadLayout.swift, Layouts.cs). */
object SpreadLayout {
    private const val CONTAINER_SHARE = 0.93
    private const val GAP_SHARE = 0.07
    /** Characters in a regular line, and EB Garamond's average character as a share of its size. */
    private const val CHARACTERS = 52
    private const val CHARACTER_WIDTH = 0.365
    private const val PDF_SPREAD_HEIGHT_SHARE = 0.6

    fun columnWidth(fontSize: Double) = CHARACTERS * CHARACTER_WIDTH * fontSize

    /** Two pages only if each could hold a full line, and never when the view is taller than wide. */
    fun columns(width: Double, height: Double, fontSize: Double): Int {
        if (height > width) return 1
        val available = width * CONTAINER_SHARE / 2 - width * GAP_SHARE
        return if (available >= columnWidth(fontSize)) 2 else 1
    }

    /** Two fixed pages (a PDF's) when each, shown whole, still fills enough of the height. */
    fun pdfColumns(width: Double, height: Double, pageAspect: Double): Int {
        if (width <= 0 || height <= 0 || pageAspect <= 0) return 1
        val shown = minOf(height, width / (2 * pageAspect))
        return if (shown >= PDF_SPREAD_HEIGHT_SHARE * height) 2 else 1
    }
}

/** The style sheet laid over a book: ReadingCss.cs's, in EB Garamond alone for now. */
fun readingCss(theme: Theme, fontSize: Double): String {
    fun hex(color: Int) = "#%06X".format(color)
    val text = "p, li, blockquote, dd, dt, td, th, div, span, a, em, i, b, strong, cite, q, small, h1, h2, h3, h4, h5, h6"
    return """
        @font-face { font-family: "EB Garamond"; src: url("${BookServer.ORIGIN}/fonts/EBGaramond.ttf"); font-style: normal; font-weight: 400 800; font-display: block; }
        @font-face { font-family: "EB Garamond"; src: url("${BookServer.ORIGIN}/fonts/EBGaramond-Italic.ttf"); font-style: italic; font-weight: 400 800; font-display: block; }
        html, body { background: ${hex(theme.page)} !important; color: ${hex(theme.ink)} !important; }
        body {
            font-family: "EB Garamond", Georgia, serif !important;
            font-size: ${fontSize}px !important;
            line-height: 1.55 !important;
            hyphens: auto;
        }
        body :is($text) { font-family: inherit !important; line-height: 1.55 !important; color: ${hex(theme.ink)} !important; }
        body :is(p, li, blockquote, dd) { text-align: justify; }
        body, body * { overflow-wrap: anywhere !important; word-break: normal !important; max-inline-size: 100% !important; }
        body :is(table, td, th, col, colgroup) { width: auto !important; }
        body * { text-wrap-mode: wrap !important; }
        body pre { white-space: break-spaces !important; }
        @supports not (text-wrap-mode: wrap) { body *:not(pre, pre *) { white-space: normal !important; } }
        ::selection { background: ${hex(theme.soft)}66; }
    """.trimIndent()
}
