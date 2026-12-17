package com.localcamera.app.camera

/** Ajuste da imagem na view: CONTAIN (barras) ou COVER (recorte). */
enum class PreviewFit { CONTAIN, COVER }

/** Ponto normalizado (0..1) no quadro codificado, origem no canto superior esquerdo. */
data class FramePoint(val x: Double, val y: Double)

/**
 * Toque na prévia -> ponto no quadro codificado (F10 D6). Inversa exata de [PreviewTransform]:
 * a view mostra o quadro girado (horário) e depois espelhado na horizontal; aqui desfaz fit,
 * espelho e giro, nessa ordem.
 */
object PointMapper {
    fun toFrame(
        tx: Double, ty: Double,
        viewW: Double, viewH: Double,
        frameW: Double, frameH: Double,
        rotation: Int, mirror: Boolean, fit: PreviewFit,
    ): FramePoint? {
        if (viewW <= 0 || viewH <= 0 || frameW <= 0 || frameH <= 0) return null
        if (!tx.isFinite() || !ty.isFinite()) return null
        val rot = PreviewTransform.sanitizeUser(PreviewTransform.totalRotation(rotation, 0))
        val swap = PreviewTransform.swapsAxes(rot)
        val dw = if (swap) frameH else frameW
        val dh = if (swap) frameW else frameH
        val sx = viewW / dw
        val sy = viewH / dh
        val s = if (fit == PreviewFit.CONTAIN) minOf(sx, sy) else maxOf(sx, sy)
        val u0 = (tx - (viewW - dw * s) / 2) / (dw * s)
        val v = (ty - (viewH - dh * s) / 2) / (dh * s)
        if (u0 < 0.0 || u0 > 1.0 || v < 0.0 || v > 1.0) return null
        val u = if (mirror) 1.0 - u0 else u0
        return when (rot) {
            90 -> FramePoint(v, 1.0 - u)
            180 -> FramePoint(1.0 - u, 1.0 - v)
            270 -> FramePoint(1.0 - v, u)
            else -> FramePoint(u, v)
        }
    }
}
