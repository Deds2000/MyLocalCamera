package com.localcamera.app.state

import com.localcamera.app.protocol.Rejected

/**
 * Resultado de um `SET` (PC) ou mudança da UI do celular (F6-T01b,
 * protocolo 1.1 §9): [state] é o novo estado (mesma referência quando nada
 * mudou); [changed] informa se algo foi aplicado (`rev` incrementa só com
 * `true`); [rejected] lista apenas as chaves culpadas (D3) — quando não
 * vazia, quem chama envia `STATE` com o MESMO `rev` (D2); [captureChange]
 * é o pedido de reconfiguração de captura (F6-T02 consome com debounce de
 * 300 ms; até lá o StreamSession só age sobre o `facing`).
 */
data class ReducerResult(
    val state: AppState,
    val changed: Boolean,
    val rejected: List<Rejected>,
    val captureChange: CaptureChange?,
    /** F10-T03: efeitos de `controls.*` para o serviço/backend (vazio na maioria dos resultados). */
    val controlsEffects: List<ControlsEffect> = emptyList(),
)

/** Pedido de reconfiguração de captura emitido pelo reducer (F6-T01b→F6-T02). */
data class CaptureChange(val facing: String, val width: Int, val height: Int, val fps: Int)