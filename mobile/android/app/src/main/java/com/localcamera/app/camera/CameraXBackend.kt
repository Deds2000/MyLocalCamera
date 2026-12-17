package com.localcamera.app.camera

import android.content.Context
import android.hardware.camera2.CaptureRequest
import android.os.SystemClock
import android.util.Log
import android.util.Range
import android.util.Size
import android.view.Surface
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraState
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.core.UseCase
import androidx.camera.core.SurfaceRequest
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * [CameraBackend] via CameraX 1.6.2 (veredito S3 — modo single):
 * - `Preview` + `SurfaceProvider` alimentam a Surface do encoder (S3 T1:
 *   1080p30 estável, 29,7 fps, jitter <1 por 10 min);
 * - **obrigatório** (armadilha S3): `ResolutionSelector` 16:9 com alvo e
 *   fallback — o `setTargetResolution` depreciado caía em 1088×1088;
 * - fps via `Camera2Interop` (`CONTROL_AE_TARGET_FPS_RANGE` [fps, fps];
 *   S3: 30-30 estável; 60 não existe no aparelho e nunca é oferecido);
 * - `rotationHint` = orientação do sensor (`sensorRotationDegrees`) +
 *   rotação do aparelho (listener `ComponentCallbacks2` + `DisplayManager`);
 * - interrupção (outro app abre a câmera, chamada) → [CameraEvent.Error].
 *
 * Tipos CameraX ficam restritos ao pacote `camera/`: a API pública é
 * [CameraBackend]/[CameraConfig]/[CameraEvent]/[CameraEventCode].
 *
 * Chamadas públicas a partir da main thread (a `StreamingService` do
 * F2-T12); callbacks do CameraX chegam no [executor] (main por padrão).
 */
