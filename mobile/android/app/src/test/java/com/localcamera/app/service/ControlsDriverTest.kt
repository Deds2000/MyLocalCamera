package com.localcamera.app.service

import android.view.Surface
import com.localcamera.app.camera.CameraBackend
import com.localcamera.app.camera.CameraConfig
import com.localcamera.app.camera.CameraEvent
import com.localcamera.app.camera.ControlsResult
import com.localcamera.app.camera.Facing
import com.localcamera.app.camera.LensKind
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.EvCaps
import com.localcamera.app.protocol.FocusCaps
import com.localcamera.app.protocol.Rejected
import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.protocol.ZoomCaps
import com.localcamera.app.protocol.ZoomLensCap
import com.localcamera.app.state.CameraCaps
import com.localcamera.app.state.ControlsEffect
import com.localcamera.app.state.ReducerResult
import com.localcamera.app.state.StateReducer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** UT-10.06 (F10-T06): cola efeito → backend (fake de interface) → STATE com throttle. Sem hardware. */
class ControlsDriverTest {
    private val modes = listOf(CameraCaps.Mode(1920, 1080, listOf(30)))
    private val back = CameraControlsCaps(
        zoom = ZoomCaps(0.5, 3.0, 0.05, listOf(ZoomLensCap("ultrawide", 0.5), ZoomLensCap("main", 1.0))),
        ev = EvCaps(-2.0, 2.0, 0.1), aeLock = true, focus = FocusCaps(),
    )
    private val front = CameraControlsCaps(
        zoom = ZoomCaps(1.0, 3.0, 0.05, listOf(ZoomLensCap("main", 1.0))),
        ev = EvCaps(-2.0, 2.0, 0.1), aeLock = true, focus = FocusCaps(),
    )

    private class FakeBackend : CameraBackend {
        data class Call(val zoom: Float?, val ev: Int?, val ae: Boolean?)
        val calls = mutableListOf<Call>()
        override fun start(config: CameraConfig, outputSurface: Surface) {}
        override fun stop() {}
        override fun switchTo(facing: Facing) {}
        override fun onRotationHint(listener: (Int) -> Unit) {}
        override fun onEvent(listener: (CameraEvent) -> Unit) {}
        override fun applyControls(zoomRatio: Float?, evIndex: Int?, aeLock: Boolean?) { calls += Call(zoomRatio, evIndex, aeLock) }
    }

    private val reducer = StateReducer(
        caps = listOf(CameraCaps("back", modes, back), CameraCaps("front", modes, front)), log = {},
    )
    private val backend = FakeBackend()
    private var now = 1_000L
    private val timers = mutableListOf<Pair<Long, () -> Unit>>()
    private var sent = 0
    private val reported = mutableListOf<ReducerResult>()
    private val driver = ControlsDriver(
        reducer, backend, { now }, { d, b -> timers += d to b; Cancellable { timers.removeAll { it.second === b } } },
        { sent++ }, { reported += it }, {},
    )

    private fun set(vararg items: SetItem): ReducerResult = reducer.applyLocal(items.toList())
    private fun num(k: String, v: Double) = SetItem(k, SetValue.FloatNum(v))

    @Test fun effectsReachBackend() {
        driver.onEffects(set(num("controls.zoom", 1.5), num("controls.ev", 1.0), SetItem("controls.aeLock", SetValue.Bool(true))).controlsEffects)
        assertEquals(listOf(FakeBackend.Call(1.5f, 10, true)), backend.calls)
    }

    @Test fun noEffectsNoCall() {
        driver.onEffects(emptyList())
        driver.onEffects(listOf(ControlsEffect.FocusMode("auto"))) // foco é do T08
        assertTrue(backend.calls.isEmpty())
    }

    @Test fun zoomBelowBoundLensIsClamped() {
        driver.onEffects(set(num("controls.zoom", 0.5)).controlsEffects)
        assertEquals(1.0f, backend.calls.single().zoom)
        // resultado real 1.0 → STATE corrige zoom e lente (sem trocar de lente: T07)
        driver.onResult(ControlsResult(zoomRatio = 1.0f))
        assertEquals(1.0, reducer.state.controls.zoom, 0.0)
        assertEquals("main", reducer.state.controls.lens)
        assertEquals(1, reported.size)
    }

    @Test fun matchingResultDoesNotBumpRev() {
        driver.onEffects(set(num("controls.zoom", 1.5)).controlsEffects)
        val rev = reducer.state.rev
        driver.onResult(ControlsResult(zoomRatio = 1.5f, evIndex = 0, aeLock = false))
        assertEquals(rev, reducer.state.rev)
        assertTrue(reported.isEmpty())
    }

    @Test fun failureRestoresRealValueAndRejects() {
        set(num("controls.zoom", 2.0))
        driver.onResult(ControlsResult(zoomRatio = 1.0f, failed = listOf("controls.zoom")))
        assertEquals(1.0, reducer.state.controls.zoom, 0.0)
        assertEquals(listOf(Rejected("controls.zoom", "failed")), reported.single().rejected)
    }

    @Test fun aeLockResetOnStart() {
        set(SetItem("controls.aeLock", SetValue.Bool(true)))
        backend.calls.clear()
        driver.onStarted()
        assertEquals(false, backend.calls.single().ae)
        driver.onResult(ControlsResult(aeLock = false))
        assertFalse(reducer.state.controls.aeLock)
    }

    @Test fun startReappliesSavedZoomAndEv() {
        set(num("controls.zoom", 2.0), num("controls.ev", -0.5))
        backend.calls.clear()
        driver.onStarted()
        assertEquals(FakeBackend.Call(2.0f, -5, false), backend.calls.single())
    }

    @Test fun dragStateIsThrottledAndLastValueSent() {
        driver.requestState()
        assertEquals(1, sent)
        now += 30; driver.requestState(); now += 30; driver.requestState()
        assertEquals(1, sent)
        assertEquals(1, timers.size) // um único timer pendente
        now = 1_100
        timers.removeAt(0).second()
        assertEquals(2, sent)
        assertNull(timers.firstOrNull())
    }

    @Test fun isDragOnlyForZoomEvWithoutRejection() {
        assertTrue(ControlsDriver.isDrag(set(num("controls.zoom", 1.2))))
        assertFalse(ControlsDriver.isDrag(set(SetItem("controls.aeLock", SetValue.Bool(true)))))
        assertFalse(ControlsDriver.isDrag(set(num("controls.zoom", 9.0)))) // rejeitado
    }

    @Test fun boundLensIsMainByDefault() {
        assertEquals(LensKind.MAIN, driver.boundLens)
    }
}
