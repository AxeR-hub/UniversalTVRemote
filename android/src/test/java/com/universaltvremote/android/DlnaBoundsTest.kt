package com.universaltvremote.android

import java.io.ByteArrayInputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class DlnaBoundsTest {
    @Test
    fun acceptsResponseAtLimit() {
        val payload = ByteArray(256) { it.toByte() }

        assertArrayEquals(payload, readBoundedStream(ByteArrayInputStream(payload), payload.size))
    }

    @Test
    fun rejectsResponseOverLimit() {
        val payload = ByteArray(257) { it.toByte() }

        assertThrows(IllegalArgumentException::class.java) {
            readBoundedStream(ByteArrayInputStream(payload), 256)
        }
    }
}
