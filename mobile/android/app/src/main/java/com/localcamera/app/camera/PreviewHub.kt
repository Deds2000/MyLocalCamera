package com.localcamera.app.camera

import android.graphics.Bitmap

/** Destino dos quadros da prévia (F7-T03); chamado na thread do analisador. */
interface PreviewSink {
    /** [bitmap] vem sem rotação; [rotationDegrees] é o giro (0/90/180/270) para ficar em pé. */
    fun onFrame(bitmap: Bitmap, rotationDegrees: Int)
}

/**
 * Ponto de encontro entre a câmera (produtora) e a view nativa (consumidora)
 * da prévia — evita acoplar o backend ao plugin/Activity. Estado só por
 * campos `@Volatile`; nenhum dado de quadro é guardado aqui.
 */
object PreviewHub {
    /** Consumidor atual (o plugin registra/desregistra). */
    @Volatile var sink: PreviewSink? = null

    /** `true` só com a prévia visível e a Activity à frente; senão o analisador descarta o quadro. */
    @Volatile var wanted: Boolean = false

    /** `false` se o bind com `ImageAnalysis` falhou (P7) e a sessão segue sem prévia. */
    @Volatile var available: Boolean = true
        private set

    /** Quadros que chegaram ao analisador (inclui os descartados) — só diagnóstico. */
    @Volatile var framesAnalyzed: Long = 0

    /** Quadros entregues ao [sink] — só diagnóstico. */
    @Volatile var framesOffered: Long = 0

    /** Notificado quando [available] muda (plugin → evento JS). */
    @Volatile var onAvailabilityChanged: ((Boolean) -> Unit)? = null

    fun reportAvailability(value: Boolean) {
        if (available == value) return
        available = value
        onAvailabilityChanged?.invoke(value)
    }
}
