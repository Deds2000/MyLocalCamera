package com.localcamera.app.service

import com.localcamera.app.camera.LensKind
import com.localcamera.app.state.ControlsEffect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** F10-T07: coalescência dos SETs durante o rebind de lente (JVM puro). */
class LensSwitchQueueTest {
    @Test fun lastOfEachKindWins() {
        val q = LensSwitchQueue()
        q.begin()
        assertTrue(q.active)
        q.offer(listOf(ControlsEffect.Zoom(0.6), ControlsEffect.Ev(0.5)))
        q.offer(listOf(ControlsEffect.Zoom(0.7)))
        q.offer(listOf(ControlsEffect.AeLock(true), ControlsEffect.FocusMode("auto")))
        q.offer(listOf(ControlsEffect.AeLock(false), ControlsEffect.Zoom(0.8)))
        val out = q.end()
        assertEquals(listOf(ControlsEffect.Zoom(0.8), ControlsEffect.Ev(0.5), ControlsEffect.AeLock(false)), out)
        assertFalse(q.active)
    }

    @Test fun beginClearsAndEndEmpties() {
        val q = LensSwitchQueue()
        q.begin(); q.offer(listOf(ControlsEffect.Zoom(1.0)))
        q.begin()
        assertTrue(q.end().isEmpty())
        assertTrue(q.end().isEmpty())
    }

    @Test fun targetLensFollowsHysteresis() {
        val back = com.localcamera.app.protocol.CameraControlsCaps(
            zoom = com.localcamera.app.protocol.ZoomCaps(
                0.5, 3.0, 0.05,
                listOf(com.localcamera.app.protocol.ZoomLensCap("ultrawide", 0.5), com.localcamera.app.protocol.ZoomLensCap("main", 1.0)),
            ),
        )
        assertEquals(LensKind.ULTRAWIDE, LensTarget.of(0.5, LensKind.MAIN, back))
        assertEquals(LensKind.MAIN, LensTarget.of(0.97, LensKind.MAIN, back))
        assertEquals(LensKind.ULTRAWIDE, LensTarget.of(0.97, LensKind.ULTRAWIDE, back))
        assertEquals(LensKind.MAIN, LensTarget.of(1.0, LensKind.ULTRAWIDE, back))
        assertEquals(LensKind.MAIN, LensTarget.of(0.5, LensKind.MAIN, null))
    }
}
