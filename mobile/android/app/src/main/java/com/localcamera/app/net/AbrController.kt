package com.localcamera.app.net

/**
 * Bitrate adaptativo (F6-T07). Puro: o relógio entra por parâmetro e quem chama
 * aplica o resultado no encoder. Chame [tick] uma vez por segundo.
 */
class AbrController {
    private var current = 0
    private var target = 0
    private var lastReductionMs = Long.MIN_VALUE / 2
    private var lastDropMs = Long.MIN_VALUE / 2
    private var stableTicks = 0

    /** Descarte observado (na `SendQueue` ou informado pelo PC em `STATS`). */
    @Synchronized
    fun onDrop(nowMs: Long) {
        lastDropMs = nowMs
    }

    /** Devolve o bitrate (kbps) que deve estar valendo agora. */
    @Synchronized
    fun tick(nowMs: Long, targetKbps: Int, auto: Boolean, queueAgeMs: Long): Int {
        if (targetKbps != target || current == 0) {
            target = targetKbps
            current = targetKbps
            stableTicks = 0
        }
        if (!auto) {
            current = target
            stableTicks = 0
            return current
        }
        val floor = minOf(target, maxOf(target / 4, MIN_FLOOR_KBPS))
        val congested = queueAgeMs > MAX_QUEUE_MS || nowMs - lastDropMs < DROP_WINDOW_MS
        if (congested) {
            stableTicks = 0
            if (nowMs - lastReductionMs >= COOLDOWN_MS) {
                current = maxOf(floor, current * 8 / 10)
                lastReductionMs = nowMs
            }
        } else if (++stableTicks >= STABLE_TICKS) {
            current = minOf(target, current * 105 / 100)
            stableTicks = 0
        }
        return current
    }

    companion object {
        const val MAX_QUEUE_MS = 150L
        const val DROP_WINDOW_MS = 2_000L
        const val COOLDOWN_MS = 3_000L
        const val STABLE_TICKS = 10
        const val MIN_FLOOR_KBPS = 1_500
    }
}

/** Gancho de teste (F6-T07): atraso artificial somado à fila medida. Armado só no build de debug. */
object AbrDebugHook {
    @Volatile private var delayMs = 0L
    @Volatile private var untilMs = 0L

    fun arm(delay: Long, untilElapsedMs: Long) {
        delayMs = delay
        untilMs = untilElapsedMs
    }

    fun extraDelayMs(nowMs: Long): Long = if (nowMs < untilMs) delayMs else 0L
}