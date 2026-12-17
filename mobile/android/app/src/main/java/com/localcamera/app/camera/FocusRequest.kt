package com.localcamera.app.camera

/** Pedido de foco ao backend (F10-T08). `Tap` usa coordenadas normalizadas do quadro codificado. */
sealed interface FocusRequest {
    data class Tap(val x: Double, val y: Double) : FocusRequest
    data object Lock : FocusRequest
    data object Auto : FocusRequest
}

/** Foco efetivo depois de um [FocusRequest]: `mode` = `auto`/`tap`/`locked` (+ `x,y` no `tap`). */
data class FocusOutcome(val mode: String, val x: Double? = null, val y: Double? = null)
