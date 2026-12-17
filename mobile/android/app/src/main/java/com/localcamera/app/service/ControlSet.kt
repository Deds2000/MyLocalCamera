package com.localcamera.app.service

import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import java.util.Locale

/**
 * F10-T09: pedido da UI do celular (`setControl`) → [SetItem] do mesmo reducer do SET do PC.
 * Só as chaves `controls.*` do protocolo 1.2; valor chega como texto e é tipado pela chave.
 * Puro (testável em JVM).
 */
object ControlSet {
    const val KEY_TAP = "controls.focus.tap"

    fun item(key: String, raw: String): SetItem? = when (key) {
        "controls.zoom", "controls.ev" -> raw.toDoubleOrNull()?.takeIf { it.isFinite() }?.let { SetItem(key, SetValue.FloatNum(it)) }
        "controls.aeLock" -> when (raw) {
            "true" -> SetItem(key, SetValue.Bool(true))
            "false" -> SetItem(key, SetValue.Bool(false))
            else -> null
        }
        "controls.focus.mode" -> if (raw == "auto" || raw == "locked") SetItem(key, SetValue.Str(raw)) else null
        KEY_TAP -> raw.takeIf { parseTap(it) }?.let { SetItem(key, SetValue.Str(it)) }
        else -> null
    }

    /** Valor `"x,y"` do toque (0..1, ponto decimal) para o SET `controls.focus.tap`. */
    fun tapValue(x: Double, y: Double): String = String.format(Locale.US, "%.4f,%.4f", x, y)

    private fun parseTap(s: String): Boolean {
        val p = s.split(',')
        if (p.size != 2) return false
        val x = p[0].toDoubleOrNull() ?: return false
        val y = p[1].toDoubleOrNull() ?: return false
        return x in 0.0..1.0 && y in 0.0..1.0
    }
}
