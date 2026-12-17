package com.localcamera.app.camera

import android.hardware.camera2.CaptureRequest
import android.util.Log
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera
import androidx.camera.core.CameraControl
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.CancellationException
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicInteger

/**
 * Zoom, compensação de exposição e trava de AE na câmera já vinculada (F10-T06), sem religar:
 * `setZoomRatio`, `setExposureCompensationIndex` e `CONTROL_AE_LOCK` via `Camera2CameraControl`
 * (spike F10-T01). Tudo roda no [executor] (main) e nunca bloqueia: resultados por futuros.
 * Pedido substituído por outro mais novo (`OperationCanceledException`) não é falha nem é reportado.
 */
@androidx.annotation.OptIn(markerClass = [ExperimentalCamera2Interop::class])
internal class CameraControls(
    private val executor: Executor,
    private val onResult: (ControlsResult) -> Unit,
) {
    @Volatile private var camera: Camera? = null
    private var aeLocked = false // só no executor

    /** Nova câmera vinculada: o AE nasce destravado. */
    fun bind(cam: Camera) {
        camera = cam
        aeLocked = false
    }

    fun unbind() {
        camera = null
    }

    fun apply(zoomRatio: Float?, evIndex: Int?, aeLock: Boolean?) {
        if (zoomRatio == null && evIndex == null && aeLock == null) return
        executor.execute { applyNow(zoomRatio, evIndex, aeLock) }
    }

    private class Collector(val parts: Int) {
        val left = AtomicInteger(parts)
        @Volatile var zoom: Float? = null
        @Volatile var ev: Int? = null
        @Volatile var ae: Boolean? = null
        val failed = java.util.concurrent.CopyOnWriteArrayList<String>()
    }

    private fun applyNow(zoomRatio: Float?, evIndex: Int?, aeLock: Boolean?) {
        val cam = camera ?: return // inativo: ignora
        val parts = listOf(zoomRatio, evIndex, aeLock).count { it != null }
        val col = Collector(parts)
        fun done() { if (col.left.decrementAndGet() == 0) finish(col) }
        if (zoomRatio != null) {
            val f = runCatching { cam.cameraControl.setZoomRatio(zoomRatio) }
            if (f.isFailure) fail(col, KEY_ZOOM, cam, f.exceptionOrNull()!!, ::done)
            else watch(f.getOrThrow(), { col.zoom = clampedZoom(cam, zoomRatio) }, { cancelled ->
                if (!cancelled) { col.failed += KEY_ZOOM; col.zoom = currentZoom(cam) }
            }, ::done)
        }
        if (evIndex != null) {
            val f = runCatching { cam.cameraControl.setExposureCompensationIndex(evIndex) }
            if (f.isFailure) fail(col, KEY_EV, cam, f.exceptionOrNull()!!, ::done)
            else watch(f.getOrThrow(), { v -> col.ev = v ?: cam.cameraInfo.exposureState.exposureCompensationIndex }, { cancelled ->
                if (!cancelled) { col.failed += KEY_EV; col.ev = cam.cameraInfo.exposureState.exposureCompensationIndex }
            }, ::done)
        }
        if (aeLock != null) {
            val f = runCatching {
                Camera2CameraControl.from(cam.cameraControl).addCaptureRequestOptions(
                    CaptureRequestOptions.Builder().setCaptureRequestOption(CaptureRequest.CONTROL_AE_LOCK, aeLock).build(),
                )
            }
            if (f.isFailure) fail(col, KEY_AE, cam, f.exceptionOrNull()!!, ::done)
            else watch(f.getOrThrow(), { aeLocked = aeLock; col.ae = aeLock }, { cancelled ->
                if (!cancelled) { col.failed += KEY_AE; col.ae = aeLocked }
            }, ::done)
        }
    }

    private fun fail(col: Collector, key: String, cam: Camera, t: Throwable, done: () -> Unit) {
        Log.w(TAG, "$key falhou: ${t.javaClass.simpleName}")
        col.failed += key
        when (key) {
            KEY_ZOOM -> col.zoom = currentZoom(cam)
            KEY_EV -> col.ev = cam.cameraInfo.exposureState.exposureCompensationIndex
            else -> col.ae = aeLocked
        }
        done()
    }

    private fun <T> watch(
        f: ListenableFuture<T>,
        onOk: (T?) -> Unit,
        onFail: (cancelled: Boolean) -> Unit,
        done: () -> Unit,
    ) {
        f.addListener({
            try {
                onOk(f.get())
            } catch (t: Throwable) {
                val cause = t.cause ?: t
                onFail(t is CancellationException || cause is CameraControl.OperationCanceledException)
            }
            done()
        }, executor)
    }

    private fun finish(col: Collector) {
        val r = ControlsResult(col.zoom, col.ev, col.ae, col.failed.toList())
        if (r.zoomRatio == null && r.evIndex == null && r.aeLock == null && r.failed.isEmpty()) return
        Log.i(TAG, "aplicado zoomRatio=${r.zoomRatio} evIndex=${r.evIndex} aeLock=${r.aeLock} failed=${r.failed}")
        onResult(r)
    }

    private fun currentZoom(cam: Camera): Float? = cam.cameraInfo.zoomState.value?.zoomRatio

    private fun clampedZoom(cam: Camera, requested: Float): Float {
        val z = cam.cameraInfo.zoomState.value ?: return requested
        return requested.coerceIn(z.minZoomRatio, z.maxZoomRatio)
    }

    companion object {
        const val TAG = "LcControls"
        const val KEY_ZOOM = "controls.zoom"
        const val KEY_EV = "controls.ev"
        const val KEY_AE = "controls.aeLock"
    }
}
