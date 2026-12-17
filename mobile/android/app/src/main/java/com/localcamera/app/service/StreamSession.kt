package com.localcamera.app.service

import android.content.Context
import android.util.Log
import androidx.lifecycle.LifecycleOwner
import com.localcamera.app.audio.AudioErrorCodes
import com.localcamera.app.camera.CameraBackend
import com.localcamera.app.camera.CameraConfig
import com.localcamera.app.camera.CameraEvent
import com.localcamera.app.camera.CameraEventCode
import com.localcamera.app.camera.CameraXBackend
import com.localcamera.app.camera.CapabilitiesProbe
import com.localcamera.app.camera.Facing
import com.localcamera.app.camera.SessionMode
import com.localcamera.app.camera.SessionModePicker
import com.localcamera.app.encoder.EncoderConfig
import com.localcamera.app.encoder.KeyframeLimiter
import com.localcamera.app.encoder.VideoEncoder
import com.localcamera.app.net.AbrController
import com.localcamera.app.net.AbrDebugHook
import com.localcamera.app.net.ConnectionEvent
import com.localcamera.app.net.Lane
import com.localcamera.app.net.isSessionTerminal
import com.localcamera.app.net.PrimaryConnection
import com.localcamera.app.net.ReconnectChain
import com.localcamera.app.net.SendQueue
import com.localcamera.app.net.SystemClock
import com.localcamera.app.net.WifiNetwork
import com.localcamera.app.net.discovery.Discovery
import com.localcamera.app.net.discovery.NsdManagerPort
import com.localcamera.app.protocol.Frame
import com.localcamera.app.protocol.MessageType
import com.localcamera.app.protocol.Rejected
import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.protocol.StreamConfig
import com.localcamera.app.protocol.VideoState
import com.localcamera.app.protocol.encodeStreamConfig
import com.localcamera.app.state.CameraCaps
import com.localcamera.app.state.CaptureChange
import com.localcamera.app.state.ReducerResult
import com.localcamera.app.state.StateReducer
import com.localcamera.app.store.PairingStore
import com.localcamera.app.store.StreamPrefs
import com.localcamera.app.store.StreamPrefsStore
import com.localcamera.app.uri.PairingUri
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Sessão de streaming (F2-T12): compõe câmera + encoder + conexão + fila + estado.
 * Ordem (cartão): encoder.configure (cria a [VideoEncoder.inputSurface]) → câmera
 * na surface do encoder → [PrimaryConnection] (frames internos por `ctrlSink` →
 * faixa CTRL da [SendQueue] = **escritor único**, §11) → no `WELCOME`: `STATE` +
 * `STREAM_CONFIG{stream:1, rotationHint, facing}` + task de vídeo. Rotação/`SET`
 * → novo `rotationHint` (AT-2.14); definitivos do §12 → [stop] sem reconectar;
 * rede → backoff (F2-T09) e [SendQueue] trocada (F2-T10). HELLO em [HelloBuilder].
 */
