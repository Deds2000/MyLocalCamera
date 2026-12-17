package com.localcamera.app.camera

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.os.Handler
import android.os.Looper
import android.util.Range
import android.util.Size
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.core.Camera
import androidx.camera.core.CameraInfo
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.SurfaceOrientedMeteringPointFactory
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/** F10-T01 (debug-only): perguntas 2, 4-7 via CameraX 1.6.2 (bind 1080p30, fps, AE lock, foco, zoom, lente fisica). */
@SuppressLint("NewApi")
@androidx.annotation.OptIn(markerClass = [ExperimentalCamera2Interop::class])
object CameraSpikeBind {
    private val main = Handler(Looper.getMainLooper())
    private val exec = Executors.newSingleThreadExecutor()

    private fun <T> onMain(block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val ref = AtomicReference<Result<T>>()
        val l = CountDownLatch(1)
        main.post { ref.set(runCatching(block)); l.countDown() }
        if (!l.await(15, TimeUnit.SECONDS)) error("main-timeout")
        return ref.get().getOrThrow()
    }

    private class Owner : LifecycleOwner {
        val reg = LifecycleRegistry(this)
        override val lifecycle: Lifecycle get() = reg
    }

    /** Ultimos resultados observados (qualquer thread). */
    private class Obs : CameraCaptureSession.CaptureCallback() {
        val results = AtomicInteger()
        @Volatile var ae: Int? = null
        @Volatile var af: Int? = null
        @Volatile var aeLock: Boolean? = null
        @Volatile var afMode: Int? = null
        @Volatile var focusDist: Float? = null
        @Volatile var fps: Range<Int>? = null
        override fun onCaptureCompleted(s: CameraCaptureSession, r: android.hardware.camera2.CaptureRequest, t: TotalCaptureResult) {
            results.incrementAndGet()
            ae = t.get(CaptureResult.CONTROL_AE_STATE); af = t.get(CaptureResult.CONTROL_AF_STATE)
            aeLock = t.get(CaptureResult.CONTROL_AE_LOCK); afMode = t.get(CaptureResult.CONTROL_AF_MODE)
            focusDist = t.get(CaptureResult.LENS_FOCUS_DISTANCE); fps = r.get(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE)
        }
    }

    private class Bound(val camera: Camera, val obs: Obs, val frames: AtomicInteger, val size: AtomicReference<Size?>)

    private fun idOf(i: CameraInfo) = Camera2CameraInfo.from(i).cameraId

