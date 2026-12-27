package com.rajanchavda.readme

/**
 * What a request for the book asks for (BookScheme.swift, BookRead.cs). PDF.js reads a PDF in ranges,
 * so it never has to hold the whole file.
 */
sealed interface BookRead {
    /** No query: the whole file. */
    data object Whole : BookRead
    /** `?length`: the file's size in bytes, as text. */
    data object Length : BookRead
    /** `?from=a&to=b`: bytes a up to but not including b, like `Blob.slice`. */
    data class Range(val from: Long, val to: Long) : BookRead {
        /** Cut to the file, so asking past the end gets what's there. */
        fun clamp(length: Long) = Range(minOf(from, length), minOf(to, length))
    }
    data object Invalid : BookRead

    companion object {
        fun parse(query: String?): BookRead {
            if (query.isNullOrEmpty()) return Whole
            val items = query.split('&').map { it.substringBefore('=') to it.substringAfter('=', "") }
            if (items.size == 1 && items[0].first == "length") return Length
            if (items.size != 2 || items.map { it.first }.toSet() != setOf("from", "to")) return Invalid
            val values = items.toMap()
            val from = offset(values["from"]) ?: return Invalid
            val to = offset(values["to"]) ?: return Invalid
            return if (from <= to) Range(from, to) else Invalid
        }

        private fun offset(text: String?) =
            text?.takeIf { it.isNotEmpty() && it.all { c -> c in '0'..'9' } }?.toLongOrNull()
    }
}
