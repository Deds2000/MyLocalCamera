package com.localcamera.app.camera

import com.localcamera.app.protocol.encodeControlsCaps
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mapeamento "dados da câmera -> ControlsCaps" com dados reais do spike F10-T01 (fixture de dados). */
class ControlsCapsMapperTest {
    private val main = LensData("0", true, 5.4, 7.2576, 5.4432, 1.0, 8.0, 10.0, -20, 20, 0.1, true)
    private val ultra = LensData("2", true, 1.74, 4.48, 3.36, 1.0, 8.0, 0.0, -20, 20, 0.1, true)
    private val front = LensData("1", false, 3.72, 5.2224, 3.9168, 1.0, 8.0, 0.0, -20, 20, 0.1, true)
    private val front2 = LensData("3", false, 3.72, 4.224, 3.168, 1.0, 8.0, 0.0, -20, 20, 0.1, true)

    @Test fun ut1004b_capsParaJsonIgualAoVetor() {
        val back = ControlsCapsMapper.map(main, listOf(ultra, front, front2))
        val j = encodeControlsCaps(back)
        val zoom = j.getJSONObject("zoom")
        assertEquals(0.5, zoom.getDouble("min"), 1e-9)
        assertEquals(3.0, zoom.getDouble("max"), 1e-9)
        assertEquals(0.05, zoom.getDouble("step"), 1e-9)
        val lenses = zoom.getJSONArray("lenses")
        assertEquals("ultrawide", lenses.getJSONObject(0).getString("kind"))
        assertEquals(0.5, lenses.getJSONObject(0).getDouble("from"), 1e-9)
        assertEquals("main", lenses.getJSONObject(1).getString("kind"))
        assertEquals(1.0, lenses.getJSONObject(1).getDouble("from"), 1e-9)
        val ev = j.getJSONObject("ev")
        assertEquals(-2.0, ev.getDouble("min"), 1e-9)
        assertEquals(2.0, ev.getDouble("max"), 1e-9)
        assertEquals(0.1, ev.getDouble("step"), 1e-9)
        assertTrue(j.getBoolean("aeLock"))
        val focus = j.getJSONObject("focus")
        assertTrue(focus.getBoolean("tap")); assertTrue(focus.getBoolean("lock"))
        assertEquals("[\"ultrawide\"]", focus.getJSONArray("noFocusLenses").toString())
    }

    @Test fun ut1001f_semTeleMaxEhZoomDigitalDaPrincipal() {
        val c = ControlsCapsMapper.map(main, listOf(ultra))
        assertEquals(listOf("ultrawide", "main"), c.zoom!!.lenses.map { it.kind })
        assertEquals(3.0, c.zoom!!.max, 1e-9)
        assertEquals(0.5, c.zoom!!.min, 1e-9)
    }

    @Test fun semUltraMinNuncaAbaixoDeUm() {
        val c = ControlsCapsMapper.map(main, emptyList())
        assertEquals(1.0, c.zoom!!.min, 1e-9)
        assertEquals(listOf("main"), c.zoom!!.lenses.map { it.kind })
        assertTrue(c.focus!!.noFocusLenses.isEmpty())
    }

    @Test fun frontalUmaLenteLimite3SemFoco() {
        val c = ControlsCapsMapper.map(front, listOf(front2))
        assertEquals(1.0, c.zoom!!.min, 1e-9)
        assertEquals(3.0, c.zoom!!.max, 1e-9)
        assertEquals(listOf("main"), c.zoom!!.lenses.map { it.kind })
        assertFalse(c.focus!!.tap); assertFalse(c.focus!!.lock)
        assertTrue(c.focus!!.noFocusLenses.isEmpty())
        assertTrue(c.aeLock)
    }

    @Test fun deteccaoPorFovEquivalente() {
        assertEquals(0.52, ControlsCapsMapper.equivalentBase(ultra, main), 0.01)
    }

    @Test fun teleGenericoApareceQuandoExiste() {
        val tele = LensData("4", true, 16.2, 7.2576, 5.4432, 1.0, 8.0, 10.0, -20, 20, 0.1, true)
        val c = ControlsCapsMapper.map(main, listOf(ultra, tele))
        assertEquals(listOf("ultrawide", "main", "tele"), c.zoom!!.lenses.map { it.kind })
        assertEquals(3.0, c.zoom!!.max, 1e-9)
        assertEquals(listOf("ultrawide"), c.focus!!.noFocusLenses)
    }

    @Test fun semEvQuandoFaixaZero() {
        val c = ControlsCapsMapper.map(main.copy(aeMinIndex = 0, aeMaxIndex = 0), emptyList())
        assertNull(c.ev)
        assertNotNull(c.zoom)
    }
}
