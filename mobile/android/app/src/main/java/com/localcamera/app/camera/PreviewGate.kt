package com.localcamera.app.camera

/**
 * Regra de cadência da prévia (F7-T03, P2/P3): aceita no máximo um quadro por
 * [minIntervalNs] e nenhum quando a prévia não é desejada. Pura e sem relógio
 * próprio (o chamador passa `System.nanoTime()`); usada só na thread do analisador.
 */
class PreviewGate(private val minIntervalNs: Long = DEFAULT_INTERVAL_NS) {
    private var lastNs = 0L
    private var hasLast = false

    fun accept(nowNs: Long, wanted: Boolean): Boolean {
        if (!wanted) return false
        if (hasLast && nowNs - lastNs < minIntervalNs) return false
        lastNs = nowNs
        hasLast = true
        return true
    }

    companion object {
        /** ~15 quadros/s exibidos. */
        const val DEFAULT_INTERVAL_NS = 66_000_000L
    }
}