    private fun bind(p: ProcessCameraProvider, owner: Owner, sel: CameraSelector, physical: String?): Bound {
        val obs = Obs(); val frames = AtomicInteger(); val size = AtomicReference<Size?>()
        val b = ImageAnalysis.Builder()
            .setResolutionSelector(ResolutionSelector.Builder()
                .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
                .setResolutionStrategy(ResolutionStrategy(Size(1920, 1080), ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                .build())
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
        val ex = Camera2Interop.Extender(b)
        ex.setCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(30, 30))
        ex.setSessionCaptureCallback(obs)
        if (physical != null) ex.setPhysicalCameraId(physical)
        val an = b.build()
        an.setAnalyzer(exec) { img -> frames.incrementAndGet(); size.set(Size(img.width, img.height)); img.close() }
        val cam = onMain { owner.reg.currentState = Lifecycle.State.STARTED; p.bindToLifecycle(owner, sel, an) }
        return Bound(cam, obs, frames, size)
    }

    private fun unbind(p: ProcessCameraProvider, owner: Owner) = onMain {
        p.unbindAll(); owner.reg.currentState = Lifecycle.State.CREATED
    }

    private fun selFor(id: String) = CameraSelector.Builder()
        .addCameraFilter { infos -> infos.filter { idOf(it) == id } }.build()

    private fun measure(b: Bound, seconds: Int, o: JSONObject) {
        Thread.sleep(1000)
        val f0 = b.frames.get(); val r0 = b.obs.results.get()
        Thread.sleep(seconds * 1000L)
        val f = b.frames.get() - f0; val r = b.obs.results.get() - r0
        o.put("analysisFps", Math.round(f * 10.0 / seconds) / 10.0).put("resultFps", Math.round(r * 10.0 / seconds) / 10.0)
            .put("size", b.size.get()?.toString() ?: JSONObject.NULL).put("reqFps", b.obs.fps?.toString() ?: JSONObject.NULL)
    }

    /** Roda tudo; retorna ids visiveis ao CameraX. */
    fun run(ctx: Context, chars: Map<String, Pair<Int?, Set<String>>>): Set<String> {
        val p = ProcessCameraProvider.getInstance(ctx).get(10, TimeUnit.SECONDS)
        val owner = onMain { Owner() }
        val infos = onMain { p.availableCameraInfos.toList() }
        val visible = linkedSetOf<String>()
        val arr = JSONArray()
        for (i in infos) {
            val id = idOf(i); visible += id
            val z = onMain { i.zoomState.value }
            arr.put(JSONObject().put("id", id).put("facing", i.lensFacing).put("sensorRot", i.sensorRotationDegrees)
                .put("hasFlash", i.hasFlashUnit()).put("zoom", if (z == null) JSONObject.NULL else Spike.arr(z.minZoomRatio.toDouble(), z.maxZoomRatio.toDouble())))
        }
        val defBack = runCatching { onMain { p.availableCameraInfos.first { it.lensFacing == CameraSelector.LENS_FACING_BACK } } }.getOrNull()
        Spike.emit(JSONObject().put("t", "cameraXInfos").put("infos", arr)
            .put("defaultBackId", defBack?.let { idOf(it) } ?: JSONObject.NULL))
        for (id in visible) {
            try { controlTests(p, owner, id) } catch (e: Throwable) {
                Spike.emit(JSONObject().put("t", "bind").put("id", id).put("ok", false).put("err", err(e)))
            } finally { runCatching { unbind(p, owner) }; Thread.sleep(700) }
        }
        // Lentes fisicas da camera logica principal traseira via Camera2Interop.setPhysicalCameraId.
        val logical = defBack?.let { idOf(it) }
        for (phys in chars[logical]?.second.orEmpty()) {
            val o = JSONObject().put("t", "bindPhys").put("id", logical).put("phys", phys)
            try {
                val b = bind(p, owner, selFor(logical!!), phys)
                measure(b, 4, o); o.put("ok", true)
            } catch (e: Throwable) { o.put("ok", false).put("err", err(e)) }
            finally { runCatching { unbind(p, owner) }; Spike.emit(o); Thread.sleep(700) }
        }
        onMain { p.unbindAll() }
        return visible
    }

    private fun err(e: Throwable) = e.javaClass.simpleName + ":" + (e.message ?: "").take(100)

    private fun controlTests(p: ProcessCameraProvider, owner: Owner, id: String) {
        val o = JSONObject().put("t", "bind").put("id", id)
        val b = bind(p, owner, selFor(id), null)
        val cam = b.camera; val obs = b.obs
        val states = JSONArray()
        cam.cameraInfo.cameraState.let { ls -> onMain { ls.observeForever { s -> states.put(s.type.name + (s.error?.let { ":" + it.code } ?: "")) } } }
        measure(b, 4, o)
        o.put("camState", states)
        o.put("ok", obs.results.get() > 0)
        val c2 = Camera2CameraControl.from(cam.cameraControl)
        // Zoom
        val z = onMain { cam.cameraInfo.zoomState.value }
        val zj = JSONObject().put("range", if (z == null) JSONObject.NULL else Spike.arr(z.minZoomRatio.toDouble(), z.maxZoomRatio.toDouble()))
        if (z != null) {
            fun tryZoom(r: Float, tag: String) {
                try {
                    cam.cameraControl.setZoomRatio(r).get(4, TimeUnit.SECONDS); Thread.sleep(500)
                    zj.put(tag, onMain { cam.cameraInfo.zoomState.value?.zoomRatio?.toDouble() })
                } catch (e: Throwable) { zj.put(tag, "ERR " + err(e)) }
            }
            tryZoom(z.minZoomRatio, "setMin"); tryZoom(if (z.maxZoomRatio >= 3f) 3f else z.maxZoomRatio, "setTarget"); tryZoom(1f, "setBack1")
        }
        o.put("zoom", zj)
        // AE lock em runtime
        val ae = JSONObject().put("before", obs.ae)
        try {
            c2.addCaptureRequestOptions(CaptureRequestOptions.Builder().setCaptureRequestOption(CaptureRequest.CONTROL_AE_LOCK, true).build()).get(4, TimeUnit.SECONDS)
            Thread.sleep(1500); ae.put("locked", obs.ae).put("lockFlag", obs.aeLock)
            c2.addCaptureRequestOptions(CaptureRequestOptions.Builder().setCaptureRequestOption(CaptureRequest.CONTROL_AE_LOCK, false).build()).get(4, TimeUnit.SECONDS)
            Thread.sleep(1500); ae.put("unlocked", obs.ae).put("lockFlag", obs.aeLock)
        } catch (e: Throwable) { ae.put("err", err(e)) }
        o.put("aeLock", ae)
        // Foco por toque (centro), sem auto-cancel
        val af = JSONObject()
        try {
            val pt = SurfaceOrientedMeteringPointFactory(1f, 1f).createPoint(0.5f, 0.5f)
            val act = FocusMeteringAction.Builder(pt, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE).disableAutoCancel().build()
            af.put("supported", cam.cameraInfo.isFocusMeteringSupported(act)).put("afBefore", obs.af)
            val res = cam.cameraControl.startFocusAndMetering(act).get(6, TimeUnit.SECONDS)
            af.put("success", res.isFocusSuccessful)
            val seq = JSONArray(); repeat(8) { Thread.sleep(250); seq.put(obs.af) }
            af.put("afSeq2s", seq).put("afMode", obs.afMode)
            cam.cameraControl.cancelFocusAndMetering().get(4, TimeUnit.SECONDS); Thread.sleep(1000)
            af.put("afAfterCancel", obs.af).put("afModeAfterCancel", obs.afMode)
        } catch (e: Throwable) { af.put("err", err(e)) }
        o.put("tapFocus", af)
        // AF OFF + distancia focal manual
        val mf = JSONObject()
        try {
            val maxD = chars0(id)
            c2.addCaptureRequestOptions(CaptureRequestOptions.Builder()
                .setCaptureRequestOption(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_OFF)
                .setCaptureRequestOption(CaptureRequest.LENS_FOCUS_DISTANCE, maxD / 2f).build()).get(4, TimeUnit.SECONDS)
            Thread.sleep(1200)
            mf.put("requested", (maxD / 2f).toDouble()).put("reported", obs.focusDist?.toDouble()).put("afMode", obs.afMode).put("af", obs.af)
            c2.clearCaptureRequestOptions().get(4, TimeUnit.SECONDS)
        } catch (e: Throwable) { mf.put("err", err(e)) }
        o.put("manualFocus", mf)
        Spike.emit(o)
    }

    private var ctxForChars: Context? = null
    private fun chars0(id: String): Float {
        val cm = appCtx.getSystemService(Context.CAMERA_SERVICE) as android.hardware.camera2.CameraManager
        return cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
    }
    private val appCtx: Context get() = ctxForChars!!
    fun setContext(c: Context) { ctxForChars = c }
}
