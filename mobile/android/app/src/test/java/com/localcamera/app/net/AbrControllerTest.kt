package com.localcamera.app.net

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AbrControllerTest {
    private val abr = AbrController()
    private fun tick(second: Int, queueMs: Long, auto: Boolean = true) =
        abr.tick(second * 1_000L, 8_000, auto, queueMs)

    @Test fun ut609_reducesWithCooldown() {
        assertEquals(6_400, tick(0, 300))
        assertEquals(6_400, tick(1, 300))
        assertEquals(6_400, tick(2, 300))
        assertEquals(5_120, tick(3, 300))
    }

    @Test fun ut609_neverBelowFloor() {
        var value = 8_000
        for (second in 0..120) value = tick(second, 500)
        assertEquals(2_000, value)
    }

    @Test fun ut609_recoversSlowlyUpToTarget() {
        tick(0, 300)
        var value = 0
        for (second in 1..9) value = tick(second, 0)
        assertEquals(6_400, value)
        assertEquals(6_720, tick(10, 0))
        for (second in 11..400) value = tick(second, 0)
        assertEquals(8_000, value)
    }

    @Test fun ut609_oscillationDoesNotFlap() {
        var previous = tick(0, 300)
        for (second in 1..60) {
            val value = tick(second, if (second % 4 < 2) 300 else 0)
            assertTrue("subiu durante oscilação", value <= previous)
            previous = value
        }
    }

    @Test fun ut609_dropCountsAsCongestion() {
        abr.onDrop(0)
        assertEquals(6_400, tick(1, 0))
    }

    @Test fun ut610_autoOffNeverChanges() {
        for (second in 0..120) assertEquals(8_000, tick(second, 900, auto = false))
    }

    @Test fun ft609_missingStatsKeepsBitrate() {
        for (second in 0..10) assertEquals(8_000, tick(second, 0))
    }
}