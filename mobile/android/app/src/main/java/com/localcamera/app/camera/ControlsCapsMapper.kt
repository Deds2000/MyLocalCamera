package com.localcamera.app.camera

import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.EvCaps
import com.localcamera.app.protocol.FocusCaps
import com.localcamera.app.protocol.ZoomCaps
import com.localcamera.app.protocol.ZoomLensCap
import kotlin.math.hypot
import kotlin.math.roundToInt

/** Dados brutos de uma câmera Camera2 (F10-T05); só valores, sem dependência do Android. */
data class LensData(
    val id: String,
    val back: Boolean,
    val focalMm: Double,
    val sensorWidthMm: Double,
    val sensorHeightMm: Double,
    val zoomMin: Double,
    val zoomMax: Double,
    /** `LENS_INFO_MINIMUM_FOCUS_DISTANCE`: 0 = foco fixo. */
    val minFocusDistance: Double,
    val aeMinIndex: Int,
    val aeMaxIndex: Int,
    val aeStep: Double,
    val aeLockAvailable: Boolean,
)

/**
 * Mapeia dados das câmeras para `caps.cameras[].controls` (F10-T05, D1/D3/D10), lógica pura.
 * Lentes detectadas pelo FOV equivalente vs a principal (distância focal / diagonal do sensor),
 * sem ids fixos; só lentes realmente passadas (acessíveis ao CameraX) entram.
 */
object ControlsCapsMapper {
    private const val ZOOM_STEP = 0.05
    private const val ULTRA_MIN_BASE = 0.3
    private const val ULTRA_MAX_BASE = 0.8
    private const val TELE_MIN_BASE = 1.8

    /** Zoom equivalente do 1x da lente em relação à [main] (1,0 = igual). */
    fun equivalentBase(lens: LensData, main: LensData): Double =
        fovFactor(lens) / fovFactor(main)

    private fun fovFactor(d: LensData): Double = d.focalMm / hypot(d.sensorWidthMm, d.sensorHeightMm)

    /** Lente física (kind + dado) detectada para [main] entre as câmeras de mesmo facing. */
    data class Detected(val kind: LensKind, val canonicalBase: Double, val data: LensData)

    fun detectLenses(main: LensData, others: List<LensData>): List<Detected> {
        val found = mutableListOf(Detected(LensKind.MAIN, 1.0, main))
        if (!main.back) return found // D3: frontal sem troca de lente
        val cands = others.filter { it.back && it.id != main.id && it.focalMm > 0 }
        cands.filter { equivalentBase(it, main) in ULTRA_MIN_BASE..ULTRA_MAX_BASE }
            .minByOrNull { kotlin.math.abs(equivalentBase(it, main) - 0.5) }
            ?.let { found += Detected(LensKind.ULTRAWIDE, 0.5, it) }
        cands.filter { equivalentBase(it, main) >= TELE_MIN_BASE }
            .minByOrNull { kotlin.math.abs(equivalentBase(it, main) - 3.0) }
            ?.let { found += Detected(LensKind.TELE, 3.0, it) }
        return found.sortedBy { it.canonicalBase }
    }

    /** Lentes do [LensPlanner] a partir das detectadas (maxRatio = até o início da próxima lente). */
    fun plannerLenses(detected: List<Detected>): List<Lens> = detected.mapIndexed { i, d ->
        val next = detected.getOrNull(i + 1)?.canonicalBase
        val max = if (next != null) minOf(d.data.zoomMax, next / d.canonicalBase) else d.data.zoomMax
        Lens(d.kind, d.canonicalBase, d.data.zoomMin.coerceAtLeast(1.0), maxOf(max, 1.0))
    }

    /** Controles da câmera principal [main]; [others] = demais câmeras acessíveis. */
    fun map(main: LensData, others: List<LensData>): CameraControlsCaps {
        val detected = detectLenses(main, others)
        val lenses = plannerLenses(detected)
        val (zMin, zMax) = LensPlanner.zoomRange(lenses)
        val zoom = ZoomCaps(
            round(zMin), round(zMax), ZOOM_STEP,
            detected.map { ZoomLensCap(it.kind.code, it.canonicalBase) },
        )
        val ev = if (main.aeStep > 0.0 && main.aeMaxIndex > main.aeMinIndex) {
            EvCaps(round(main.aeMinIndex * main.aeStep), round(main.aeMaxIndex * main.aeStep), round(main.aeStep))
        } else {
            null
        }
        val mainHasAf = main.minFocusDistance > 0.0
        val noFocus = if (mainHasAf) {
            detected.filter { it.data.minFocusDistance <= 0.0 }.map { it.kind.code }
        } else {
            emptyList()
        }
        return CameraControlsCaps(
            zoom = zoom,
            ev = ev,
            aeLock = main.aeLockAvailable,
            focus = FocusCaps(tap = mainHasAf, lock = mainHasAf, noFocusLenses = noFocus),
        )
    }

    private fun round(v: Double): Double = (v * 1_000_000).roundToInt() / 1_000_000.0
}
