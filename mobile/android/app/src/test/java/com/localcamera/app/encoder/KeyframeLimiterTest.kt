package com.localcamera.app.encoder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class KeyframeLimiterTest {
    private var now = 0L
    private val limiter = KeyframeLimiter({ now })

    @Test fun ut611_burstAllowsOne() {
        var allowed = 0
        repeat(10) {
            if (limiter.tryAcquire()) allowed++
            now += 50
        }
        assertEquals(1, allowed)
    }

    @Test fun ut611_allowsAgainAfterOneSecond() {
        assertTrue(limiter.tryAcquire())
        now = 999
        assertFalse(limiter.tryAcquire())
        now = 1_000
        assertTrue(limiter.tryAcquire())
    }
}