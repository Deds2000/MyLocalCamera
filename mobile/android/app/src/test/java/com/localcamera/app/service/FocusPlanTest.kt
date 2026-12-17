package com.localcamera.app.service

import com.localcamera.app.camera.ControlsResult
import com.localcamera.app.camera.FocusOutcome
import com.localcamera.app.camera.FocusRequest
import com.localcamera.app.camera.LensKind
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.ControlsState
import com.localcamera.app.protocol.FocusCaps
import com.localcamera.app.protocol.FocusState
import com.localcamera.app.state.ControlsEffect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** F10-T08: decisão pura de foco (tap/travar/automático) e resultado → valores do STATE. */
class FocusPlanTest {
    private val back = CameraControlsCaps(focus = FocusCaps(tap = true, lock = true, noFocusLenses = listOf("ultrawide")))
    private val front = CameraControlsCaps()

    private fun run(e: ControlsEffect, lens: LensKind, caps: CameraControlsCaps?) = FocusPlan.decide(listOf(e), lens, caps)

    @Test fun tapOnMainRuns() {
        assertEquals(FocusDecision.Run(FocusRequest.Tap(0.25, 0.75)), run(ControlsEffect.FocusTap(0.25, 0.75), LensKind.MAIN, back))
        assertEquals(FocusDecision.Run(FocusRequest.Tap(0.5, 0.5)), run(ControlsEffect.FocusTap(0.5, 0.5), LensKind.TELE, back))
    }

    @Test fun lockAndAuto() {
        assertEquals(FocusDecision.Run(FocusRequest.Lock), run(ControlsEffect.FocusMode("locked"), LensKind.MAIN, back))
        assertEquals(FocusDecision.Run(FocusRequest.Auto), run(ControlsEffect.FocusMode("auto"), LensKind.MAIN, back))
        assertEquals(FocusDecision.Run(FocusRequest.Auto), run(ControlsEffect.FocusMode("auto"), LensKind.ULTRAWIDE, back))
    }

    @Test fun noFocusLensIsBlocked() {
        assertEquals(FocusDecision.Blocked("controls.focus.tap"), run(ControlsEffect.FocusTap(0.5, 0.5), LensKind.ULTRAWIDE, back))
        assertEquals(FocusDecision.Blocked("controls.focus.mode"), run(ControlsEffect.FocusMode("locked"), LensKind.ULTRAWIDE, back))
        assertEquals(FocusDecision.Blocked("controls.focus.tap"), run(ControlsEffect.FocusTap(0.5, 0.5), LensKind.MAIN, front))
        assertEquals(FocusDecision.Blocked("controls.focus.tap"), run(ControlsEffect.FocusTap(0.5, 0.5), LensKind.MAIN, null))
    }

    @Test fun lastFocusEffectWinsAndOthersIgnored() {
        val d = FocusPlan.decide(
            listOf(ControlsEffect.FocusTap(0.1, 0.1), ControlsEffect.Zoom(2.0), ControlsEffect.FocusMode("auto")), LensKind.MAIN, back,
        )
        assertEquals(FocusDecision.Run(FocusRequest.Auto), d)
        assertNull(FocusPlan.decide(listOf(ControlsEffect.Zoom(2.0)), LensKind.MAIN, back))
    }

    @Test fun reportMapsFocusOnlyWhenDifferent() {
        val cur = ControlsState()
        val tap = ControlsPlan.report(ControlsResult(focus = FocusOutcome("tap", 0.123456, 0.5)), LensKind.MAIN, back, cur)
        assertEquals(FocusState("tap", 0.1235, 0.5), tap.focus)
        assertTrue(!tap.isEmpty)
        val same = ControlsPlan.report(ControlsResult(focus = FocusOutcome("auto")), LensKind.MAIN, back, cur)
        assertNull(same.focus)
        assertTrue(same.isEmpty)
        val failed = ControlsPlan.report(ControlsResult(focus = FocusOutcome("auto"), failed = listOf("controls.focus.tap")), LensKind.MAIN, back, cur.copy(focus = FocusState("tap", 0.1, 0.1)))
        assertEquals(FocusState("auto"), failed.focus)
        assertEquals(listOf("controls.focus.tap"), failed.failed)
    }
}