class StreamSession(
    private val context: Context,
    private val target: PairingUri,
    private val store: PairingStore,
    private val scope: CoroutineScope,
    private val lifecycleOwner: LifecycleOwner,
    private val onEvent: (StreamEvent) -> Unit,
    private val cameraFactory: (Context, LifecycleOwner) -> CameraBackend = { c, o -> CameraXBackend(c, o) },
    private val log: (String) -> Unit = { msg -> Log.i(TAG, msg) },
) {

    private val running = AtomicBoolean(false)

    @Volatile private var encoder: VideoEncoder? = null
    @Volatile private var camera: CameraBackend? = null
    @Volatile private var queue: SendQueue? = null
    @Volatile private var connection: PrimaryConnection? = null
    @Volatile private var wifi: WifiNetwork? = null
    @Volatile private var reducer: StateReducer? = null
    @Volatile private var connJob: Job? = null
    @Volatile private var writerJob: Job? = null
    @Volatile private var videoJob: Job? = null
    @Volatile private var statsJob: Job? = null
    @Volatile private var established = false
    @Volatile private var rotationHint = 0
    @Volatile private var activeFacing = Facing.BACK
    @Volatile private var sessionMode: SessionMode? = null
    @Volatile private var reconfigurator: CaptureReconfigurator? = null
    /** `true` entre o início de uma reconfiguração e o sucesso dela: o hardware pode estar pela metade. */
    @Volatile private var captureDirty = false
    @Volatile private var lastBitrate = 0
    @Volatile private var lastBitrateAuto = true
    @Volatile private var prefsStore: StreamPrefsStore? = null
    private val bytesSent = AtomicLong(0)

    /** F6-T07: bitrate adaptativo (AIMD) — ver [abrLoop]. */
    private val abr = AbrController()
    @Volatile private var abrJob: Job? = null
    /** F8-T03: captura + fila + socket de áudio (ver [AudioPipeline]). */
    @Volatile private var audio: AudioPipeline? = null
    @Volatile private var lastAudioEnabled = true
    @Volatile private var lastControlsMemory: Map<String, com.localcamera.app.state.ControlsMemory> = emptyMap()
    /** F10-T06: zoom/EV/AE lock → câmera e STATE de arraste agregado. */
    @Volatile private var controlsDriver: ControlsDriver? = null
    @Volatile private var keyframeAfterLens = false
    /** Último bitrate aplicado no encoder (pelo usuário ou pelo AIMD). */
    @Volatile private var appliedBitrate = 0

    /** F6-T08: no máximo um keyframe forçado por segundo nos caminhos de pedido
     *  ([ConnectionEvent.KeyframeRequested] e `onDropStale`). Os keyframes de
     *  `WELCOME` e do `onApplied` do reconfigurador NÃO passam pelo limitador
     *  (sem eles a sessão/troca de resolução fica sem imagem). */
    private val keyframeLimiter = KeyframeLimiter({ android.os.SystemClock.elapsedRealtime() })

    /** Sessão ativa (entre [start] e [stop]). */
    val isRunning: Boolean get() = running.get()

    /** Rótulo de qualidade p/ a notificação (ex.: "1080p30"). */
    val qualityLabel get() = reducer?.state?.video?.let { "${it.height}p${it.fps}" } ?: DEFAULT_QUALITY

    /** Compõe e inicia tudo (main thread — a `CameraXBackend` exige). Idempotente. */
    fun start() {
        if (!running.compareAndSet(false, true)) {
            log("start ignorado (já ativa)")
            return
        }
        onEvent(StreamEvent.Connecting)

        // Modo da sessão (decisão 2026-11-02): melhor 16:9 verificado pela
        // câmera e ≤ 1080p — o encoder é configurado nesse modo (a superfície
        // de entrada tem esse tamanho; o HAL do Moto rejeita 1080p). Sem modo
        // verificado a sessão não inicia: anunciar 1080p sem suporte foi a
        // causa da falha fatal no Moto (decisão do usuário 2026-11-03).
        // F6-T10: câmera, modo e bitrate da última sessão, se o aparelho ainda os oferece.
        val prefsStore = StreamPrefsStore(java.io.File(context.filesDir, "stream-prefs.json"), log)
        this.prefsStore = prefsStore
        val saved = prefsStore.load()
        val start = pickStartMode(saved)
        if (start == null) {
            log("nenhum modo 16:9 até 1080p30 verificado; sessão não inicia")
            onEvent(StreamEvent.Error(CameraEventCode.CAMERA_UNAVAILABLE))
            stop()
            return
        }
        val (startFacing, mode) = start
        val startBitrate = saved?.bitrateKbps ?: 8000
        sessionMode = mode
        log("modo da sessão: ${mode.width}x${mode.height}@${mode.fps}")

        val enc = VideoEncoder().apply { configure(EncoderConfig(width = mode.width, height = mode.height, fps = mode.fps, bitrateKbps = startBitrate)) }
        encoder = enc

        val red = StateReducer(
            initialVideo = VideoState(mode.width, mode.height, mode.fps, bitrateKbps = startBitrate, bitrateAuto = saved?.bitrateAuto ?: true),
            initialCamera = startFacing.code,
            // F8-T03 (D1/D7): sem microfone o áudio nasce desligado e ligar falha (`failed`).
            initialAudioEnabled = CapabilitiesProbe.micGranted(context),
            micAllowed = { CapabilitiesProbe.micGranted(context) },
            // F6-T01b: valida câmera/resolução contra as caps anunciadas no
            // HELLO; a reconfiguração com debounce (300 ms) é do F6-T02 (D5).
            caps = CameraCaps.parse(CapabilitiesProbe.probe(context)),
            initialControls = saved?.controls ?: emptyMap(),
        )
        // STREAM_CONFIG describes the sensor; the PC applies user rotation from STATE.
        red.canChangeCamera = { code ->
            if (CameraBusyHook.busyOnce) {
                CameraBusyHook.busyOnce = false
                false
            } else {
                canSwitchTo(Facing.fromCode(code))
            }
        }
        reducer = red
        activeFacing = Facing.fromCode(red.state.camera.active) ?: Facing.BACK
        lastBitrate = red.state.video.bitrateKbps
        lastBitrateAuto = red.state.video.bitrateAuto
        appliedBitrate = startBitrate
        lastAudioEnabled = red.state.audio.enabled
        lastControlsMemory = red.controlsMemory()

        // F6-T02 (D5): mudança de captura vai pelo reconfigurador — debounce
        // de 300 ms colapsando para o último pedido; falha → rollback com
        // `rejected: [{key, failed}]` (gancho P6 só no source set debug).
        reconfigurator = CaptureReconfigurator(
            schedule = { delayMs, block ->
                val job = scope.launch { delay(delayMs); block() }
                Cancellable { job.cancel() }
            },
            apply = ::applyCaptureChange,
            onApplied = {
                // F6-T02 passo 2: esvazia a faixa de vídeo ANTES de anunciar a
                // configuração nova — os quadros 1080p já enfileirados saíam
                // DEPOIS do STREAM_CONFIG 720p (CTRL tem prioridade) e o PC
                // recebia P-frames do stream antigo (imagem verde/travada).
                queue?.clearVideo()
                // STREAM_CONFIG antes do 1º quadro do encoder novo (a classe
                // CTRL passa na frente do vídeo — §11) + keyframe imediato.
                sendStreamConfig()
                encoder?.requestKeyframe()
                persistPrefs() // só vira preferência o modo que o hardware abriu
                onEvent(StreamEvent.Reconfiguring(false))
            },
            onFailed = { failed, previous ->
                reducer?.let { red0 ->
                    val res = red0.revertCapture(previous, captureKeyOf(failed, previous))
                    if (res.changed) sendState(res.rejected)
                }
                onEvent(StreamEvent.Reconfiguring(false))
            },
        )

        queue = newQueue(enc)

        // F2-T16: socket principal sai pela Wi-Fi de LAN (mesmo sem internet).
        // Pré-aquece em I/O: [start] roda na main thread — nada de bloquear aqui.
        val wifi = WifiNetwork(context)
        this.wifi = wifi
        scope.launch(Dispatchers.IO) { wifi.acquire() }

        // F5-T09: cadeia de reconexão quando há `pcId` — mDNS primeiro,
        // depois os hosts salvos; os hosts da URI entram como fallback
        // (primeira conexão: antes o `remember()` gravar o PC, eles são os
        // hosts "salvos"). Sem `pcId` (ex. entrada manual), alvos fixos.
        val resolver = target.pc?.takeIf { it.isNotBlank() }?.let { pc ->
            ReconnectChain(
                discovery = Discovery(NsdManagerPort(context), log),
                store = store,
                pcId = pc,
                port = target.port,
                fallbackHosts = target.hosts,
            )
        }
        val conn = PrimaryConnection(
            targets = target.hosts.map { InetSocketAddress(it, target.port) },
            pcId = target.pc.orEmpty(),
            // §11 + F2-T16: SO_SNDBUF/NODELAY **antes** do connect; a factory (roda
            // antes dele) cria o socket já vinculado à Wi-Fi LAN (null → rede padrão).
            socketFactory = { wifi.createSocket().apply { SendQueue.applySocketOptions(this) } },
            clock = SystemClock,
            pairingStore = store,
            onEvent = { ev -> onConnectionEvent(ev) },
            ctrlSink = { frame -> queue?.let { q -> q.enqueue(Lane.CTRL, frame); true } ?: false },
            resolver = resolver,
        )
        connection = conn

        // F8-T03: socket de áudio pela mesma Wi-Fi da LAN; ticket novo por AUDIO_TICKET_REQUEST no principal.
        val pipeline = AudioPipeline(
            socketFactory = { wifi.createSocket().apply { tcpNoDelay = true } },
            requestTicket = {
                queue?.enqueue(Lane.CTRL, Frame(MessageType.AUDIO_TICKET_REQUEST.code, 0, 0, 0, ByteArray(0)))
            },
            micGranted = { CapabilitiesProbe.micGranted(context) },
            visible = { AppForeground.isVisible() },
            onError = { code -> log("erro de áudio: $code"); onEvent(StreamEvent.AudioError(code)) },
            log = log,
        )
        pipeline.setEnabled(red.state.audio.enabled)
        audio = pipeline
        if (!CapabilitiesProbe.micGranted(context)) { // negar o microfone não derruba o vídeo (D7)
            onEvent(StreamEvent.AudioError(AudioErrorCodes.MIC_DENIED))
        }
        AppForeground.onVisible = { audio?.onVisible() }

        val cam = cameraFactory(context, lifecycleOwner)
        cam.onRotationHint { setRotationHint(it) } // rotação do aparelho (AT-2.14)
        cam.onEvent { ev -> onCameraEvent(ev) }
        camera = cam
        controlsDriver = ControlsDriver(
            reducer = red,
            backend = cam,
            nowMs = { android.os.SystemClock.elapsedRealtime() },
            schedule = { delayMs, block ->
                val job = scope.launch { delay(delayMs); block() }
                Cancellable { job.cancel() }
            },
            sendState = { synchronized(this) { if (established && running.get()) sendState() } },
            onReported = { res -> synchronized(this) { handleResult(res, throttle = res.rejected.isEmpty()) } },
            lensLog = { android.util.Log.i("LcLens", it) },
        )
        cam.onControlsResult { r -> controlsDriver?.onResult(r) }
        cam.onLensResult { r ->
            if (r.reopens) keyframeAfterLens = true // F10-T07: IDR assim que a câmera religada abrir
            controlsDriver?.onLensResult(r)
        }
        ControlsDebugHook.apply = { items -> applyLocalControls(items) }
        cam.start(CameraConfig(activeFacing, mode.width, mode.height, mode.fps), enc.inputSurface)
        enc.start()
        connJob = scope.launch { conn.start(HelloBuilder.build(context, target, store)) }
        writerJob = scope.launch(Dispatchers.IO) { writerLoop() }
        videoJob = scope.launch(Dispatchers.Default) { videoTask(enc) }
        statsJob = scope.launch { statsLoop() }
        abrJob = scope.launch { abrLoop() } // F6-T07: AIMD, 1 Hz
        log("sessão iniciada (hosts=${target.hosts.size}, port=${target.port})")
    }

    /** Encerra (qualquer thread); o I/O bloqueante roda no IO. Idempotente. */
    fun stop() {
        if (!running.compareAndSet(true, false)) return
        log("encerrando sessão")
        onEvent(StreamEvent.Idle)
        established = false
        connJob?.cancel()
        videoJob?.cancel()
        statsJob?.cancel()
        abrJob?.cancel() // F6-T07
        val c = connection
        val e = encoder
        val m = camera
        val q = queue
        reconfigurator?.cancel() // F6-T02: cancela o debounce pendente
        AppForeground.onVisible = null
        val a = audio
        audio = null
        reconfigurator = null
        ControlsDebugHook.apply = null
        controlsDriver?.close(); controlsDriver = null
        connection = null; encoder = null; camera = null; queue = null
        sessionMode = null
        captureDirty = false
        wifi?.release(); wifi = null // F2-T16: libera o requestNetwork
        connJob = null; writerJob = null; videoJob = null; statsJob = null; abrJob = null
        scope.launch(Dispatchers.IO) {
            a?.stop() // F8-T03: para o microfone e fecha o áudio com BYE
            c?.close(BYE_REASON_USER)
            q?.stop() // run() volta; o writerLoop sai por running=false
            m?.stop() // câmera antes do encoder: para o produtor da inputSurface
            // (VENC Qualcomm bloqueia no stop se a superfície ainda recebe frames)
            e?.stop()
        }
    }

    /** Escritor único: consome a [SendQueue] do socket ativo (F2-T10). */
    private suspend fun writerLoop() {
        var attached: Socket? = null
        while (running.get()) {
            val socket = connection?.socket
            if (socket == null) { delay(SOCKET_POLL_MS); continue }
            if (socket === attached) continue
            attached = socket
            val q = queue ?: break // stop() em curso
            q.run(socket.getOutputStream()) // volta no stop()/falha de escrita
            attached = null
            delay(SOCKET_POLL_MS)
        }
    }

    /** Vídeo: encoder → faixa VIDEO (1 access unit por quadro, stream 1). Sai no
     * cancel do job ([stop]) ou no fim do canal ([VideoEncoder.stop]). */
    private suspend fun videoTask(enc: VideoEncoder) {
        enc.output.collect { f ->
            val currentQueue = queue ?: return@collect
            // HELLO must be the first frame; pre-approval video is discarded.
            if (!established) return@collect
            bytesSent.addAndGet(f.annexb.size.toLong())
            currentQueue.enqueue(
                Lane.VIDEO,
                Frame(MessageType.VIDEO.code, f.flags, STREAM_A, f.ptsUs, f.annexb),
                surfacePtsUs = f.sourcePtsUs,
            )
        }
    }

    /** Stats agregados p/ a UI, no máx. a cada 500 ms (2 Hz — cartão). */
    private suspend fun statsLoop() {
        var lastFrames = 0
        var lastBytes = 0L
        var lastT = System.currentTimeMillis()
        while (running.get()) {
            delay(STATS_INTERVAL_MS)
            val enc = encoder ?: continue
            val now = System.currentTimeMillis()
            val dt = (now - lastT).coerceAtLeast(1L)
            val frames = enc.frameCount
            val bytes = bytesSent.get()
            // rtt: ainda não medido pela PrimaryConnection (F2-T09) → 0.
            onEvent(StreamEvent.Stats(((frames - lastFrames) * 1000L / dt).toInt(),
                ((bytes - lastBytes) * 8L / dt).toInt(), queue?.queueAgeMs() ?: 0L, 0L))
            lastFrames = frames
            lastBytes = bytes
            lastT = now
        }
    }

    /** Aplica o bitrate adaptativo (F6-T07), uma vez por segundo. */
    private suspend fun abrLoop() {
        var lastQueue: SendQueue? = null
        var lastDropped = 0
        while (running.get()) {
            delay(1_000)
            val state = reducer?.state ?: continue
            val q = queue ?: continue
            if (q !== lastQueue) { lastQueue = q; lastDropped = q.dropped }
            val now = android.os.SystemClock.elapsedRealtime()
            if (q.dropped > lastDropped) abr.onDrop(now)
            lastDropped = q.dropped
            val kbps = abr.tick(now, state.video.bitrateKbps, state.video.bitrateAuto, q.queueAgeMs() + AbrDebugHook.extraDelayMs(now))
            if (kbps != appliedBitrate) {
                appliedBitrate = kbps
                encoder?.setBitrate(kbps)
                log("bitrate ${kbps} kbps (alvo ${state.video.bitrateKbps}, auto=${state.video.bitrateAuto})")
            }
        }
    }

    private fun onConnectionEvent(ev: ConnectionEvent) {
        when (ev) {
            is ConnectionEvent.Pending -> onEvent(StreamEvent.Pending(ev.timeoutS))
            is ConnectionEvent.Welcome -> {
                KnownPcPersistence.remember(store, target, ev.pc.id, ev.pc.name, log)
                // F5-T09: o IP que funcionou vai para o topo dos hosts
                // salvos — **depois** do `remember()`, que regrava `hosts`
                // com os da URI (assim a promoção sobrevive).
                val remote = connection?.socket?.remoteSocketAddress as? InetSocketAddress
                remote?.address?.hostAddress?.let { ip -> store.promoteHost(ev.pc.id, ip) }
                log("WELCOME: pc=${ev.pc.name}")
                onEvent(StreamEvent.Streaming(ev.pc.name))
                sendState()
                sendStreamConfig()
                established = true
                remote?.let { audio?.onWelcome(ev.sessionId, it) } // F8-T03: depois do WELCOME
                encoder?.requestKeyframe()
            }
            is ConnectionEvent.Denied -> {
                onEvent(StreamEvent.Error(StreamErrorCodes.denied(ev.reason)))
                if (ev.reason in PrimaryConnection.TERMINAL_REASONS) stop() // §12
            }
            is ConnectionEvent.AudioTicket -> audio?.onTicket(ev.ticket)
            ConnectionEvent.Lost -> {
                established = false
                audio?.onLost()
                swapQueue()
                onEvent(StreamEvent.Reconnecting)
            }
            is ConnectionEvent.Reconnect -> {
                onEvent(StreamEvent.ReconnectProgress(ev.stage))
                // Failed: o laço de reconexão parou. Sem isto a câmera/FGS
                // ficavam abertos (QR scanner não conseguia abrir a câmera).
                if (isSessionTerminal(ev)) stop()
            }
            ConnectionEvent.KeyframeRequested -> {
                val forced = keyframeLimiter.tryAcquire()
                log("REQUEST_KEYFRAME recebido (atendido=$forced)")
                if (forced) encoder?.requestKeyframe()
            }
            is ConnectionEvent.Bye -> {
                onEvent(StreamEvent.Error(StreamErrorCodes.bye(ev.reason)))
                stop() // §12: BYE é definitivo
            }
            is ConnectionEvent.Set -> onSet(ev.json)
            is ConnectionEvent.StatsReceived -> // F6-T07: descarte informado pelo PC conta como congestão
                if (ev.dropped > 0) abr.onDrop(android.os.SystemClock.elapsedRealtime())
        }
    }

    private fun onCameraEvent(ev: CameraEvent) {
        when (ev) {
            CameraEvent.Started -> {
                log("câmera iniciada")
                if (keyframeAfterLens) { // F10-T07: trocou de lente sem reiniciar o encoder
                    keyframeAfterLens = false
                    encoder?.requestKeyframe()
                }
                controlsDriver?.onStarted() // F10-T06 (D8): zoom/EV salvos; AE destravado
            }
            is CameraEvent.Error -> {
                log("erro de câmera: ${ev.code}")
                onEvent(StreamEvent.Error(ev.code))
                if (ev.code in FATAL_CAMERA_CODES) stop() // recuperáveis seguem (F2-T14)
            }
            is CameraEvent.Rotated -> setRotationHint(ev.hint)
        }
    }

    @Synchronized
    private fun onSet(json: String) {
        val red = reducer ?: return
        handleResult(red.applySet(json))
    }

    /**
     * Saída única do `SET` do PC e da UI local (F6-T01b): bitrate vai direto
     * ao encoder (D5); mudança de captura → [CaptureReconfigurator] (F6-T02:
     * debounce 300 ms, rollback com `rejected: [{key, failed}]`); `STATE` é
     * enviado quando houve mudança ou rejeição (D2), levando o `rejected`.
     */
    @Synchronized
    private fun handleResult(res: ReducerResult, throttle: Boolean = false) {
        controlsDriver?.onEffects(res.controlsEffects) // F10-T06
        val bitrateChanged = res.state.video.bitrateKbps != lastBitrate
        if (bitrateChanged) {
            lastBitrate = res.state.video.bitrateKbps
            encoder?.setBitrate(lastBitrate)
            appliedBitrate = lastBitrate // F6-T07: mudança do usuário vale na hora
        }
        if (bitrateChanged || res.state.video.bitrateAuto != lastBitrateAuto) {
            lastBitrateAuto = res.state.video.bitrateAuto
            persistPrefs()
        }
        val mem = reducer?.controlsMemory()
        if (mem != null && mem != lastControlsMemory) {
            lastControlsMemory = mem
            persistPrefs() // F10-T03: zoom/EV por câmera
        }
        if (res.state.audio.enabled != lastAudioEnabled) {
            lastAudioEnabled = res.state.audio.enabled
            audio?.setEnabled(lastAudioEnabled) // F8-T03: liga/desliga captura e socket
        }
        val cc = res.captureChange
        if (cc != null) {
            // F6-T02 (D5): o hardware não muda na hora — o pedido vai para o
            // reconfigurador (300 ms; falha → rollback + rejected).
            onEvent(StreamEvent.Reconfiguring(true))
            reconfigurator?.request(cc, currentCapture())
        }
        if ((res.changed || res.rejected.isNotEmpty()) && established && running.get()) {
            val driver = controlsDriver
            if (driver != null && (throttle || ControlsDriver.isDrag(res))) driver.requestState() // §9: arraste ≤ 10/s
            else sendState(res.rejected)
        }
    }

    /**
     * F6-T02: aplica a mudança de captura no hardware (chamado pelo
     * [CaptureReconfigurator] após o debounce e como rollback). `true` =
     * sucesso. Só o facing mudou → reusa `switchTo` (mesma surface/codec);
     * w×h×fps mudou → para a câmera, **reconfigura o encoder com codec novo**
     * ([VideoEncoder.reconfigure]: o `configure()` não pode ser chamado
     * duas vezes) e reinicia a câmera na nova [VideoEncoder.inputSurface].
     * Exceção → `false` (o reconfigurador reverte com
     * [StateReducer.revertCapture]).
     */
    @Synchronized
    private fun applyCaptureChange(cc: CaptureChange): Boolean {
        if (!running.get()) return true // sessão já parada: nada a fazer (e não dispara rollback)
        val cam = camera ?: return false
        val enc = encoder ?: return false
        val facing = Facing.fromCode(cc.facing) ?: return false
        val m = sessionMode
        val modeChanged = m == null || m.width != cc.width || m.height != cc.height || m.fps != cc.fps
        if (!captureDirty && !modeChanged && facing == activeFacing) return true // no-op
        val fullRestart = modeChanged || captureDirty
        return try {
            captureDirty = true
            if (fullRestart) {
                // Ordem do cartão: câmera para primeiro (ela produz na
                // inputSurface — VENC Qualcomm bloqueia no stop se a
                // superfície ainda recebe frames); o encoder reconfigurado
                // cria a surface nova que a câmera recebe no start.
                cam.stop()
                enc.reconfigure(EncoderConfig(cc.width, cc.height, cc.fps, bitrateKbps = lastBitrate))
                enc.start()
                cam.start(CameraConfig(facing, cc.width, cc.height, cc.fps), enc.inputSurface)
            } else {
                cam.switchTo(facing)
            }
            sessionMode = SessionMode(cc.width, cc.height, cc.fps)
            activeFacing = facing
            captureDirty = false
            true
        } catch (t: Throwable) {
            log("reconfiguração de captura falhou (${t.javaClass.simpleName}: ${t.message})")
            false
        }
    }

    /** Config de hardware "antes" (origem do `previous` da rajada/rollback). */
    private fun currentCapture(): CaptureChange {
        val m = sessionMode
        return CaptureChange(activeFacing.code, m?.width ?: 1920, m?.height ?: 1080, m?.fps ?: 30)
    }

    /**
     * Key do `rejected` quando a reconfiguração falha (D5 mostra uma key
     * só): facing prevalece; depois width, height e fps.
     */
    private fun captureKeyOf(failed: CaptureChange, previous: CaptureChange): String = when {
        failed.facing != previous.facing -> "camera.active"
        failed.width != previous.width -> "video.width"
        failed.height != previous.height -> "video.height"
        failed.fps != previous.fps -> "video.fps"
        else -> "camera.active"
    }

    /**
     * UI local usa o mesmo reducer e as mesmas validações do SET remoto
     * (F6-T01b: monta o `SetItem` e passa pelo `applyLocal`).
     */
    @Synchronized
    fun setLocalCamera(facing: String) {
        if (facing != "back" && facing != "front") return
        val red = reducer ?: return
        handleResult(red.applyLocal(listOf(SetItem("camera.active", SetValue.Str(facing)))))
    }

    /** F10-T06: itens `controls.*` pelo mesmo reducer do SET remoto (só o gancho de debug usa). */
    @Synchronized
    fun applyLocalControls(items: List<SetItem>) {
        val red = reducer ?: return
        handleResult(red.applyLocal(items))
    }

    /** F8-T03: botão Microfone do celular → mesmo reducer (`audio.enabled`). */
    @Synchronized
    fun setLocalAudioEnabled(enabled: Boolean) {
        val red = reducer ?: return
        handleResult(red.applyLocal(listOf(SetItem("audio.enabled", SetValue.Bool(enabled)))))
    }

    /**
     * Atualiza somente a face ativa no reducer; encoder e câmera permanecem
     * inalterados. F6-T01b: monta o `SetItem` e passa pelo `applyLocal`.
     */
    @Synchronized
    fun toggleLocalPresentation(control: String) {
        val red = reducer ?: return
        val current = red.state
        val face = current.camera.active
        val item: SetItem = when (control) {
            "mirror" -> SetItem("presentation.mirror.$face", SetValue.Bool(!current.presentation.mirror.of(face)))
            "rotate" -> SetItem(
                "presentation.rotation.$face",
                SetValue.IntNum(((current.presentation.rotation.of(face) + 90) % 360).toLong()),
            )
            else -> return
        }
        handleResult(red.applyLocal(listOf(item)))
    }

    /** Rotação do aparelho / SET → novo `rotationHint` no STREAM_CONFIG (AT-2.14). */
    private fun setRotationHint(hint: Int) {
        if (rotationHint == hint) return
        rotationHint = hint
        if (established && running.get()) sendStreamConfig()
    }

    /** `STATE` 1.1: leva o `rejected` quando o último resultado foi rejeição
     *  (D2 — rejeição pura repete o `rev`). */
    private fun sendState(rejected: List<Rejected> = emptyList()) {
        val json = reducer?.stateJson(rejected) ?: return
        queue?.enqueue(Lane.CTRL, Frame(MessageType.STATE.code, 0, 0, 0, json.toByteArray(Charsets.UTF_8)))
        onEvent(StreamEvent.StateChanged(json))
    }

    private fun sendStreamConfig() {
        val s = reducer?.state ?: return
        val sc = StreamConfig(STREAM_A, s.video.width, s.video.height, s.video.fps, rotationHint, s.camera.active)
        queue?.enqueue(Lane.CTRL, Frame(MessageType.STREAM_CONFIG.code, 0, 0, 0, encodeStreamConfig(sc)))
        log("STREAM_CONFIG ${s.video.width}x${s.video.height}@${s.video.fps} rot=$rotationHint face=${s.camera.active}")
    }

    private fun newQueue(enc: VideoEncoder): SendQueue = SendQueue().also { q ->
        q.onDropStale = { if (keyframeLimiter.tryAcquire()) enc.requestKeyframe() } // descarte de velhos → keyframe (limitado, F6-T08)
        q.onWriteError = { log("falha de escrita"); if (running.get()) swapQueue() }
    }

    /** A [SendQueue] é de uso único após falha de escrita (F2-T10): troca na reconexão. */
    @Synchronized
    private fun swapQueue() {
        val old = queue ?: return
        val enc = encoder ?: return
        queue = newQueue(enc)
        old.stop()
    }

    /** Câmera e modo iniciais: o salvo, se ainda existe; senão o melhor da câmera salva; senão a traseira. */
    private fun pickStartMode(saved: StreamPrefs?): Pair<Facing, SessionMode>? {
        val facing = Facing.fromCode(saved?.cameraActive ?: "back") ?: Facing.BACK
        val exact = saved?.let { p ->
            runCatching { CapabilitiesProbe.sessionModes(context, facing) }.getOrDefault(emptyList())
                .firstOrNull { it.width == p.width && it.height == p.height && it.fps == p.fps }
        }
        (exact ?: pickSessionMode(facing))?.let { return facing to it }
        return pickSessionMode(Facing.BACK)?.let { Facing.BACK to it }
    }

    private fun persistPrefs() {
        val s = reducer?.state ?: return
        val target = prefsStore ?: return
        val prefs = StreamPrefs(
            s.camera.active, s.video.width, s.video.height, s.video.fps, s.video.bitrateKbps, s.video.bitrateAuto,
            reducer?.controlsMemory() ?: StreamPrefs.DEFAULT_CONTROLS,
        )
        scope.launch(Dispatchers.IO) { target.save(prefs) }
    }

    /**
     * Seleciona o modo da sessão pelo probe (decisão 2026-11-02): melhor 16:9
     * verificado pela câmera [facing] e ≤ 1080p. Probe vazio/falha → `null`:
     * o chamador falha fechado em vez de anunciar 1080p sem suporte (decisão
     * do usuário 2026-11-03).
     */
    private fun pickSessionMode(facing: Facing): SessionMode? {
        val modes = try {
            CapabilitiesProbe.sessionModes(context, facing)
        } catch (t: Throwable) {
            log("probe de modos falhou (${t.javaClass.simpleName})")
            emptyList()
        }
        val mode = SessionModePicker.pick(modes)
        if (mode == null) log("probe sem modo 16:9 elegível para ${facing.code}")
        return mode
    }

    /**
     * Troca de câmera só é aceita se o modo atual também for anunciado pela
     * câmera de destino (decisão do usuário 2026-11-03: incompatível → mantém
     * o modo/câmera atuais). O `STATE` não muda quando a troca é recusada.
     */
    private fun canSwitchTo(facing: Facing?): Boolean {
        val mode = sessionMode ?: return false
        if (facing == null) return false
        if (facing == activeFacing) return true
        val modes = try {
            CapabilitiesProbe.sessionModes(context, facing)
        } catch (t: Throwable) {
            log("probe de ${facing.code} falhou (${t.javaClass.simpleName})")
            emptyList()
        }
        val ok = modes.any { it.width == mode.width && it.height == mode.height && it.fps >= mode.fps }
        if (!ok) {
            log("troca para ${facing.code} recusada: modo ${mode.width}x${mode.height}@${mode.fps} não verificado")
        }
        return ok
    }

    private companion object {
        const val TAG = "StreamSession"
        const val STREAM_A = 1 // modo single: câmera ativa = stream 1 (CHEATSHEET)
        const val BYE_REASON_USER = "user" // o PC trata o BYE genericamente
        const val DEFAULT_QUALITY = "1080p30"
        const val STATS_INTERVAL_MS = 500L
        const val SOCKET_POLL_MS = 100L
        val FATAL_CAMERA_CODES = setOf(CameraEventCode.CAMERA_IN_USE, CameraEventCode.MAX_CAMERAS_IN_USE,
            CameraEventCode.CAMERA_FATAL, CameraEventCode.CAMERA_REMOVED, CameraEventCode.CAMERA_DISABLED,
            CameraEventCode.START_FAILED, CameraEventCode.CAMERA_UNAVAILABLE, CameraEventCode.CAMERA_CLOSED)
    }
}


/** Gancho de teste (F6-T06): armado só pelo receiver do source set `debug`. */
object CameraBusyHook {
    @Volatile var busyOnce: Boolean = false
}

/** Gancho de teste (F10-T06): preenchido pela sessão; só o receiver do source set `debug` o chama. */
object ControlsDebugHook {
    @Volatile var apply: ((List<SetItem>) -> Unit)? = null
}
