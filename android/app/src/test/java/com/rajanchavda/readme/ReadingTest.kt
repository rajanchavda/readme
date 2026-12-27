package com.rajanchavda.readme

import org.junit.Assert.assertEquals
import org.junit.Test

class ReadingTest {
    @Test fun readsWhatABookRequestAsksFor() {
        assertEquals(BookRead.Whole, BookRead.parse(null))
        assertEquals(BookRead.Length, BookRead.parse("length"))
        assertEquals(BookRead.Range(0, 4096), BookRead.parse("from=0&to=4096"))
        assertEquals(BookRead.Range(5, 9), BookRead.parse("to=9&from=5"))
        for (bad in listOf("from=9&to=5", "from=-1&to=5", "from=1", "from=1&from=2", "from=a&to=b", "from=&to=1", "other"))
            assertEquals(bad, BookRead.Invalid, BookRead.parse(bad))
        assertEquals(BookRead.Range(8, 10), BookRead.Range(8, 20).clamp(10))
        assertEquals(BookRead.Range(10, 10), BookRead.Range(12, 20).clamp(10))
    }

    @Test fun fitsPagesToTheScreen() {
        assertEquals("a phone upright", 1, SpreadLayout.columns(411.0, 800.0, 18.0))
        assertEquals("a tablet on its side", 2, SpreadLayout.columns(1280.0, 720.0, 18.0))
        assertEquals("a tablet upright", 1, SpreadLayout.columns(800.0, 1200.0, 18.0))
        assertEquals("a tablet on its side, in big text", 1, SpreadLayout.columns(1280.0, 720.0, 32.0))
        assertEquals("a PDF on a phone", 1, SpreadLayout.pdfColumns(411.0, 800.0, 0.77))
        assertEquals("a PDF on a tablet on its side", 2, SpreadLayout.pdfColumns(1280.0, 720.0, 0.77))
    }
}
