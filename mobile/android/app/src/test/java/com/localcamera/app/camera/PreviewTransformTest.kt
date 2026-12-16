package com.localcamera.app.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Rotação da prévia = sensor + usuário (mesma fórmula do PC). */
class PreviewTransformTest {

    @Test
    fun `soma sensor e usuario modulo 360 para todas as combinacoes`() {
        for (s in listOf(0, 90, 180, 270)) for (u in listOf(0, 90, 180, 270)) {
            assertEquals((s + u) % 360, PreviewTransform.totalRotation(s, u))
        }
    }

    @Test
    fun `traseira sensor 90 com giro 270 volta a 0 e frontal 270 com 90 tambem`() {
        assertEquals(0, PreviewTransform.totalRotation(90, 270))
        assertEquals(0, PreviewTransform.totalRotation(270, 90))
    }

    @Test
    fun `entrada negativa e normalizada`() {
        assertEquals(270, PreviewTransform.totalRotation(0, -90))
    }

    @Test
    fun `usuario invalido vira zero`() {
        assertEquals(90, PreviewTransform.sanitizeUser(90))
        assertEquals(0, PreviewTransform.sanitizeUser(45))
    }

    @Test
    fun `90 e 270 trocam eixos`() {
        assertTrue(PreviewTransform.swapsAxes(90))
        assertTrue(PreviewTransform.swapsAxes(270))
        assertFalse(PreviewTransform.swapsAxes(0))
        assertFalse(PreviewTransform.swapsAxes(180))
    }
}
