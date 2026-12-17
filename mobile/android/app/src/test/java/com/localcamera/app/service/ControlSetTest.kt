package com.localcamera.app.service

import com.localcamera.app.protocol.SetValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ControlSetTest {
    @Test
    fun `chaves do protocolo viram SetItem tipado`() {
        assertEquals(SetValue.FloatNum(1.5), ControlSet.item("controls.zoom", "1.5")!!.value)
        assertEquals(SetValue.FloatNum(-0.5), ControlSet.item("controls.ev", "-0.5")!!.value)
        assertEquals(SetValue.Bool(true), ControlSet.item("controls.aeLock", "true")!!.value)
        assertEquals(SetValue.Str("locked"), ControlSet.item("controls.focus.mode", "locked")!!.value)
        assertEquals(SetValue.Str("0.5000,0.2500"), ControlSet.item(ControlSet.KEY_TAP, ControlSet.tapValue(0.5, 0.25))!!.value)
    }

    @Test
    fun `chave desconhecida ou valor invalido e recusado`() {
        assertNull(ControlSet.item("camera.active", "back"))
        assertNull(ControlSet.item("controls.zoom", "abc"))
        assertNull(ControlSet.item("controls.zoom", "NaN"))
        assertNull(ControlSet.item("controls.aeLock", "1"))
        assertNull(ControlSet.item("controls.focus.mode", "tap"))
        assertNull(ControlSet.item(ControlSet.KEY_TAP, "1.2,0.5"))
        assertNull(ControlSet.item(ControlSet.KEY_TAP, "0.5"))
    }
}
