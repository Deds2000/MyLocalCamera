package com.localcamera.app.state

import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.ControlsState
import com.localcamera.app.protocol.SetValue
import kotlin.math.roundToLong

/** Resultado de [ControlsValidator.validate]: valor normalizado ou motivo de rejeição (protocolo §9). */
sealed class ControlsCheck {
    /** [value] já normalizado (zoom/EV arredondados ao passo). */
    data class Ok(val value: SetValue) : ControlsCheck()
    data class Rejected(val reason: String) : ControlsCheck()
}

/**
 * Validação das chaves `controls.*` do `SET` (protocolo 1.2 §9, F10-T03) contra as caps da
 * câmera **ativa** (`null` = a câmera não anunciou controles → `unsupported`). Puro, sem I/O.
 * Tipo errado ou fora da faixa → `out_of_range`; recurso ausente → `unsupported`.
 */
object ControlsValidator {
    private const val EPS = 1e-6

    fun validate(key: String, value: SetValue, caps: CameraControlsCaps?, cur: ControlsState): ControlsCheck {
        if (caps == null) return ControlsCheck.Rejected("unsupported")
        return when (key) {
            "controls.zoom" -> {
                val z = caps.zoom ?: return unsupported()
                val v = number(value) ?: return outOfRange()
                if (v < z.min - EPS || v > z.max + EPS) return outOfRange()
                ok(snap(v, z.min, z.step, z.min, z.max))
            }
            "controls.ev" -> {
                val e = caps.ev ?: return unsupported()
                val v = number(value) ?: return outOfRange()
                if (v < e.min - EPS || v > e.max + EPS) return outOfRange()
                ok(snap(v, 0.0, e.step, e.min, e.max))
            }
            "controls.aeLock" -> {
                val b = (value as? SetValue.Bool)?.value ?: return outOfRange()
                if (!caps.aeLock && b != cur.aeLock) unsupported() else ControlsCheck.Ok(SetValue.Bool(b))
            }
            "controls.focus.mode" -> {
                val m = (value as? SetValue.Str)?.value ?: return outOfRange()
                when (m) {
                    "auto" -> if (caps.focus == null && cur.focus.mode != "auto") unsupported() else ControlsCheck.Ok(value)
                    "locked" -> if (focusAllowed(caps, cur, needLock = true)) ControlsCheck.Ok(value) else unsupported()
                    else -> outOfRange()
                }
            }
            "controls.focus.tap" -> {
                val s = (value as? SetValue.Str)?.value ?: return outOfRange()
                if (parseTap(s) == null) return outOfRange()
                if (focusAllowed(caps, cur, needLock = false)) ControlsCheck.Ok(value) else unsupported()
            }
            else -> ControlsCheck.Ok(value) // chave `controls.*` desconhecida: ignorada pelo reducer
        }
    }

    /** `"x,y"` com x,y finitos em [0,1] → par; senão `null`. */
    fun parseTap(s: String): Pair<Double, Double>? {
        val parts = s.split(',')
        if (parts.size != 2) return null
        val x = parts[0].trim().toDoubleOrNull() ?: return null
        val y = parts[1].trim().toDoubleOrNull() ?: return null
        if (!x.isFinite() || !y.isFinite() || x !in 0.0..1.0 || y !in 0.0..1.0) return null
        return x to y
    }

    private fun focusAllowed(caps: CameraControlsCaps, cur: ControlsState, needLock: Boolean): Boolean {
        val f = caps.focus ?: return false
        if (needLock && !f.lock) return false
        if (!needLock && !f.tap) return false
        return cur.lens !in f.noFocusLenses
    }

    private fun number(v: SetValue): Double? = when (v) {
        is SetValue.IntNum -> v.value.toDouble()
        is SetValue.FloatNum -> v.value
        else -> null
    }?.takeIf { it.isFinite() }

    /** Arredonda ao múltiplo de [step] a partir de [origin], limita a [min,max] e tira ruído de ponto flutuante. */
    internal fun snap(v: Double, origin: Double, step: Double, min: Double, max: Double): Double {
        val s = if (step > 0) origin + ((v - origin) / step).roundToLong() * step else v
        return (s.coerceIn(min, max) * 10_000.0).roundToLong() / 10_000.0
    }

    private fun ok(d: Double) = ControlsCheck.Ok(SetValue.FloatNum(d))
    private fun outOfRange() = ControlsCheck.Rejected("out_of_range")
    private fun unsupported() = ControlsCheck.Rejected("unsupported")
}
