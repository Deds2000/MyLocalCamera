package com.localcamera.app.camera

/** Tipo de lente (código do protocolo 1.2: `ultrawide` | `main` | `tele`). */
enum class LensKind(val code: String) { ULTRAWIDE("ultrawide"), MAIN("main"), TELE("tele") }

/**
 * Lente disponível numa câmera (F10-T04). [base] = zoom equivalente do 1x nativo da lente
 * (ultra 0,5; principal 1; tele 3; frontal 1). [minRatio]/[maxRatio] = faixa do `zoomRatio` do CameraX.
 */
data class Lens(
    val kind: LensKind,
    val base: Double,
    val minRatio: Double = 1.0,
    val maxRatio: Double = 1.0,
)

/** Resultado do planejamento: lente a usar, `zoomRatio` nela e se a troca deve ser feita agora. */
data class LensPlan(val lens: Lens, val zoomRatio: Double, val switchNow: Boolean)

/**
 * Escolha de lente e zoom com histerese (F10 D2), lógica pura. Constantes de limiar só aqui.
 * Sem a lente alvo, fica na mais próxima (faixa encolhida, D10).
 */
object LensPlanner {
    /** Sobe para a principal em z >= 1,00; desce para a ultra-wide em z < 0,95. */
    const val MAIN_UP = 1.00
    const val MAIN_DOWN = 0.95

    /** Sobe para a tele em z >= 2,98; desce para a principal em z < 2,85. */
    const val TELE_UP = 2.98
    const val TELE_DOWN = 2.85

    /** Tempo estável de z exigido antes de trocar de lente. */
    const val STABLE_MS = 150L

    /** Limites absolutos do slider (D1/D3). */
    const val SLIDER_MIN = 0.5
    const val SLIDER_MAX = 3.0

    private const val EPS = 1e-6

    /** Faixa anunciada do slider para a lista de lentes: (min, max). */
    fun zoomRange(lenses: List<Lens>): Pair<Double, Double> {
        val sorted = lenses.sortedBy { it.base }
        if (sorted.isEmpty()) return SLIDER_MIN to SLIDER_MIN
        val min = (sorted.first().base * sorted.first().minRatio).coerceAtLeast(SLIDER_MIN)
        val max = (sorted.last().base * sorted.last().maxRatio).coerceAtMost(SLIDER_MAX)
        return min to maxOf(min, max)
    }

    fun plan(
        z: Double,
        currentLens: LensKind,
        lenses: List<Lens>,
        stableMs: Long,
        released: Boolean,
    ): LensPlan {
        val sorted = lenses.sortedBy { it.base }
        require(sorted.isNotEmpty()) { "lenses vazia" }
        val (zMin, zMax) = zoomRange(sorted)
        val zc = z.coerceIn(zMin, zMax)
        val curIdx = sorted.indexOfFirst { it.kind == currentLens }
        val start = if (curIdx >= 0) curIdx else nearest(sorted, zc)
        var idx = start
        while (idx + 1 < sorted.size && zc >= upThreshold(sorted[idx + 1].kind) - EPS) idx++
        while (idx > 0 && zc < downThreshold(sorted[idx].kind) - EPS) idx--
        val wantSwitch = idx != start || curIdx < 0
        val switchNow = wantSwitch && (stableMs >= STABLE_MS || released)
        val lens = if (switchNow) sorted[idx] else sorted[start]
        return LensPlan(lens, ratioFor(zc, lens), switchNow)
    }

    private fun ratioFor(z: Double, lens: Lens): Double =
        (z / lens.base).coerceIn(lens.minRatio, lens.maxRatio)

    private fun nearest(sorted: List<Lens>, z: Double): Int =
        sorted.indices.minByOrNull { kotlin.math.abs(sorted[it].base - z) } ?: 0

    private fun upThreshold(kind: LensKind): Double = when (kind) {
        LensKind.ULTRAWIDE -> SLIDER_MIN
        LensKind.MAIN -> MAIN_UP
        LensKind.TELE -> TELE_UP
    }

    private fun downThreshold(kind: LensKind): Double = when (kind) {
        LensKind.ULTRAWIDE -> Double.NEGATIVE_INFINITY
        LensKind.MAIN -> MAIN_DOWN
        LensKind.TELE -> TELE_DOWN
    }
}
