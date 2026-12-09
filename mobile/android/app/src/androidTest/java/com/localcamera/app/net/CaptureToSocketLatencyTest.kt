package com.localcamera.app.net

import android.Manifest
import android.util.Log
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import com.localcamera.app.camera.CameraConfig
import com.localcamera.app.camera.CameraEvent
import com.localcamera.app.camera.CameraXBackend
import com.localcamera.app.camera.Facing
import com.localcamera.app.encoder.EncoderConfig
import com.localcamera.app.encoder.VideoEncoder
import com.localcamera.app.protocol.Frame
import com.localcamera.app.protocol.MessageType
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Collections
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** On-device CameraX → MediaCodec → SendQueue → socket measurement (F2-FIX-02). */
@RunWith(AndroidJUnit4::class)
class CaptureToSocketLatencyTest {
    @get:Rule
    val grantCameraPermission = GrantPermissionRule.grant(Manifest.permission.CAMERA)

    @Test
    fun three_comparable_runs_report_capture_to_socket_percentiles() {
        val reports = (1..RUNS).map(::measureRun)
        reports.forEach { report ->
            assertTrue("run ${report.run}: no encoded output", report.outputFrames > 0)
            assertTrue("run ${report.run}: socket received no bytes", report.bytesReceived > 0)
            Log.i(
                TAG,
                "run=${report.run} elapsedMs=${report.elapsedMs} frames=${report.outputFrames} " +
                    "queueDropped=${report.queueDropped} bytes=${report.bytesReceived} " +
                    "missingSurfacePts=${report.missingSurfacePts} " +
                    "reorderedSurfacePts=${report.reorderedSurfacePts} " +
                    "bFramesDisabled=${report.bFramesDisabled} invalidClock=${report.invalidClock} " +
                    "samples=${report.summary?.sampleCount ?: 0} " +
                    "p50p95Ms(surfaceToCodec=${report.summary?.surfaceToCodec?.format() ?: "n/a"}," +
                    "codecToQueue=${report.summary?.codecToQueue?.format() ?: "n/a"}," +
                    "queueToSocket=${report.summary?.queueToSocket?.format() ?: "n/a"}," +
                    "socketWrite=${report.summary?.socketWrite?.format() ?: "n/a"}," +
                    "total=${report.summary?.total?.format() ?: "n/a"})",
            )
            val totalP95 = report.summary?.total?.p95Ms
            if (totalP95 != null && totalP95 > MAX_P95_MS) {
                Log.w(TAG, "run=${report.run} total p95=${formatMs(totalP95)}ms exceeds 80ms; limit unchanged")
            }
        }
        assertTrue(
            "cada execução precisa de pelo menos 100 amostras correlacionadas: " +
                reports.joinToString { "run${it.run}=${it.summary?.sampleCount ?: 0}" },
            reports.all { (it.summary?.sampleCount ?: 0) >= MIN_SAMPLES },
        )
        assertTrue(
            "clock de captura não correlacionado: " + reports.joinToString { "run${it.run}=${it.invalidClock}" },
            reports.all { it.invalidClock == 0L },
        )
    }

