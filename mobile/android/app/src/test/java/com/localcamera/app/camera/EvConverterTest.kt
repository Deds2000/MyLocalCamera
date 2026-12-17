package com.localcamera.app.camera

import org.junit.Test


class EvConverterTest {
    @Test
    fun `UT-10_02 ev para indice e volta`() {
        for (i in -20..20) {
            val ev = i / 10.0
            assertEquals(i, EvConverter.evToIndex(ev, 0.1, -20, 20), "ev=$ev")
            assertEquals(ev, EvConverter.indexToEv(i, 0.1), 1e-9)
        }
    }

    @Test
    fun `UT-10_02 clamp e arredondamento`() {
        assertEquals(20, EvConverter.evToIndex(2.04, 0.1, -20, 20))
        assertEquals(-20, EvConverter.evToIndex(-2.04, 0.1, -20, 20))
        assertEquals(3, EvConverter.evToIndex(0.34, 0.1, -20, 20))
        assertEquals(0, EvConverter.evToIndex(Double.NaN, 0.1, -20, 20))
        assertEquals(0, EvConverter.evToIndex(1.0, 0.0, -20, 20))
    }
}
