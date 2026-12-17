package com.localcamera.app.service

import com.localcamera.app.camera.ControlsResult
import com.localcamera.app.camera.LensKind
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.ControlsState
import com.localcamera.app.protocol.EvCaps
import com.localcamera.app.protocol.ZoomCaps
import com.localcamera.app.protocol.ZoomLensCap
import com.localcamera.app.state.ControlsEffect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** UT-10.06 (F10-T06): conversões puras zoom/EV/AE e resultado real. */
class ControlsPlanTest {
    private val back = CameraControlsCaps(
        zoom = ZoomCaps(0.5, 3.0, 0.05, listOf(ZoomLensCap("ultrawide", 0.5), ZoomLensCap("main", 1.0))),
        ev = EvCaps(-2.0, 2.0, 0.1), aeLock = true,
    )
    private val front = CameraControlsCaps(
        zoom = ZoomCaps(1.0, 3.0, 0.05, listOf(ZoomLensCap("main", 1.0))), ev = EvCaps(-2.0, 2.0, 0.1),
    )

    @Test fun mainRatios() {
        assertEquals(1.5f, ControlsPlan.zoomRatio(1.5, LensKind.MAIN, back))
        assertEquals(3.0f, ControlsPlan.zoomRatio(3.0, LensKind.MAIN, back))
        assertEquals(1.0f, ControlsPlan.zoomRatio(0.5, LensKind.MAIN, back)) // abaixo da lente: limitado
        assertEquals(2.0f, ControlsPlan.zoomRatio(1.0, LensKind.ULTRAWIDE, back)) // teto da ultra (2x)
        assertEquals(1.0f, ControlsPlan.zoomRatio(0.5, LensKind.ULTRAWIDE, back))
        assertEquals(2.0f, ControlsPlan.zoomRatio(2.0, LensKind.MAIN, front))
    }

    @Test fun noZoomCapsNoRatio() {
        assertNull(ControlsPlan.zoomRatio(1.5, LensKind.MAIN, null))
        assertNull(ControlsPlan.zoomRatio(1.5, LensKind.MAIN, CameraControlsCaps()))
    }

    @Test fun evIndexes() {
        assertEquals(10, ControlsPlan.evIndex(1.0, back))
        assertEquals(-20, ControlsPlan.evIndex(-2.0, back))
        assertEquals(20, ControlsPlan.evIndex(9.0, back)) // limitado
        assertNull(ControlsPlan.evIndex(1.0, front.copy(ev = null)))
    }

    @Test fun aeLockOnlyWhenAdvertised() {
        val on = listOf(ControlsEffect.AeLock(true))
        assertEquals(true, ControlsPlan.call(on, LensKind.MAIN, back).aeLock)
        assertNull(ControlsPlan.call(on, LensKind.MAIN, front).aeLock)
    }

    @Test fun lastEffectWins() {
        val c = ControlsPlan.call(listOf(ControlsEffect.Zoom(1.2), ControlsEffect.Zoom(1.8)), LensKind.MAIN, back)
        assertEquals(1.8f, c.zoomRatio)
    }

    @Test fun startCallSkipsDefaultEv() {
        val c = ControlsPlan.startCall(ControlsState(zoom = 1.0, ev = 0.0), LensKind.MAIN, back)
        assertNull(c.evIndex)
        assertEquals(1.0f, c.zoomRatio)
        assertEquals(false, c.aeLock)
    }

    @Test fun reportOnlyDifferences() {
        val cur = ControlsState(zoom = 1.35, ev = 0.3)
        assertTrue(ControlsPlan.report(ControlsResult(zoomRatio = 1.35f, evIndex = 3, aeLock = false), LensKind.MAIN, back, cur).isEmpty)
        val r = ControlsPlan.report(ControlsResult(zoomRatio = 1.0f, evIndex = 5, aeLock = true), LensKind.MAIN, back, cur.copy(zoom = 0.5))
        assertEquals(1.0, r.zoom!!, 1e-9)
        assertEquals("main", r.lens)
        assertEquals(0.5, r.ev!!, 1e-9)
        assertEquals(true, r.aeLock)
    }
}
