package com.localcamera.app.camera

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Regra de cadência/descarte da prévia (F7-T03, P2/P3) — lógica pura. */
class PreviewGateTest {

    private val ms = 1_000_000L

    @Test
    fun `primeiro quadro desejado passa mesmo com relogio em zero`() {
        assertTrue(PreviewGate(66 * ms).accept(0L, wanted = true))
    }

    @Test
    fun `descarta quadros dentro do intervalo e aceita depois`() {
        val gate = PreviewGate(66 * ms)
        assertTrue(gate.accept(1_000 * ms, true))
        assertFalse(gate.accept(1_033 * ms, true))
        assertFalse(gate.accept(1_065 * ms, true))
        assertTrue(gate.accept(1_066 * ms, true))
    }

    @Test
    fun `a 30 fps de entrada aceita cerca de 15 por segundo`() {
        val gate = PreviewGate()
        var accepted = 0
        for (i in 0 until 30) if (gate.accept(i * 33_333_333L, true)) accepted++
        assertTrue("aceitos=$accepted", accepted in 13..15)
    }

    @Test
    fun `nao desejado descarta tudo sem consumir o intervalo`() {
        val gate = PreviewGate(66 * ms)
        assertFalse(gate.accept(1_000 * ms, false))
        assertTrue(gate.accept(1_001 * ms, true))
    }
}
