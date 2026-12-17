package com.localcamera.app.service

import com.localcamera.app.camera.ControlsResult
import com.localcamera.app.camera.EvConverter
import com.localcamera.app.camera.Lens
import com.localcamera.app.camera.LensKind
import com.localcamera.app.camera.LensPlanner
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.ControlsState
import com.localcamera.app.protocol.FocusState
import com.localcamera.app.state.ControlsEffect
import kotlin.math.abs
import kotlin.math.roundToInt

/** Chamada ao backend de câmera (`null` = não mexe). */
data class ControlsCall(val zoomRatio: Float? = null, val evIndex: Int? = null, val aeLock: Boolean? = null) {
    val isEmpty: Boolean get() = zoomRatio == null && evIndex == null && aeLock == null
}

/** Valores reais a devolver ao reducer (`null` = igual ao estado, nada a reportar). */
data class ControlsReport(
    val zoom: Double? = null,
    val lens: String? = null,
    val ev: Double? = null,
    val aeLock: Boolean? = null,
    val failed: List<String> = emptyList(),
    val focus: FocusState? = null,
) {
    val isEmpty: Boolean get() = zoom == null && ev == null && aeLock == null && failed.isEmpty() && focus == null
}

/**
 * Cola pura entre `ControlsEffect` do reducer e o backend (F10-T06): converte zoom do protocolo
 * (0,5..3,0) em `zoomRatio` da lente **atualmente vinculada** ([LensPlanner], sem trocar de lente:
 * a troca é do T07) e EV em índice; e o resultado real de volta em valores do protocolo.
 */
object ControlsPlan {
    private const val TOLERANCE = 1e-3

    /** Lentes do [LensPlanner] a partir das faixas anunciadas (maxRatio vai até o início da próxima lente). */
    fun lenses(caps: CameraControlsCaps?): List<Lens> {
        val zoom = caps?.zoom ?: return emptyList()
        val sorted = zoom.lenses.mapNotNull { l -> kindOf(l.kind)?.let { it to l.from } }.sortedBy { it.second }
        return sorted.mapIndexed { i, (kind, from) ->
            val end = sorted.getOrNull(i + 1)?.second ?: zoom.max
            Lens(kind, from, 1.0, maxOf(end / from, 1.0))
        }
    }

    /** `zoomRatio` da lente [bound] para o zoom [z] do protocolo; `null` sem lentes anunciadas. */
    fun zoomRatio(z: Double, bound: LensKind, caps: CameraControlsCaps?): Float? {
        val lenses = lenses(caps)
        if (lenses.isEmpty()) return null
        // stableMs=0 e released=false: nunca troca de lente aqui (T07); só limita à lente atual.
        return LensPlanner.plan(z, bound, lenses, 0L, false).zoomRatio.toFloat()
    }

    fun evIndex(ev: Double, caps: CameraControlsCaps?): Int? {
        val e = caps?.ev ?: return null
        if (e.step <= 0.0) return null
        return EvConverter.evToIndex(ev, e.step, (e.min / e.step).roundToInt(), (e.max / e.step).roundToInt())
    }

    /** Efeitos do reducer → chamada ao backend (último de cada tipo vence; foco é do T08). */
    fun call(effects: List<ControlsEffect>, bound: LensKind, caps: CameraControlsCaps?): ControlsCall {
        var zoom: Float? = null
        var ev: Int? = null
        var ae: Boolean? = null
        for (e in effects) when (e) {
            is ControlsEffect.Zoom -> zoom = zoomRatio(e.value, bound, caps) ?: zoom
            is ControlsEffect.Ev -> ev = evIndex(e.value, caps) ?: ev
            is ControlsEffect.AeLock -> if (caps?.aeLock == true) ae = e.on
            else -> {}
        }
        return ControlsCall(zoom, ev, ae)
    }

    /** Chamada inicial ao abrir/trocar a câmera (D8): zoom/EV do estado e AE destravado. */
    fun startCall(c: ControlsState, bound: LensKind, caps: CameraControlsCaps?): ControlsCall =
        ControlsCall(
            zoomRatio(c.zoom, bound, caps),
            if (c.ev != 0.0) evIndex(c.ev, caps) else null,
            if (caps?.aeLock == true) false else null,
        )

    /** Resultado real → valores a reportar ao reducer (só o que difere do estado [cur]). */
    fun report(r: ControlsResult, bound: LensKind, caps: CameraControlsCaps?, cur: ControlsState): ControlsReport {
        val base = lenses(caps).firstOrNull { it.kind == bound }?.base ?: 1.0
        val z = r.zoomRatio?.let { it * base }?.takeIf { abs(it - cur.zoom) > TOLERANCE }
            ?.let { v -> caps?.zoom?.let { c -> v.coerceIn(c.min, c.max) } ?: v }
        val ev = r.evIndex?.let { i -> caps?.ev?.let { EvConverter.indexToEv(i, it.step) } }
            ?.takeIf { abs(it - cur.ev) > TOLERANCE }
        val ae = r.aeLock?.takeIf { it != cur.aeLock }
        return ControlsReport(
            zoom = z?.let { (it * 10_000.0).roundToInt() / 10_000.0 },
            lens = if (z != null) bound.code else null,
            ev = ev?.let { (it * 10_000.0).roundToInt() / 10_000.0 },
            aeLock = ae,
            failed = r.failed,
            focus = r.focus?.let { f ->
                FocusState(f.mode, f.x?.let(::round4), f.y?.let(::round4))
            }?.takeIf { it != cur.focus },
        )
    }

    private fun round4(v: Double) = (v * 10_000.0).roundToInt() / 10_000.0

    private fun kindOf(code: String): LensKind? = LensKind.entries.firstOrNull { it.code == code }
}
