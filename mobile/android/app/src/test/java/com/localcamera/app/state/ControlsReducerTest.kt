package com.localcamera.app.state

import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.EvCaps
import com.localcamera.app.protocol.FocusCaps
import com.localcamera.app.protocol.FocusState
import com.localcamera.app.protocol.Rejected
import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.protocol.ZoomCaps
import com.localcamera.app.protocol.ZoomLensCap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** UT-10.05a–e, g (F10-T03): reducer dos controles de câmera e agregação de STATE. */
class ControlsReducerTest {
    private val modes = listOf(CameraCaps.Mode(1920, 1080, listOf(30)))
    private val backControls = CameraControlsCaps(
        zoom = ZoomCaps(0.5, 3.0, 0.05, listOf(ZoomLensCap("ultrawide", 0.5), ZoomLensCap("main", 1.0))),
        ev = EvCaps(-2.0, 2.0, 0.1),
        aeLock = true,
        focus = FocusCaps(tap = true, lock = true, noFocusLenses = listOf("ultrawide")),
    )
    private val frontControls = CameraControlsCaps(
        zoom = ZoomCaps(1.0, 3.0, 0.05, listOf(ZoomLensCap("main", 1.0))),
        ev = EvCaps(-2.0, 2.0, 0.1),
        aeLock = true,
        focus = FocusCaps(tap = false, lock = false),
    )
    private val caps = listOf(
        CameraCaps("back", modes, backControls),
        CameraCaps("front", modes, frontControls),
    )

    private fun reducer(saved: Map<String, ControlsMemory> = emptyMap(), c: List<CameraCaps> = caps) =
        StateReducer(caps = c, initialControls = saved, log = {})

    private fun num(key: String, v: Double) = SetItem(key, SetValue.FloatNum(v))
    private fun set(r: StateReducer, vararg items: SetItem) = r.applyLocal(items.toList())

    @Test fun ut1005a_zoomOutOfRange() {
        val r = reducer()
        val res = set(r, num("controls.zoom", 5.0))
        assertEquals(listOf(Rejected("controls.zoom", "out_of_range")), res.rejected)
        assertFalse(res.changed)
        assertEquals(1L, r.state.rev)
        assertEquals(1.0, r.state.controls.zoom, 0.0)
    }

    @Test fun ut1005b_noOpEqualValue() {
        val r = reducer()
        val first = set(r, num("controls.ev", 0.5))
        assertTrue(first.changed)
        assertEquals(2L, r.state.rev)
        val again = set(r, num("controls.ev", 0.5))
        assertFalse(again.changed)
        assertTrue(again.rejected.isEmpty())
        assertTrue(again.controlsEffects.isEmpty())
        assertEquals(2L, r.state.rev)
    }

    @Test fun ut1005c_atomicBatch() {
        val r = reducer()
        val res = set(r, num("controls.zoom", 2.0), num("controls.ev", 9.0))
        assertEquals(listOf(Rejected("controls.ev", "out_of_range")), res.rejected)
        assertEquals(1.0, r.state.controls.zoom, 0.0)
        assertEquals(1L, r.state.rev)
        assertTrue(res.controlsEffects.isEmpty())
    }

    @Test fun ut1005d_focusOnLensWithoutFocus() {
        val r = reducer()
        set(r, num("controls.zoom", 0.5)) // ultra-wide
        assertEquals("ultrawide", r.state.controls.lens)
        val res = set(r, SetItem("controls.focus.mode", SetValue.Str("locked")))
        assertEquals(listOf(Rejected("controls.focus.mode", "unsupported")), res.rejected)
        val tap = set(r, SetItem("controls.focus.tap", SetValue.Str("0.5,0.5")))
        assertEquals(listOf(Rejected("controls.focus.tap", "unsupported")), tap.rejected)
    }

    @Test fun focusTapIsActionNotState() {
        val r = reducer()
        val res = set(r, SetItem("controls.focus.tap", SetValue.Str("0.25,0.75")))
        assertFalse(res.changed)
        assertEquals(listOf<ControlsEffect>(ControlsEffect.FocusTap(0.25, 0.75)), res.controlsEffects)
        assertEquals(1L, r.state.rev)
        val bad = set(r, SetItem("controls.focus.tap", SetValue.Str("1.5,0")))
        assertEquals("out_of_range", bad.rejected.single().reason)
        // front não anuncia `focus.tap`
        set(r, SetItem("camera.active", SetValue.Str("front")))
        assertEquals("unsupported", set(r, SetItem("controls.focus.tap", SetValue.Str("0.5,0.5"))).rejected.single().reason)
    }

