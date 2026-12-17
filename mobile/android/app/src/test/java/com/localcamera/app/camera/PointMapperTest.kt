package com.localcamera.app.camera

import org.junit.Test


class PointMapperTest {
    // Quadro 200x100 (paisagem). Em 0/180 a view 200x100 mostra 1:1; em 90/270 a view 100x200.
    private fun map(tx: Double, ty: Double, rot: Int, mirror: Boolean, fit: PreviewFit = PreviewFit.CONTAIN): FramePoint? {
        val swap = rot % 180 != 0
        val vw = if (swap) 100.0 else 200.0
        val vh = if (swap) 200.0 else 100.0
        return PointMapper.toFrame(tx * vw, ty * vh, vw, vh, 200.0, 100.0, rot, mirror, fit)
    }

    private fun assertPt(exp: Pair<Double, Double>, got: FramePoint?, msg: String) {
        val g = assertNotNull(got, msg)
        assertEquals(exp.first, g.x, 1e-9, "$msg x")
        assertEquals(exp.second, g.y, 1e-9, "$msg y")
    }

    @Test
    fun `UT-10_03a centro e cantos em todos os giros e espelho`() {
        for (rot in listOf(0, 90, 180, 270)) for (m in listOf(false, true)) assertPt(0.5 to 0.5, map(0.5, 0.5, rot, m), "centro $rot $m")
        // Tabela dourada: canto superior esquerdo da view (0,0) -> ponto no quadro.
        val golden = mapOf(
            Triple(0, false, 0) to (0.0 to 0.0),
            Triple(0, true, 0) to (1.0 to 0.0),
            Triple(90, false, 0) to (0.0 to 1.0),
            Triple(90, true, 0) to (0.0 to 0.0),
            Triple(180, false, 0) to (1.0 to 1.0),
            Triple(180, true, 0) to (0.0 to 1.0),
            Triple(270, false, 0) to (1.0 to 0.0),
            Triple(270, true, 0) to (1.0 to 1.0),
        )
        for ((k, exp) in golden) assertPt(exp, map(0.0, 0.0, k.first, k.second), "canto ${k.first} mirror=${k.second}")
        // Canto inferior direito da view = oposto (giro 90, sem espelho: quadro (1,0)).
        assertPt(1.0 to 0.0, map(1.0, 1.0, 90, false), "br 90")
    }

    @Test
    fun `UT-10_03a roundtrip com PreviewTransform - frente do giro`() {
        // Ponto (0.25, 0.75) do quadro, projetado na view (giro horario, depois espelho), deve voltar igual.
        val x = 0.25; val y = 0.75
        for (rot in listOf(0, 90, 180, 270)) for (m in listOf(false, true)) {
            var (u, v) = when (rot) {
                90 -> (1 - y) to x
                180 -> (1 - x) to (1 - y)
                270 -> y to (1 - x)
                else -> x to y
            }
            if (m) u = 1 - u
            assertPt(x to y, map(u, v, rot, m), "rt $rot $m")
        }
    }

    @Test
    fun `UT-10_03a rotacao fora de 360 e normalizada`() {
        assertPt(map(0.1, 0.2, 90, false)!!.let { it.x to it.y }, PointMapper.toFrame(10.0, 40.0, 100.0, 200.0, 200.0, 100.0, 450, false, PreviewFit.CONTAIN), "450")
    }

    @Test
    fun `UT-10_03b contain devolve null nas barras`() {
        // Quadro 200x100 (2:1) numa view 200x200: imagem ocupa y de 50 a 150.
        assertNull(PointMapper.toFrame(100.0, 10.0, 200.0, 200.0, 200.0, 100.0, 0, false, PreviewFit.CONTAIN))
        assertNull(PointMapper.toFrame(100.0, 190.0, 200.0, 200.0, 200.0, 100.0, 0, false, PreviewFit.CONTAIN))
        assertPt(0.5 to 0.0, PointMapper.toFrame(100.0, 50.0, 200.0, 200.0, 200.0, 100.0, 0, false, PreviewFit.CONTAIN), "borda")
        // View larga (400x100) com quadro 2:1: barras laterais de 100 px.
        assertNull(PointMapper.toFrame(50.0, 50.0, 400.0, 100.0, 200.0, 100.0, 0, false, PreviewFit.CONTAIN))
        assertPt(0.0 to 0.5, PointMapper.toFrame(100.0, 50.0, 400.0, 100.0, 200.0, 100.0, 0, false, PreviewFit.CONTAIN), "borda esq")
    }

    @Test
    fun `UT-10_03b cover recorta`() {
        // View 200x200, quadro 200x100, cover: escala 2, imagem 400x200 centrada; x visivel 0.25..0.75.
        assertPt(0.25 to 0.5, PointMapper.toFrame(0.0, 100.0, 200.0, 200.0, 200.0, 100.0, 0, false, PreviewFit.COVER), "esq")
        assertPt(0.75 to 0.5, PointMapper.toFrame(200.0, 100.0, 200.0, 200.0, 200.0, 100.0, 0, false, PreviewFit.COVER), "dir")
        assertPt(0.5 to 0.0, PointMapper.toFrame(100.0, 0.0, 200.0, 200.0, 200.0, 100.0, 0, false, PreviewFit.COVER), "topo")
    }

    @Test
    fun `dimensoes invalidas devolvem null`() {
        assertNull(PointMapper.toFrame(1.0, 1.0, 0.0, 100.0, 200.0, 100.0, 0, false, PreviewFit.CONTAIN))
        assertNull(PointMapper.toFrame(1.0, 1.0, 100.0, 100.0, 0.0, 100.0, 0, false, PreviewFit.CONTAIN))
    }
}
