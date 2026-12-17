package com.localcamera.app.camera

import kotlin.math.roundToInt

/** Conversão entre compensação de exposição em EV e índice do CameraX (F10 D4), lógica pura. */
object EvConverter {
    /** EV -> índice (arredondado ao passo, limitado a [minIndex], [maxIndex]). Entrada inválida -> 0 limitado. */
    fun evToIndex(ev: Double, step: Double, minIndex: Int, maxIndex: Int): Int {
        if (!ev.isFinite() || !step.isFinite() || step <= 0.0) return 0.coerceIn(minIndex, maxIndex)
        return (ev / step).roundToInt().coerceIn(minIndex, maxIndex)
    }

    fun indexToEv(index: Int, step: Double): Double = index * step
}