class CameraXBackend(
    private val context: Context,
    private val lifecycleOwner: LifecycleOwner,
    private val executor: Executor = ContextCompat.getMainExecutor(context),
    private val deviceRotationDeg: () -> Int = { currentDisplayRotation(context) },
) : CameraBackend {

    private val eventListeners = CopyOnWriteArrayList<(CameraEvent) -> Unit>()
    private val rotationListeners = CopyOnWriteArrayList<(Int) -> Unit>()
    private val controlsListeners = CopyOnWriteArrayList<(ControlsResult) -> Unit>()
    private val lensListeners = CopyOnWriteArrayList<(LensResult) -> Unit>()
    private val controls = CameraControls(executor) { r -> controlsListeners.forEach { it(r) } }
    private val focus = FocusControls(executor) { r -> controlsListeners.forEach { it(r) } }
    private val lock = Any()

    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var preview: Preview? = null
    // F7-T03: prévia do celular (ImageAnalysis no mesmo bind do Preview do encoder).
    private var analysis: ImageAnalysis? = null
    // Sem núcleo fixo: a thread nasce no 1º quadro e morre após 5 s ocioso (sem vazamento por sessão).
    private val analysisExecutor = ThreadPoolExecutor(
        0, 1, 5, TimeUnit.SECONDS, LinkedBlockingQueue(),
    ) { r -> Thread(r, "lc-preview").apply { isDaemon = true } }
    private var config: CameraConfig? = null
    private var outputSurface: Surface? = null
    private var sensorOrientationDeg: Int? = null
    private var running = false
    private var startedEmitted = false
    // Guarda contra o CLOSED inicial do LiveData `cameraState` (ver openCamera):
    // só é interrupção se a câmera já tiver passado por OPENING/OPEN.
    private var sawOpenState = false
    private var generation = 0
    // F10-T07: lente traseira em uso (start()/switchTo() sempre voltam à principal) e troca em curso.
    private var lens = LensKind.MAIN
    private var lensPending: LensPending? = null
    private val lensIds: Map<LensKind, String> by lazy {
        try {
            LensLocator.backLensIds(context.getSystemService(Context.CAMERA_SERVICE) as android.hardware.camera2.CameraManager)
        } catch (t: Throwable) {
            emptyMap()
        }
    }
    private class LensPending(val from: LensKind, val to: LensKind, val startMs: Long)
    private val rotationObserver = DeviceRotationObserver(context) {
        config?.facing?.let { emitHint(it) }
    }

    // ------------------------------ listeners ------------------------------

    override fun onEvent(listener: (CameraEvent) -> Unit) {
        eventListeners.add(listener)
    }

    override fun onRotationHint(listener: (Int) -> Unit) {
        rotationListeners.add(listener)
    }

    override fun onControlsResult(listener: (ControlsResult) -> Unit) {
        controlsListeners.add(listener)
    }

    override fun onLensResult(listener: (LensResult) -> Unit) {
        lensListeners.add(listener)
    }

    override fun switchLens(kind: LensKind) {
        executor.execute { switchLensNow(kind) } // bind do CameraX só na main
    }

    override fun applyControls(zoomRatio: Float?, evIndex: Int?, aeLock: Boolean?) {
        controls.apply(zoomRatio, evIndex, aeLock) // F10-T06: sem religar; ignora se inativa
    }

    override fun applyFocus(request: FocusRequest) {
        focus.apply(request) // F10-T08: sem religar; ignora se inativa
    }

    // ------------------------------ ciclo de vida ------------------------------

    override fun start(config: CameraConfig, outputSurface: Surface) {
        if (synchronized(lock) { running }) {
            Log.w(TAG, "start() ignorado: já está rodando")
            return
        }
        val gen = synchronized(lock) {
            generation++
            this.config = config
            this.outputSurface = outputSurface
            startedEmitted = false
            lens = LensKind.MAIN
            lensPending = null
            running = true
            generation
        }
        val fut = ProcessCameraProvider.getInstance(context)
        fut.addListener({
            if (gen != generation) return@addListener // stop() durante o await
            try {
                val p = fut.get()
                // `this.`: o parâmetro de start() sombreia a propriedade
                // (leitura sem this usaria o valor antigo após stop()).
                val cfg = synchronized(lock) { this.config } ?: return@addListener
                val surf = synchronized(lock) { this.outputSurface } ?: return@addListener
                openCamera(p, cfg, surf, gen)
            } catch (t: Throwable) {
                if (gen != generation) return@addListener
                Log.w(TAG, "start falhou: ${t.javaClass.simpleName}: ${t.message}")
                failStart(CameraEventCode.START_FAILED)
            }
        }, executor)
    }

    override fun stop() {
        val (cfg, pv) = synchronized(lock) {
            val c = config
            val p = preview
            generation++
            running = false
            startedEmitted = false
            lensPending = null
            config = null
            outputSurface = null
            camera = null
            c to p
        }
        controls.unbind(); focus.unbind()
        safeUnbind(pv)
        preview = null
        analysis = null
        rotationObserver.unregister()
        Log.i(TAG, "parado (facing=${cfg?.facing?.code})")
    }

    override fun switchTo(facing: Facing) {
        val (cfg, pv, p) = synchronized(lock) {
            val c = config
            val v = preview
            Triple(c, v, provider)
        }
        val current = cfg ?: return
        if (current.facing == facing) return
        val surface = synchronized(lock) { outputSurface } ?: return
        if (p == null) {
            Log.w(TAG, "switchTo ignorado: provider indisponível")
            return
        }
        // Fecha a câmera atual (o CLOSED antigo é ignorado via generation);
        // Started volta a emitir quando a nova câmera abrir.
        val nextConfig = current.copy(facing = facing)
        val nextGeneration = synchronized(lock) {
            startedEmitted = false
            generation++
            config = nextConfig
            lens = LensKind.MAIN
            lensPending = null
            generation
        }
        controls.unbind(); focus.unbind()
        safeUnbind(pv)
        preview = null
        analysis = null
        camera = null
        openCamera(p, nextConfig, surface, nextGeneration)
    }

    /** Libera os recursos da câmera vinculados ao lifecycle (onDestroy do serviço — F2-T12). */
    fun release() {
        stop()
        analysisExecutor.shutdown()
    }

    // ------------------------------ câmera ------------------------------

    private fun openCamera(
        provider: ProcessCameraProvider,
        cfg: CameraConfig,
        surface: Surface,
        gen: Int,
    ) {
        this.provider = provider
        val selector = selectorFor(cfg.facing)
        if (!provider.hasCamera(selector)) {
            if (revertLens(provider, cfg, surface)) return
            failStart(CameraEventCode.CAMERA_UNAVAILABLE)
            return
        }
        var pv = buildPreview(cfg, surface)
        var an: ImageAnalysis? = PreviewAnalysis.build(analysisExecutor)
        val cam = try {
            bindUseCases(provider, selector, pv, an)
        } catch (t: SecurityException) {
            failStart(CameraEventCode.PERMISSION_DENIED)
            return
        } catch (t: Throwable) {
            // F7-T03 (P7): a combinação com ImageAnalysis pode não ser aceita; refaz o
            // bind como antes da prévia — a transmissão segue, sem prévia.
            Log.w(TAG, "bind com prévia falhou (${t.javaClass.simpleName}); refazendo sem ela")
            PreviewHub.reportAvailability(false)
            an = null
            pv = buildPreview(cfg, surface)
            try {
                bindUseCases(provider, selector, pv, null)
            } catch (t2: SecurityException) {
                failStart(CameraEventCode.PERMISSION_DENIED)
                return
            } catch (t2: Throwable) {
                if (revertLens(provider, cfg, surface)) return
                failStart(CameraEventCode.START_FAILED)
                return
            }
        }
        if (an != null) PreviewHub.reportAvailability(true)
        camera = cam
        controls.bind(cam); focus.bind(cam, pv)
        preview = pv
        analysis = an
        sensorOrientationDeg = cam.cameraInfo.sensorRotationDegrees
        // `cameraState.observe` (API pública — `addCameraStateListener` é
        // @RestrictTo(LIBRARY_GROUP) e falha no lint). O LiveData entrega um
        // CLOSED inicial antes de abrir; a regra pura em CameraStateReducer
        // ignora esse estado e só reporta CLOSED após OPENING/OPEN.
        sawOpenState = false
        cam.cameraInfo.cameraState.observe(lifecycleOwner) { st -> onCameraState(gen, cfg.facing, st) }
        rotationObserver.register()
        emitHint(cfg.facing)
    }

    private fun bindUseCases(
        provider: ProcessCameraProvider,
        selector: CameraSelector,
        pv: Preview,
        an: ImageAnalysis?,
    ): Camera =
        if (an != null) provider.bindToLifecycle(lifecycleOwner, selector, pv, an)
        else provider.bindToLifecycle(lifecycleOwner, selector, pv)

    private fun buildPreview(cfg: CameraConfig, surface: Surface): Preview =
        buildPreview(cfg).also { it.setSurfaceProvider { request -> provideEncoderSurface(request, surface) } }

    /**
     * `Preview` com a resolução correta (armadilha S3): aspecto 16:9 com
     * fallback automático + alvo [CameraConfig.width]×[CameraConfig.height]
     * (regra closest higher-then-lower). Nunca `setTargetResolution`.
     */
    @androidx.annotation.OptIn(markerClass = [ExperimentalCamera2Interop::class])
    private fun buildPreview(cfg: CameraConfig): Preview {
        val selector = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(
                ResolutionStrategy(
                    Size(cfg.width, cfg.height),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                )
            )
            .build()
        val builder = Preview.Builder().setResolutionSelector(selector)
        Camera2Interop.Extender(builder)
            .setCaptureRequestOption(
                CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE,
                Range(cfg.fps, cfg.fps),
            )
        return builder.build()
    }

    private fun provideEncoderSurface(request: SurfaceRequest, surface: Surface) {
        val res = request.resolution
        val cfg = synchronized(lock) { config }
        if (cfg != null && (res.width != cfg.width || res.height != cfg.height)) {
            // A superfície do encoder tem de casar com o modo anunciado: o HAL
            // do Moto rejeitou 1080p quando o encoder esperava 720p (auditoria
            // 2026-11-03). Falha fechada — não anuncia modo que não será usado.
            Log.w(TAG, "negociação recusada: pedido ${res.width}x${res.height} != modo ${cfg.width}x${cfg.height}")
            request.willNotProvideSurface()
            emit(CameraEvent.Error(CameraEventCode.START_FAILED))
            return
        }
        val targetFps = synchronized(lock) { config?.fps?.toString() } ?: "desconhecido"
        Log.i(TAG, "superfície pedida ${res.width}x${res.height} fps-alvo=$targetFps")
        request.provideSurface(surface, executor) { result ->
            Log.i(TAG, "superfície do encoder em uso code=${result.resultCode}")
        }
        request.addRequestCancellationListener(executor) {
            Log.i(TAG, "pedido de superfície cancelado")
        }
    }

    private fun onCameraState(gen: Int, facing: Facing, state: CameraState) {
        if (gen != generation) return // estado de câmera anterior (troca/stop)
        val err = state.error
        val transition = CameraStateReducer.reduce(
            type = state.type,
            errorCode = err?.code,
            running = running,
            sawOpenState = sawOpenState,
            startedEmitted = startedEmitted,
        )
        sawOpenState = transition.sawOpenState
        startedEmitted = transition.startedEmitted

        if (transition.event == CameraEvent.Started) {
            Log.i(TAG, "aberta facing=${facing.code}")
        } else if (err != null) {
            Log.w(TAG, "erro da câmera code=${err.code} tipo=${err.type}")
        } else if (transition.shouldReset) {
            // Fechada pelo sistema sem nosso stop() (chamada, outro app).
            Log.w(TAG, "câmera fechada pelo sistema (interrupção)")
        }
        if (transition.shouldReset && lensPending != null) {
            // F10-T07: a lente nova não abriu → volta à anterior sem derrubar a sessão.
            val cfg = synchronized(lock) { config }
            val surf = synchronized(lock) { outputSurface }
            val p = provider
            if (cfg != null && surf != null && p != null && revertLens(p, cfg, surf)) return
        }
        if (transition.event == CameraEvent.Started) {
            lensPending?.let { pend ->
                lensPending = null
                emitLens(LensResult(lens, pend.to, true, SystemClock.elapsedRealtime() - pend.startMs))
            }
        }
        if (transition.shouldReset) resetInternal()
        transition.event?.let(::emit)
    }

    private fun failStart(code: String) {
        resetInternal()
        emit(CameraEvent.Error(code))
    }

    /** Limpa o estado e fecha o que estiver aberto (após erro/interrupção). */
    private fun resetInternal() {
        val pv = synchronized(lock) {
            val p = preview
            generation++
            running = false
            startedEmitted = false
            lensPending = null
            config = null
            outputSurface = null
            camera = null
            p
        }
        controls.unbind(); focus.unbind()
        safeUnbind(pv)
        preview = null
        analysis = null
        rotationObserver.unregister()
    }

    private fun safeUnbind(pv: Preview?) {
        val p = provider ?: return
        if (pv == null) return
        val cases: Array<UseCase> = listOfNotNull<UseCase>(pv, analysis).toTypedArray()
        try {
            p.unbind(*cases)
        } catch (t: Throwable) {
            Log.w(TAG, "unbind: ${t.message}")
        }
    }

    // ------------------------------ rotação ------------------------------

    private fun emitHint(facing: Facing) {
        val sensor = sensorOrientationDeg ?: return
        val hint = RotationHint.forCamera(facing, sensor, safeDeviceRotation())
        rotationListeners.forEach { it(hint) }
        emit(CameraEvent.Rotated(hint))
    }

    private fun safeDeviceRotation(): Int =
        try {
            deviceRotationDeg()
        } catch (t: Throwable) {
            0
        }

    // ------------------------------ util ------------------------------

    private fun emit(event: CameraEvent) {
        eventListeners.forEach { it(event) }
    }

    // ------------------------------ lente (F10-T07) ------------------------------

    private fun emitLens(r: LensResult) {
        lensListeners.forEach { it(r) }
    }

    private fun switchLensNow(kind: LensKind) {
        val (cfg, p, surface) = synchronized(lock) { Triple(config, provider, outputSurface) }
        if (cfg == null || p == null || surface == null || !running) return
        if (kind == lens || lensPending != null) return
        val from = lens
        val id = lensIds[kind]
        val usable = cfg.facing == Facing.BACK && (kind == LensKind.MAIN || (id != null && p.hasCamera(LensSelectors.forCameraId(id))))
        if (!usable) {
            Log.w(TAG, "troca de lente recusada: ${kind.code} indisponível")
            emitLens(LensResult(from, kind, false, 0L, reopens = false))
            return
        }
        lensPending = LensPending(from, kind, SystemClock.elapsedRealtime())
        lens = kind
        rebind(p, cfg, surface)
    }

    /** Fecha a câmera atual e reabre com a lente vigente: mesmo caminho/Surface do [switchTo]. */
    private fun rebind(p: ProcessCameraProvider, cfg: CameraConfig, surface: Surface) {
        val (pv, gen) = synchronized(lock) {
            startedEmitted = false
            generation++
            preview to generation
        }
        controls.unbind(); focus.unbind()
        safeUnbind(pv)
        preview = null
        analysis = null
        camera = null
        openCamera(p, cfg, surface, gen)
    }

    /** Lente nova falhou: volta à anterior, avisa e religa. `false` = não havia troca em curso. */
    private fun revertLens(p: ProcessCameraProvider, cfg: CameraConfig, surface: Surface): Boolean {
        val pend = lensPending ?: return false
        lensPending = null
        lens = pend.from
        Log.w(TAG, "lente ${pend.to.code} falhou ao abrir; voltando à ${pend.from.code}")
        emitLens(LensResult(lens, pend.to, false, SystemClock.elapsedRealtime() - pend.startMs))
        rebind(p, cfg, surface)
        return true
    }

    private fun selectorFor(facing: Facing): CameraSelector = when (facing) {
        Facing.BACK -> lensIds[lens]?.takeIf { lens != LensKind.MAIN }?.let(LensSelectors::forCameraId)
            ?: CameraSelector.DEFAULT_BACK_CAMERA
        Facing.FRONT -> CameraSelector.DEFAULT_FRONT_CAMERA
    }

    private companion object {
        private const val TAG = "CameraXBackend"
    }
}