    private fun measureRun(run: Int): RunReport {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext.applicationContext
        val owner = TestLifecycleOwner()
        val events = Collections.synchronizedList(mutableListOf<CameraEvent>())
        val started = CountDownLatch(1)
        val frames = AtomicLong()
        val missingSurfacePts = AtomicLong()
        val reorderedSurfacePts = AtomicLong()
        val invalidClock = AtomicLong()
        val bytesReceived = AtomicLong()
        val lastSurfacePtsUs = AtomicLong(Long.MIN_VALUE)
        val samples = Collections.synchronizedList(mutableListOf<CaptureLatencySample>())
        val serverSocket = ServerSocket().apply {
            reuseAddress = true
            bind(InetSocketAddress(InetAddress.getByName(LOOPBACK), 0), 1)
        }
        var socket: Socket? = null
        var encoder: VideoEncoder? = null
        var camera: CameraXBackend? = null
        var queue: SendQueue? = null
        var ownerStarted = false
        var collector: Thread? = null
        var writer: Thread? = null
        val reader = Thread({
            try {
                serverSocket.accept().use { peer ->
                    val buffer = ByteArray(SOCKET_BUFFER_BYTES)
                    while (true) {
                        val count = peer.getInputStream().read(buffer)
                        if (count < 0) break
                        bytesReceived.addAndGet(count.toLong())
                    }
                }
            } catch (_: IOException) {
                // Teardown closes the loopback socket after the queue drains.
            }
        }, "lc-latency-reader-$run").apply {
            isDaemon = true
            start()
        }

        var outputFrames = 0L
        var elapsedMs = 0L
        var queueDropped = 0
        var bFramesDisabled = false
        try {
            val clientSocket = Socket().apply {
                tcpNoDelay = true
                connect(InetSocketAddress(LOOPBACK, serverSocket.localPort), SOCKET_CONNECT_TIMEOUT_MS)
            }
            socket = clientSocket
            val sendQueue = SendQueue()
            queue = sendQueue
            sendQueue.onFrameWritten = { observation ->
                val sample = CaptureLatency.sample(observation)
                if (sample == null) invalidClock.incrementAndGet() else samples.add(sample)
            }
            writer = Thread({ sendQueue.run(clientSocket.getOutputStream()) }, "lc-latency-writer-$run").apply {
                isDaemon = true
                start()
            }

            instrumentation.runOnMainSync {
                owner.start()
                ownerStarted = true
            }
            val enc = VideoEncoder().also {
                it.configure(EncoderConfig(width = WIDTH, height = HEIGHT, fps = FPS))
            }
            encoder = enc
            bFramesDisabled = enc.bFramesDisabled
            collector = Thread({
                runBlocking {
                    enc.output.collect { encoded ->
                        frames.incrementAndGet()
                        val sourcePtsUs = encoded.sourcePtsUs
                        if (sourcePtsUs == null) {
                            missingSurfacePts.incrementAndGet()
                        } else {
                            val previousPtsUs = lastSurfacePtsUs.getAndSet(sourcePtsUs)
                            if (previousPtsUs != Long.MIN_VALUE && sourcePtsUs < previousPtsUs) {
                                reorderedSurfacePts.incrementAndGet()
                            }
                        }
                        sendQueue.enqueue(
                            Lane.VIDEO,
                            Frame(
                                MessageType.VIDEO.code,
                                encoded.flags,
                                VIDEO_STREAM,
                                encoded.ptsUs,
                                encoded.annexb,
                            ),
                            surfacePtsUs = sourcePtsUs,
                        )
                    }
                }
            }, "lc-latency-collector-$run").apply { start() }

            val backend = CameraXBackend(context, owner)
            camera = backend
            backend.onEvent { event ->
                events.add(event)
                if (event == CameraEvent.Started) started.countDown()
            }
            instrumentation.runOnMainSync {
                backend.start(CameraConfig(Facing.BACK, WIDTH, HEIGHT, FPS), enc.inputSurface)
            }
            enc.start()
            check(started.await(START_TIMEOUT_S, TimeUnit.SECONDS)) {
                "CameraX não iniciou na execução $run em ${START_TIMEOUT_S}s"
            }

            val startNs = System.nanoTime()
            Thread.sleep(MEASURE_MS)
            elapsedMs = (System.nanoTime() - startNs) / NS_PER_MS
            outputFrames = frames.get()
            val cameraErrors = events.filterIsInstance<CameraEvent.Error>()
            check(cameraErrors.isEmpty()) { "CameraX reportou erro na execução $run: ${cameraErrors.map { it.code }}" }
        } finally {
            instrumentation.runOnMainSync {
                try {
                    camera?.stop()
                } finally {
                    if (ownerStarted) owner.finish()
                }
            }
            encoder?.stop()
            collector?.join(COLLECTOR_JOIN_MS)
            collector?.let { thread -> if (thread.isAlive) thread.interrupt() }
            queue?.stop()
            writer?.join(WRITER_JOIN_MS)
            socket?.close()
            serverSocket.close()
            reader.join(READER_JOIN_MS)
            queueDropped = queue?.dropped ?: 0
        }
        return RunReport(
            run = run,
            elapsedMs = elapsedMs,
            outputFrames = outputFrames,
            queueDropped = queueDropped,
            bytesReceived = bytesReceived.get(),
            missingSurfacePts = missingSurfacePts.get(),
            reorderedSurfacePts = reorderedSurfacePts.get(),
            invalidClock = invalidClock.get(),
            bFramesDisabled = bFramesDisabled,
            summary = CaptureLatency.summarize(samples),
        )
    }

    private data class RunReport(
        val run: Int,
        val elapsedMs: Long,
        val outputFrames: Long,
        val queueDropped: Int,
        val bytesReceived: Long,
        val missingSurfacePts: Long,
        val reorderedSurfacePts: Long,
        val invalidClock: Long,
        val bFramesDisabled: Boolean,
        val summary: CaptureLatencySummary?,
    )

    private class TestLifecycleOwner : LifecycleOwner {
        private val registry = LifecycleRegistry(this)
        override val lifecycle: Lifecycle get() = registry
        fun start() { registry.currentState = Lifecycle.State.RESUMED }
        fun finish() { registry.currentState = Lifecycle.State.DESTROYED }
    }

    private companion object {
        const val TAG = "CaptureToSocketLatency"
        const val LOOPBACK = "127.0.0.1"
        const val WIDTH = 1920
        const val HEIGHT = 1080
        const val FPS = 30
        const val VIDEO_STREAM = 1
        const val RUNS = 3
        const val MIN_SAMPLES = 100
        const val MAX_P95_MS = 80.0
        const val MEASURE_MS = 10_000L
        const val START_TIMEOUT_S = 20L
        const val SOCKET_CONNECT_TIMEOUT_MS = 5_000
        const val SOCKET_BUFFER_BYTES = 64 * 1024
        const val COLLECTOR_JOIN_MS = 5_000L
        const val WRITER_JOIN_MS = 5_000L
        const val READER_JOIN_MS = 5_000L
        const val NS_PER_MS = 1_000_000L

        fun LatencyPercentiles.format(): String =
            "${formatMs(p50Ms)}/${formatMs(p95Ms)}"

        fun formatMs(value: Double): String = String.format(Locale.US, "%.2f", value)
    }
}
