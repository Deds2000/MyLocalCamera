package com.localcamera.app.state

import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.ControlsState
import com.localcamera.app.protocol.FocusState
import com.localcamera.app.protocol.SetValue

/** Zoom/EV guardados por câmera (`stream-prefs.json`, F10-T03); `aeLock` e foco nunca são persistidos. */
data class ControlsMemory(val zoom: Double = 1.0, val ev: Double = 0.0)

/** Efeito pedido ao serviço/backend de câmera por um `controls.*` aplicado (F10-T06..T08). */
sealed class ControlsEffect {
    data class Zoom(val value: Double) : ControlsEffect()
    data class Ev(val value: Double) : ControlsEffect()
    data class AeLock(val on: Boolean) : ControlsEffect()
    data class FocusMode(val mode: String) : ControlsEffect()
    /** Ação (não é estado): coordenadas normalizadas 0..1 no quadro codificado. */
    data class FocusTap(val x: Double, val y: Double) : ControlsEffect()
}

/** Resultado de um item `controls.*`: novo estado (igual ao anterior se no-op) e o efeito, se houver. */
internal class ControlsApplied(val state: AppState, val effect: ControlsEffect?)

/** Regras puras do reducer para os controles (mantém `StateReducer.kt` enxuto). */
internal object ControlsReducer {
    private val AUTO = FocusState("auto")

    /** Lente do zoom pelas faixas anunciadas (`from`); sem caps, `main`. */
    fun lensFor(zoom: Double, caps: CameraControlsCaps?): String {
        val lenses = caps?.zoom?.lenses.orEmpty()
        return lenses.sortedBy { it.from }.lastOrNull { it.from <= zoom + 1e-6 }?.kind
            ?: lenses.minByOrNull { it.from }?.kind ?: "main"
    }

    /** Estados iniciais por câmera a partir das memórias salvas (zoom/EV limitados às caps). */
    fun initial(saved: Map<String, ControlsMemory>, caps: (String) -> CameraControlsCaps?): Map<String, ControlsState> =
        listOf("back", "front").associateWith { f ->
            val c = caps(f)
            val m = saved[f] ?: ControlsMemory()
            val zoom = c?.zoom?.let { ControlsValidator.snap(m.zoom, it.min, it.step, it.min, it.max) } ?: m.zoom
            val ev = c?.ev?.let { ControlsValidator.snap(m.ev, 0.0, it.step, it.min, it.max) } ?: m.ev
            ControlsState(zoom = zoom, lens = lensFor(zoom, c), ev = ev)
        }

    /** Troca de câmera: restaura zoom/EV salvos da nova e reseta `aeLock`/foco (§9). */
    fun onCameraSwitch(cur: AppState, target: String, caps: CameraControlsCaps?): Map<String, ControlsState> {
        val saved = cur.controlsByCamera[target] ?: ControlsState()
        return cur.controlsByCamera + (target to saved.copy(lens = lensFor(saved.zoom, caps), aeLock = false, focus = AUTO))
    }

    /** Aplica um item já validado (valor normalizado por [ControlsValidator.validate]). */
    fun apply(cur: AppState, key: String, value: SetValue, caps: CameraControlsCaps?): ControlsApplied {
        val c = cur.controls
        fun with(n: ControlsState, e: ControlsEffect) =
            if (n == c) ControlsApplied(cur, null)
            else ControlsApplied(cur.withControls(n), e)
        return when (key) {
            "controls.zoom" -> {
                val z = (value as SetValue.FloatNum).value
                with(c.copy(zoom = z, lens = lensFor(z, caps)), ControlsEffect.Zoom(z))
            }
            "controls.ev" -> {
                val e = (value as SetValue.FloatNum).value
                with(c.copy(ev = e), ControlsEffect.Ev(e))
            }
            "controls.aeLock" -> {
                val b = (value as SetValue.Bool).value
                with(c.copy(aeLock = b), ControlsEffect.AeLock(b))
            }
            "controls.focus.mode" -> {
                val m = (value as SetValue.Str).value
                with(c.copy(focus = FocusState(m)), ControlsEffect.FocusMode(m))
            }
            "controls.focus.tap" -> { // ação: sempre executa, o estado vem do backend (T08)
                val (x, y) = ControlsValidator.parseTap((value as SetValue.Str).value)!!
                ControlsApplied(cur, ControlsEffect.FocusTap(x, y))
            }
            else -> ControlsApplied(cur, null)
        }
    }

    /** Memória persistível (zoom/EV) das duas câmeras. */
    fun memory(s: AppState): Map<String, ControlsMemory> =
        s.controlsByCamera.mapValues { ControlsMemory(it.value.zoom, it.value.ev) }

    /** JSON de `STATE.controls` em ordem estável (org.json da JVM não preserva ordem). */
    fun json(c: ControlsState): String = buildString {
        append("{\"zoom\":").append(c.zoom)
        append(",\"lens\":").append(org.json.JSONObject.quote(c.lens))
        append(",\"ev\":").append(c.ev)
        append(",\"aeLock\":").append(c.aeLock)
        append(",\"focus\":{\"mode\":").append(org.json.JSONObject.quote(c.focus.mode))
        c.focus.x?.let { append(",\"x\":").append(it) }
        c.focus.y?.let { append(",\"y\":").append(it) }
        append("}}")
    }
}

/**
 * Agregação de `STATE` durante arraste (§9, F10-T03): no máximo um envio por [intervalMs]
 * (padrão 100 ms = 10/s) e o último valor nunca se perde. Puro: o chamador fornece o relógio.
 * Uso: a cada mudança, `if (onChange(now)) enviar()`; senão agendar `nextDeadline()` e, no
 * prazo, `if (onTimer(now)) enviar()` (envia o estado mais recente no momento do envio).
 */
class StateThrottle(private val intervalMs: Long = 100) {
    private var lastSentMs: Long? = null
    private var pending = false

    /** `true` = enviar agora; `false` = agregado, aguardar [nextDeadline]. */
    @Synchronized
    fun onChange(nowMs: Long): Boolean {
        val last = lastSentMs
        if (last == null || nowMs - last >= intervalMs) {
            lastSentMs = nowMs
            pending = false
            return true
        }
        pending = true
        return false
    }

    /** Instante em que o envio agregado deve ocorrer, ou `null` sem pendência. */
    @Synchronized
    fun nextDeadline(): Long? = if (pending) lastSentMs?.plus(intervalMs) else null

    /** No prazo: `true` = enviar o valor mais recente. */
    @Synchronized
    fun onTimer(nowMs: Long): Boolean {
        val last = lastSentMs ?: return false
        if (!pending || nowMs - last < intervalMs) return false
        lastSentMs = nowMs
        pending = false
        return true
    }
}
