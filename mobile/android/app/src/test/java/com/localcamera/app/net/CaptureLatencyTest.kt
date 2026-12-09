package com.localcamera.app.net

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotNull
import org.junit.Test

class CaptureLatencyTest {
    @Test
    fun ut_captureToSocketStagesUseCorrelatedMonotonicTimestamps() {
        val sample = CaptureLatency.sample(
            FrameLatencyObservation(
                surfacePtsUs = 1_000_000,
                codecOutputPtsUs = 1_010_000,
                enqueuedAtNs = 1_020_000_000,
                socketWriteStartedAtNs = 1_025_000_000,
                socketWriteCompletedAtNs = 1_027_000_000,
            ),
        )

        assertNotNull(sample)
        assertEquals(10.0, sample!!.surfaceToCodecMs, 0.001)
        assertEquals(10.0, sample.codecToQueueMs, 0.001)
        assertEquals(7.0, sample.queueToSocketMs, 0.001)
        assertEquals(2.0, sample.socketWriteMs, 0.001)
        assertEquals(27.0, sample.totalMs, 0.001)
    }

    @Test
    fun ut_unrelatedClockDomainsAreRejected() {
        val sample = CaptureLatency.sample(
            FrameLatencyObservation(
                surfacePtsUs = 2_000_000,
                codecOutputPtsUs = 1_000_000,
                enqueuedAtNs = 1_010_000_000,
                socketWriteStartedAtNs = 1_011_000_000,
                socketWriteCompletedAtNs = 1_012_000_000,
            ),
        )

        assertNull("negative capture-to-codec delta is not measurable", sample)
    }

    @Test
    fun ut_summaryUsesNearestRankP50AndP95() {
        val samples = (1..100).map { value ->
            CaptureLatencySample(
                surfaceToCodecMs = value.toDouble(),
                codecToQueueMs = value.toDouble() * 2,
                queueToSocketMs = value.toDouble() * 3,
                socketWriteMs = value.toDouble() * 4,
                totalMs = value.toDouble() * 5,
            )
        }

        val summary = CaptureLatency.summarize(samples)!!
        assertEquals(100, summary.sampleCount)
        assertEquals(50.0, summary.surfaceToCodec.p50Ms, 0.001)
        assertEquals(95.0, summary.surfaceToCodec.p95Ms, 0.001)
        assertEquals(190.0, summary.codecToQueue.p95Ms, 0.001)
        assertEquals(475.0, summary.total.p95Ms, 0.001)
    }
}
