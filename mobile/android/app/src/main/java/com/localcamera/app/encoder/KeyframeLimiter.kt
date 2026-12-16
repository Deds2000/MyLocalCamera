package com.localcamera.app.encoder

/** Deixa passar no máximo um keyframe forçado a cada [minIntervalMs] (F6-T08). */
class KeyframeLimiter(
    private val clockMs: () -> Long,
    private val minIntervalMs: Long = 1_000,
) {
    private var lastMs: Long? = null

    @Synchronized
    fun tryAcquire(): Boolean {
        val now = clockMs()
        val last = lastMs
        if (last != null && now - last < minIntervalMs) return false
        lastMs = now
        return true
    }
}