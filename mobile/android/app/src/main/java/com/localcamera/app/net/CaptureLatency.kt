package com.localcamera.app.net

/** Clock-domain marks for one encoded frame, measured through socket write. */
data class FrameLatencyObservation(
    val surfacePtsUs: Long,
    val codecOutputPtsUs: Long,
    val enqueuedAtNs: Long,
    val socketWriteStartedAtNs: Long,
    val socketWriteCompletedAtNs: Long,
)

data class CaptureLatencySample(
    val surfaceToCodecMs: Double,
    val codecToQueueMs: Double,
    val queueToSocketMs: Double,
    val socketWriteMs: Double,
    val totalMs: Double,
)

data class LatencyPercentiles(val p50Ms: Double, val p95Ms: Double)

data class CaptureLatencySummary(
    val sampleCount: Int,
    val surfaceToCodec: LatencyPercentiles,
    val codecToQueue: LatencyPercentiles,
    val queueToSocket: LatencyPercentiles,
    val socketWrite: LatencyPercentiles,
    val total: LatencyPercentiles,
)

/** Pure calculations shared by JVM tests and the on-device diagnostic harness. */
object CaptureLatency {
    /** Returns null if the source and monotonic clocks do not correlate. */
    fun sample(observation: FrameLatencyObservation): CaptureLatencySample? {
        val surfaceNs = observation.surfacePtsUs * NS_PER_US
        val codecNs = observation.codecOutputPtsUs * NS_PER_US
        val stages = longArrayOf(
            codecNs - surfaceNs,
            observation.enqueuedAtNs - codecNs,
            observation.socketWriteStartedAtNs - observation.enqueuedAtNs,
            observation.socketWriteCompletedAtNs - observation.socketWriteStartedAtNs,
            observation.socketWriteCompletedAtNs - surfaceNs,
        )
        if (stages.any { it < 0 }) return null
        return CaptureLatencySample(
            surfaceToCodecMs = stages[0] / NS_PER_MS,
            codecToQueueMs = stages[1] / NS_PER_MS,
            queueToSocketMs = (observation.socketWriteCompletedAtNs - observation.enqueuedAtNs) / NS_PER_MS,
            socketWriteMs = stages[3] / NS_PER_MS,
            totalMs = stages[4] / NS_PER_MS,
        )
    }

    fun summarize(samples: Collection<CaptureLatencySample>): CaptureLatencySummary? {
        if (samples.isEmpty()) return null
        return CaptureLatencySummary(
            sampleCount = samples.size,
            surfaceToCodec = percentiles(samples) { it.surfaceToCodecMs },
            codecToQueue = percentiles(samples) { it.codecToQueueMs },
            queueToSocket = percentiles(samples) { it.queueToSocketMs },
            socketWrite = percentiles(samples) { it.socketWriteMs },
            total = percentiles(samples) { it.totalMs },
        )
    }

    private fun percentiles(
        samples: Collection<CaptureLatencySample>,
        value: (CaptureLatencySample) -> Double,
    ): LatencyPercentiles {
        val sorted = samples.map(value).sorted()
        return LatencyPercentiles(
            p50Ms = sorted[nearestRank(sorted.size, 50)],
            p95Ms = sorted[nearestRank(sorted.size, 95)],
        )
    }

    /** Nearest-rank percentile, returned as a zero-based index. */
    private fun nearestRank(size: Int, percentile: Int): Int =
        ((size * percentile + 99) / 100 - 1).coerceAtLeast(0)

    private const val NS_PER_US = 1_000L
    private const val NS_PER_MS = 1_000_000.0
}
