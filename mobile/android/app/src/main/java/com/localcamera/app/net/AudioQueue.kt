package com.localcamera.app.net

import com.localcamera.app.audio.AudioBlock
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * Fila própria do áudio (F8-T03, protocolo §11): limitada a [maxBlocks]
 * (20 blocos de 10 ms = ~200 ms). [offer] **nunca bloqueia** a captura: com a
 * fila cheia, descarta os blocos **mais antigos** (preferir um estalo curto a
 * latência crescente). Independente da `SendQueue` do vídeo.
 */
class AudioQueue(val maxBlocks: Int = MAX_BLOCKS) {
    private val deque = LinkedBlockingDeque<AudioBlock>(maxBlocks)
    private val droppedCount = AtomicLong(0)

    /** Blocos descartados por excesso de atraso desde a criação. */
    val dropped: Long get() = droppedCount.get()

    val size: Int get() = deque.size

    fun offer(block: AudioBlock) {
        while (!deque.offerLast(block)) {
            if (deque.pollFirst() != null) droppedCount.incrementAndGet()
        }
    }

    /** Próximo bloco (o mais antigo) ou `null` após [timeoutMs]. */
    fun poll(timeoutMs: Long): AudioBlock? = deque.poll(timeoutMs, TimeUnit.MILLISECONDS)

    fun clear() = deque.clear()

    companion object {
        /** 200 ms ÷ 10 ms. */
        const val MAX_BLOCKS = 20
    }
}