    @Test fun evRoundedToStepAndEffect() {
        val r = reducer()
        val res = set(r, num("controls.ev", 0.34))
        assertEquals(0.3, r.state.controls.ev, 1e-9)
        assertEquals(listOf<ControlsEffect>(ControlsEffect.Ev(0.3)), res.controlsEffects)
    }

    @Test fun ut1005e_cameraSwitchRestoresSavedAndResets() {
        val r = reducer(mapOf("back" to ControlsMemory(2.0, 0.5), "front" to ControlsMemory(1.5, -1.0)))
        assertEquals(2.0, r.state.controls.zoom, 0.0)
        set(r, SetItem("controls.aeLock", SetValue.Bool(true)), SetItem("controls.focus.mode", SetValue.Str("locked")))
        assertTrue(r.state.controls.aeLock)
        set(r, SetItem("camera.active", SetValue.Str("front")))
        val front = r.state.controls
        assertEquals(1.5, front.zoom, 0.0)
        assertEquals(-1.0, front.ev, 0.0)
        assertFalse(front.aeLock)
        assertEquals(FocusState("auto"), front.focus)
        set(r, SetItem("camera.active", SetValue.Str("back")))
        assertEquals(2.0, r.state.controls.zoom, 0.0) // zoom da traseira preservado
        assertFalse(r.state.controls.aeLock) // aeLock/foco resetam ao voltar
        assertEquals(FocusState("auto"), r.state.controls.focus)
    }

    @Test fun stateJsonHasControlsOnlyWhenAnnounced() {
        assertTrue(reducer().stateJson().contains(
            "\"controls\":{\"zoom\":1.0,\"lens\":\"main\",\"ev\":0.0,\"aeLock\":false,\"focus\":{\"mode\":\"auto\"}}"))
        val legacy = reducer(c = listOf(CameraCaps("back", modes), CameraCaps("front", modes)))
        assertFalse(legacy.stateJson().contains("controls"))
        assertEquals("unsupported", set(legacy, num("controls.zoom", 1.0)).rejected.single().reason)
    }

    @Test fun reportBackendUpdatesFocusAndRev() {
        val r = reducer()
        val res = r.reportBackend(focus = FocusState("tap", 0.25, 0.75))
        assertTrue(res.changed)
        assertEquals(2L, r.state.rev)
        assertTrue(r.stateJson().contains("\"focus\":{\"mode\":\"tap\",\"x\":0.25,\"y\":0.75}"))
        assertFalse(r.reportBackend(focus = FocusState("tap", 0.25, 0.75)).changed)
    }

    @Test fun unknownControlsKeyIgnored() {
        val r = reducer()
        val res = set(r, SetItem("controls.bogus", SetValue.Bool(true)))
        assertFalse(res.changed)
        assertTrue(res.rejected.isEmpty())
    }

    @Test fun ut1005g_throttleLimitsTo10PerSecondKeepsLast() {
        val t = StateThrottle(100)
        val sent = mutableListOf<Int>() // valor vigente no momento de cada envio
        var current = 0
        var now = 0L
        fun drainTimers(upTo: Long) {
            while (true) {
                val d = t.nextDeadline() ?: return
                if (d > upTo) return
                if (t.onTimer(d)) sent += current
            }
        }
        for (i in 1..30) {
            now = (i - 1) * 33L // 30 mudanças em ~1 s
            drainTimers(now)
            current = i
            if (t.onChange(now)) sent += current
        }
        drainTimers(now + 1000)
        assertTrue("enviou ${sent.size}", sent.size <= 11)
        assertTrue(sent.size >= 2)
        assertEquals(30, sent.last())
        assertNull(t.nextDeadline())
        // 1 s = no máximo 10 envios: confere intervalo entre envios >= 100 ms indiretamente
        val strict = StateThrottle(100)
        assertTrue(strict.onChange(0)); assertFalse(strict.onChange(50)); assertEquals(100L, strict.nextDeadline())
        assertFalse(strict.onTimer(99)); assertTrue(strict.onTimer(100))
    }
}
