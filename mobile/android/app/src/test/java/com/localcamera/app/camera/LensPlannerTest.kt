package com.localcamera.app.camera

import org.junit.Test


class LensPlannerTest {
    private val ultra = Lens(LensKind.ULTRAWIDE, 0.5, 1.0, 2.0)
    private val main = Lens(LensKind.MAIN, 1.0, 1.0, 8.0)
    private val tele = Lens(LensKind.TELE, 3.0, 1.0, 2.0)
    private val full = listOf(ultra, main, tele) // sintetica: o aparelho real nao expoe a tele
    private val real = listOf(ultra, main)

    private fun settled(z: Double, cur: LensKind, lenses: List<Lens> = full) =
        LensPlanner.plan(z, cur, lenses, stableMs = 1000, released = false)

    @Test
    fun `UT-10_01a limiares`() {
        settled(0.5, LensKind.ULTRAWIDE).let { assertEquals(LensKind.ULTRAWIDE, it.lens.kind); assertEquals(1.0, it.zoomRatio, 1e-9) }
        settled(0.99, LensKind.ULTRAWIDE).let { assertEquals(LensKind.ULTRAWIDE, it.lens.kind); assertEquals(1.98, it.zoomRatio, 1e-9); assertFalse(it.switchNow) }
        settled(1.0, LensKind.ULTRAWIDE).let { assertEquals(LensKind.MAIN, it.lens.kind); assertTrue(it.switchNow) }
        settled(2.97, LensKind.MAIN).let { assertEquals(LensKind.MAIN, it.lens.kind); assertEquals(2.97, it.zoomRatio, 1e-9); assertFalse(it.switchNow) }
        settled(3.0, LensKind.MAIN).let { assertEquals(LensKind.TELE, it.lens.kind); assertEquals(1.0, it.zoomRatio, 1e-9); assertTrue(it.switchNow) }
    }

    @Test
    fun `UT-10_01b histerese`() {
        for (z in listOf(0.97, 1.01, 0.96, 1.0, 0.951)) {
            assertEquals(LensKind.MAIN, settled(z, LensKind.MAIN).lens.kind, "z=$z")
            assertFalse(settled(z, LensKind.MAIN).switchNow, "z=$z")
        }
        assertEquals(LensKind.ULTRAWIDE, settled(0.94, LensKind.MAIN).lens.kind)
        assertTrue(settled(0.94, LensKind.MAIN).switchNow)
        // ultra permanece ate z >= 1,00
        assertFalse(settled(0.99, LensKind.ULTRAWIDE).switchNow)
        // tele: fica ate z < 2,85; principal sobe so em 2,98
        assertFalse(settled(2.9, LensKind.TELE).switchNow)
        assertEquals(LensKind.TELE, settled(2.85, LensKind.TELE).lens.kind)
        assertEquals(LensKind.MAIN, settled(2.84, LensKind.TELE).lens.kind)
        assertFalse(settled(2.9, LensKind.MAIN).switchNow)
        assertTrue(settled(2.98, LensKind.MAIN).switchNow)
        // pulo de varias lentes
        assertEquals(LensKind.ULTRAWIDE, settled(0.5, LensKind.TELE).lens.kind)
        assertEquals(LensKind.TELE, settled(3.0, LensKind.ULTRAWIDE).lens.kind)
    }

    @Test
    fun `UT-10_01c debounce`() {
        for (ms in listOf(0L, 50L, 100L, 149L)) {
            val p = LensPlanner.plan(1.2, LensKind.ULTRAWIDE, real, ms, released = false)
            assertFalse(p.switchNow, "ms=$ms")
            // continua na lente atual, limitado ao maximo dela
            assertEquals(LensKind.ULTRAWIDE, p.lens.kind)
            assertEquals(2.0, p.zoomRatio, 1e-9)
        }
        assertTrue(LensPlanner.plan(1.2, LensKind.ULTRAWIDE, real, 150, false).switchNow)
        val rel = LensPlanner.plan(1.2, LensKind.ULTRAWIDE, real, 0, released = true)
        assertTrue(rel.switchNow)
        assertEquals(LensKind.MAIN, rel.lens.kind)
        assertEquals(1.2, rel.zoomRatio, 1e-9)
    }

    @Test
    fun `UT-10_01d lente ausente`() {
        assertEquals(1.0 to 3.0, LensPlanner.zoomRange(listOf(main)))
        assertEquals(0.5 to 3.0, LensPlanner.zoomRange(real))
        val p = settled(3.0, LensKind.MAIN, real)
        assertEquals(LensKind.MAIN, p.lens.kind)
        assertEquals(3.0, p.zoomRatio, 1e-9)
        assertFalse(p.switchNow)
        assertEquals(0.5 to 3.0, LensPlanner.zoomRange(full))
    }

    @Test
    fun `UT-10_01e frontal`() {
        val front = listOf(Lens(LensKind.MAIN, 1.0, 1.0, 8.0))
        for (z in listOf(1.0, 1.7, 3.0, 5.0, 0.2)) {
            val p = settled(z, LensKind.MAIN, front)
            assertEquals(LensKind.MAIN, p.lens.kind)
            assertFalse(p.switchNow)
            assertEquals(z.coerceIn(1.0, 3.0), p.zoomRatio, 1e-9)
        }
    }

    @Test
    fun `lente atual fora da lista escolhe a mais proxima e pede troca`() {
        val p = settled(1.5, LensKind.TELE, real)
        assertEquals(LensKind.MAIN, p.lens.kind)
        assertTrue(p.switchNow)
    }
}
