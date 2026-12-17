package com.localcamera.app.camera

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Range
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** F10-T01 (debug-only): abre um id direto via Camera2 (para ids que o CameraX nao expoe), 1080p YUV a [30,30], ~4 s. */
@SuppressLint("MissingPermission", "NewApi")
object CameraSpikeCamera2 {
    fun probe(ctx: Context, id: String, seconds: Int = 4) {
        val o = JSONObject().put("t", "camera2Open").put("id", id)
        val cm = ctx.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val ht = HandlerThread("lc-spike-c2").also { it.start() }
        val h = Handler(ht.looper)
        var dev: CameraDevice? = null
        var reader: ImageReader? = null
        var session: CameraCaptureSession? = null
        try {
            val chars = cm.getCameraCharacteristics(id)
            val sizes = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?.getOutputSizes(ImageFormat.YUV_420_888)
            o.put("has1080p", sizes?.any { it.width == 1920 && it.height == 1080 } ?: false)
            val opened = CountDownLatch(1)
            var openErr: String? = null
            cm.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(d: CameraDevice) { dev = d; opened.countDown() }
                override fun onDisconnected(d: CameraDevice) { d.close(); openErr = "disconnected"; opened.countDown() }
                override fun onError(d: CameraDevice, e: Int) { d.close(); openErr = "error$e"; opened.countDown() }
            }, h)
            if (!opened.await(6, TimeUnit.SECONDS)) openErr = "open-timeout"
            val d = dev
            if (d == null) { Spike.emit(o.put("ok", false).put("err", openErr ?: "no-device")); return }
            val frames = AtomicInteger()
            val r = ImageReader.newInstance(1920, 1080, ImageFormat.YUV_420_888, 3).also { reader = it }
            r.setOnImageAvailableListener({ ir -> ir.acquireLatestImage()?.close(); frames.incrementAndGet() }, h)
            val ready = CountDownLatch(1)
            var cfgErr: String? = null
            d.createCaptureSession(listOf(r.surface), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) { session = s; ready.countDown() }
                override fun onConfigureFailed(s: CameraCaptureSession) { cfgErr = "configure-failed"; ready.countDown() }
            }, h)
            ready.await(6, TimeUnit.SECONDS)
            val s = session
            if (s == null) { Spike.emit(o.put("ok", false).put("err", cfgErr ?: "session-timeout")); return }
            val req = d.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(r.surface)
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(30, 30))
            }.build()
            s.setRepeatingRequest(req, null, h)
            Thread.sleep(1000)
            val f0 = frames.get()
            Thread.sleep(seconds * 1000L)
            val n = frames.get() - f0
            Spike.emit(o.put("ok", true).put("frames", n).put("fps", Math.round(n * 10.0 / seconds) / 10.0))
        } catch (e: Throwable) {
            Spike.emit(o.put("ok", false).put("err", e.javaClass.simpleName + ":" + (e.message ?: "").take(80)))
        } finally {
            try { session?.close() } catch (_: Throwable) {}
            try { dev?.close() } catch (_: Throwable) {}
            try { reader?.close() } catch (_: Throwable) {}
            ht.quitSafely()
        }
    }
}
