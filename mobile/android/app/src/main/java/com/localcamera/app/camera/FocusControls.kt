package com.localcamera.app.camera

import android.util.Log
import androidx.camera.core.Camera
import androidx.camera.core.CameraControl
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.FocusMeteringResult
import androidx.camera.core.MeteringPoint
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceOrientedMeteringPointFactory
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.CancellationException
import java.util.concurrent.Executor

/**
 * Foco por toque, trava e automático (F10-T08) na câmera já vinculada, sem religar.
 * `tap` = `startFocusAndMetering(AF|AE, disableAutoCancel)` (AF_STATE FOCUSED_LOCKED retido, spike T01);
 * `locked` = foco retido: se já há um `tap` retido só confirma; senão mede AF no centro, sem AE;
 * `auto` = um único `cancelFocusAndMetering()` (volta ao AF contínuo). Tudo roda no [executor] (main).
 *
 * O ponto vem no quadro codificado, que é o buffer do `Preview` na orientação do sensor (a rotação
 * vai só como metadado), o mesmo sistema de `SurfaceOrientedMeteringPointFactory(1f, 1f, preview)`.
 * Pedido substituído por outro mais novo (`OperationCanceledException`) não é reportado.
 */
internal class FocusControls(
    private val executor: Executor,
    private val onResult: (ControlsResult) -> Unit,
) {
    @Volatile private var camera: Camera? = null
    private var preview: Preview? = null
    private var held = false // só no executor: há AF retido (tap/locked) que o cancel desfaz

    /** Nova câmera vinculada: o foco nasce automático (D8). */
    fun bind(cam: Camera, pv: Preview?) {
        camera = cam
        preview = pv
        held = false
    }

    fun unbind() {
        camera = null
        preview = null
        held = false
    }

    fun apply(req: FocusRequest) {
        executor.execute { applyNow(req) }
    }

    private fun applyNow(req: FocusRequest) {
        val cam = camera ?: return
        when (req) {
            is FocusRequest.Tap -> start(cam, req.x, req.y, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE, KEY_TAP) {
                FocusOutcome("tap", req.x, req.y)
            }
            FocusRequest.Lock ->
                if (held) report(FocusOutcome("locked"))
                else start(cam, 0.5, 0.5, FocusMeteringAction.FLAG_AF, KEY_MODE) { FocusOutcome("locked") }
            FocusRequest.Auto -> {
                if (held) cancel(cam)
                report(FocusOutcome("auto"))
            }
        }
    }

    private fun start(cam: Camera, x: Double, y: Double, flags: Int, key: String, ok: () -> FocusOutcome) {
        val action = try {
            FocusMeteringAction.Builder(point(x, y), flags).disableAutoCancel().build()
        } catch (t: Throwable) {
            Log.w(TAG, "ponto inválido: ${t.javaClass.simpleName}")
            return failed(key)
        }
        if (!runCatching { cam.cameraInfo.isFocusMeteringSupported(action) }.getOrDefault(false)) return failed(key)
        val f: ListenableFuture<FocusMeteringResult> = try {
            cam.cameraControl.startFocusAndMetering(action)
        } catch (t: Throwable) {
            Log.w(TAG, "startFocusAndMetering falhou: ${t.javaClass.simpleName}")
            return failed(key)
        }
        f.addListener({
            try {
                if (camera !== cam) return@addListener // câmera religada no meio: resultado obsoleto
                if (f.get().isFocusSuccessful) {
                    held = true
                    report(ok())
                } else {
                    // AF não achou foco: uma única devolução ao contínuo e STATE volta a auto.
                    cancel(cam)
                    report(FocusOutcome("auto"), if (key == KEY_MODE) listOf(key) else emptyList())
                }
            } catch (t: Throwable) {
                val cause = t.cause ?: t
                if (t is CancellationException || cause is CameraControl.OperationCanceledException) return@addListener
                Log.w(TAG, "foco falhou: ${cause.javaClass.simpleName}")
                cancel(cam)
                failed(key)
            }
        }, executor)
    }

    /** Ponto no buffer do `Preview` (orientação do sensor); sem a Preview pronta, no quadro todo. */
    private fun point(x: Double, y: Double): MeteringPoint {
        val pv = preview
        val factory = runCatching { SurfaceOrientedMeteringPointFactory(1f, 1f, pv!!) }
            .getOrElse { SurfaceOrientedMeteringPointFactory(1f, 1f) }
        return factory.createPoint(x.toFloat().coerceIn(0f, 1f), y.toFloat().coerceIn(0f, 1f))
    }

    private fun cancel(cam: Camera) {
        held = false
        runCatching { cam.cameraControl.cancelFocusAndMetering() }
            .onFailure { Log.w(TAG, "cancelFocusAndMetering falhou: ${it.javaClass.simpleName}") }
    }

    private fun failed(key: String) = report(FocusOutcome("auto"), listOf(key))

    private fun report(o: FocusOutcome, failed: List<String> = emptyList()) {
        Log.i(TAG, "foco mode=${o.mode} x=${o.x} y=${o.y} failed=$failed")
        onResult(ControlsResult(focus = o, failed = failed))
    }

    companion object {
        const val TAG = "LcFocus"
        const val KEY_TAP = "controls.focus.tap"
        const val KEY_MODE = "controls.focus.mode"
    }
}
