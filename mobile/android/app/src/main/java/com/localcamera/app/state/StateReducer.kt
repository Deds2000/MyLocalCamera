package com.localcamera.app.state

import android.util.Log
import com.localcamera.app.protocol.AudioState
import com.localcamera.app.protocol.CameraState
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.CodecError
import com.localcamera.app.protocol.ControlsState
import com.localcamera.app.protocol.FocusState
import com.localcamera.app.protocol.Presentation
import com.localcamera.app.protocol.Rejected
import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetPayload
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.protocol.Sides
import com.localcamera.app.protocol.VideoState
import com.localcamera.app.protocol.decodeSet
import org.json.JSONObject

/**
 * Estado compartilhado da Fase 2 — o celular é o dono (protocolo §9).
 * Reaproveita os tipos do modelo do F2-T04 (mesmos nomes de campo dos
 * vetores); aqui os sub-estados são sempre presentes (não nulos).
 * [rev] começa em 1 e incrementa a cada mudança aplicada.
 */
data class AppState(
    val rev: Long,
    val camera: CameraState,
    val video: VideoState,
    val presentation: Presentation,
    val audio: AudioState,
    /** F10-T03: controles por câmera (`back`/`front`); o `STATE` leva só os da câmera ativa. */
    val controlsByCamera: Map<String, ControlsState> = emptyMap(),
) {
    /** Controles da câmera ativa (padrões se ainda não inicializados). */
    val controls: ControlsState get() = controlsByCamera[camera.active] ?: ControlsState()

    fun withControls(c: ControlsState): AppState = copy(controlsByCamera = controlsByCamera + (camera.active to c))

    companion object {
        /** Estado canônico 1.1: vetor `state_basic` (1.0) + `video.bitrateAuto`. */
        fun initial(): AppState = AppState(
            rev = 1,
            camera = CameraState(mode = "single", active = "back"),
            video = VideoState(width = 1920, height = 1080, fps = 30, bitrateKbps = 8000),
            presentation = Presentation(
                mirror = Sides(back = false, front = false),
                rotation = Sides(back = 0, front = 0),
            ),
            audio = AudioState(enabled = true, gain = 1.0),
            controlsByCamera = ControlsReducer.initial(emptyMap()) { null },
        )
    }
}

/**
 * Reducer único de mudanças de estado (protocolo §9 + F6-T01b): mudanças da
 * UI do celular e `SET`s do PC passam pelo mesmo caminho ([applyLocal]). A
 * validação contra as caps do aparelho é do [StateValidator]; a lista é
 * atômica (D3): qualquer chave inválida descarta tudo e [ReducerResult.rejected]
 * lista só as culpadas; rejeição pura NÃO incrementa `rev` (D2). Chave
 * desconhecida é ignorada sem `rejected` (FT-6.04). Puro (sem I/O): quem
 * chama (StreamSession) envia `STATE` com [stateJson] após mudança ou rejeição.
 */
class StateReducer(
    /**
     * Vídeo inicial anunciado (default do cartão: 1080p30). A sessão (F2-T12)
     * passa o modo efetivamente selecionado pela sonda, para o `STREAM_CONFIG`
     * anunciar o que roda no encoder (decisão 2026-11-02).
     */
    initialVideo: VideoState = VideoState(width = 1920, height = 1080, fps = 30, bitrateKbps = 8000),
    /**
     * Caps do aparelho (HELLO `caps`): validam `camera.active` e os modos de
     * vídeo (F6-T01b, D4). Vazia → chaves de modo são rejeitadas (falha
     * fechada). O `videoModeLocked` antigo saiu: a trava agora é a validação
     * por caps + o [CaptureChange] que o F6-T02 consome (D5).
     */
    caps: List<CameraCaps> = emptyList(),
    /** Câmera com que a sessão começa (F6-T10: a última usada). */
    initialCamera: String = "back",
    /** F8-T03: `audio.enabled` inicial (padrão ligado; a sessão passa `false` sem microfone). */
    initialAudioEnabled: Boolean = true,
    /** F8-T03: `RECORD_AUDIO` concedida? Valida `audio.enabled = true` (`failed` sem ela). */
    micAllowed: () -> Boolean = { true },
    /** F10-T03: zoom/EV salvos por câmera (`stream-prefs.json`); vazio = padrões (zoom 1,0; EV 0). */
    initialControls: Map<String, ControlsMemory> = emptyMap(),
    private val log: (String) -> Unit = { msg -> Log.d(TAG, msg) },
) {
    /** Estado atual; cada mudança devolve uma cópia (nunca muta no lugar). */
    var state: AppState = AppState.initial().let {
        it.copy(
            video = initialVideo,
            camera = it.camera.copy(active = initialCamera),
            audio = it.audio.copy(enabled = initialAudioEnabled),
            controlsByCamera = ControlsReducer.initial(initialControls) { f -> caps.firstOrNull { c -> c.facing == f }?.controls },
        )
    }
        private set

    private val validator = StateValidator(caps, micAllowed)

    /** Zoom/EV atuais por câmera, para persistir (aeLock e foco nunca são salvos). */
    fun controlsMemory(): Map<String, ControlsMemory> = ControlsReducer.memory(state)

    /**
     * Veto de troca de `camera.active` (StreamSession: a câmera de destino
     * precisa suportar o modo atual). `null` (testes puros) permite.
     * `false` → reason `busy` (F6-T01b).
     */
    var canChangeCamera: ((String) -> Boolean)? = null

    /**
     * Mudança aplicada de `presentation.rotation` → nova rotação (0/90/180/270)
     * da câmera ativa. Independente da orientação física que vai no STREAM_CONFIG.
     */
    var onRotation: ((Int) -> Unit)? = null

    /**
     * Aplica um `SET` (PC→celular): `{key,value}` ou lista de pares
     * (decodificação via `Messages` do F2-T04). Delega a [applyLocal] com os
     * itens decodificados; JSON malformado → mesmo estado, sem exceção.
     */
    @Synchronized
    fun applySet(json: String): ReducerResult {
        val items: List<SetItem> = try {
            when (val p = decodeSet(json.toByteArray(Charsets.UTF_8))) {
                is SetPayload.One -> listOf(p.item)
                is SetPayload.Many -> p.items
            }
        } catch (e: CodecError) {
            log("SET inválido ignorado (${e.kind})")
            return ReducerResult(state, false, emptyList(), null)
        }
        return applyLocal(items)
    }

    /**
     * Caminho único (PC via [applySet] e UI do celular): avalia TODOS os itens
     * sobre uma cópia de trabalho; se qualquer um for inválido, a cópia é
     * descartada e [ReducerResult.rejected] lista só as culpadas (D3 —
     * atômico). Se todos forem válidos e algo mudou, `rev` incrementa uma
     * única vez. Chave desconhecida é ignorada sem `rejected` (FT-6.04).
     */
    @Synchronized
    fun applyLocal(items: List<SetItem>): ReducerResult {
        if (items.isEmpty()) return ReducerResult(state, false, emptyList(), null)
        val veto: (String) -> Boolean = { target -> canChangeCamera?.invoke(target) ?: true }
        var next = state
        var capture: CaptureChange? = null
        val rejected = mutableListOf<Rejected>()
        val effects = mutableListOf<ControlsEffect>()
        fun step(item: SetItem, videoTarget: VideoTarget?) {
            val reason = validator.check(next, item.key, item.value, veto, videoTarget)
            if (reason != null) {
                rejected += Rejected(item.key, reason)
                log("SET rejeitado '${item.key}': $reason")
                return
            }
            if (item.key.startsWith("controls.")) {
                val c = ControlsReducer.apply(next, item.key, item.value.normalizedControl(next, item.key), validator.controlsCaps(next.camera.active))
                next = c.state
                c.effect?.let { effects += it }
                return
            }
            val applied = applyOne(next, item.key, item.value) ?: return // no-op
            next = applied.first
            if (applied.second != null) capture = applied.second
        }
        // A troca de câmera vai primeiro, qualquer que seja a posição na lista:
        // ela pode mudar o modo (pickNearest), e a combinação de vídeo do SET
        // tem de ser validada sobre o modo e as caps que vão valer de fato.
        val (cameraItems, otherItems) = items.partition { it.key == "camera.active" }
        cameraItems.forEach { step(it, null) }
        val videoTarget = videoTarget(next.video, otherItems)
        otherItems.forEach { step(it, videoTarget) }
        if (rejected.isNotEmpty()) {
            return ReducerResult(state, false, rejected, null) // atômico: descarta a cópia (D3)
        }
        // Por valor: uma lista que se anula não incrementa `rev` (D2).
        // Ação `focus.tap` executa mesmo sem mudar o estado; os demais efeitos só com mudança.
        if (next == state) {
            return ReducerResult(state, false, emptyList(), null, effects.filterIsInstance<ControlsEffect.FocusTap>())
        }

        next = next.copy(rev = next.rev + 1)
        val oldRot = state.presentation.rotation.of(state.camera.active)
        val newRot = next.presentation.rotation.of(next.camera.active)
        if (newRot != oldRot) onRotation?.invoke(newRot)
        state = next
        return ReducerResult(next, true, emptyList(), capture, effects)
    }

    /** Valor normalizado (zoom/EV ao passo) de um item `controls.*` já validado. */
    private fun SetValue.normalizedControl(cur: AppState, key: String): SetValue =
        (ControlsValidator.validate(key, this, validator.controlsCaps(cur.camera.active), cur.controls)
            as? ControlsCheck.Ok)?.value ?: this

    /** Controles anunciados pela câmera [facing] (`null` = não anunciou). */
    fun controlsCaps(facing: String): CameraControlsCaps? = validator.controlsCaps(facing)

    /**
     * F10-T06..T08: o backend informa o resultado real (lente atual, foco, zoom/EV/`aeLock`
     * efetivos). Aplica só o que mudou; [failed] = chaves recusadas pela câmera (`rejected failed`,
     * com o valor real já restaurado). Devolve resultado com `rev` incrementado se algo mudou
     * (a sessão envia o `STATE`).
     */
    @Synchronized
    fun reportBackend(
        lens: String? = null,
        focus: FocusState? = null,
        zoom: Double? = null,
        ev: Double? = null,
        aeLock: Boolean? = null,
        failed: List<String> = emptyList(),
    ): ReducerResult {
        val c = state.controls
        val n = c.copy(
            lens = lens ?: c.lens, focus = focus ?: c.focus,
            zoom = zoom ?: c.zoom, ev = ev ?: c.ev, aeLock = aeLock ?: c.aeLock,
        )
        val rejected = failed.map { Rejected(it, "failed") }
        if (n == c) return ReducerResult(state, false, rejected, null)
        state = state.withControls(n).let { it.copy(rev = it.rev + 1) }
        return ReducerResult(state, true, rejected, null)
    }

    /**
     * Combinação final (w,h,fps) dos itens de vídeo sobre [base] (D4). `null`
     * sem itens de vídeo ou com algum de tipo/faixa inválida.
     */
    private fun videoTarget(base: VideoState, items: List<SetItem>): VideoTarget? {
        var target = base
        var any = false
        var setsFps = false
        for (item in items) {
            if (item.key != "video.width" && item.key != "video.height" && item.key != "video.fps") continue
            val n = (item.value as? SetValue.IntNum)?.value
            if (n == null || n !in 1..Int.MAX_VALUE.toLong()) return null
            any = true
            target = when (item.key) {
                "video.width" -> target.copy(width = n.toInt())
                "video.height" -> target.copy(height = n.toInt())
                else -> target.copy(fps = n.toInt()).also { setsFps = true }
            }
        }
        return if (any) VideoTarget(base, target, setsFps) else null
    }

    /**
     * F6-T02 (D5): a reconfiguração de captura **falhou** — restaura a
     * configuração anterior (`prev`: facing/w/h/fps que o hardware rodava),
     * incrementa `rev` uma única vez e devolve resultado com
     * `rejected = [{key, "failed"}]` (quem chama envia o `STATE` com ele).
     * [captureChange] é `null`: o hardware já foi restaurado pelo
     * `CaptureReconfigurator` (não re-dispara). Ignora o [StateValidator] e
     * o veto `canChangeCamera` — restaurar config anterior válida não é
     * pedido novo. Apresentação e bitrate não mudam.
     */
    @Synchronized
    fun revertCapture(prev: CaptureChange, key: String): ReducerResult {
        var next = state.copy(
            camera = state.camera.copy(active = prev.facing),
            video = state.video.copy(width = prev.width, height = prev.height, fps = prev.fps),
            controlsByCamera = ControlsReducer.onCameraSwitch(state, prev.facing, validator.controlsCaps(prev.facing)),
        )
        val oldRot = state.presentation.rotation.of(state.camera.active)
        val newRot = next.presentation.rotation.of(next.camera.active)
        if (newRot != oldRot) onRotation?.invoke(newRot)
        next = next.copy(rev = next.rev + 1)
        state = next
        return ReducerResult(next, true, listOf(Rejected(key, "failed")), null)
    }

    /**
     * `STATE` no formato canônico 1.1: o vetor `state_basic` (1.0) +
     * `video.bitrateAuto` (sempre anunciado) + `rejected` **só** quando a
     * lista não estiver vazia (protocolo 1.1 §9). `gain` sempre com decimal.
     * Construído por mão porque o `JSONObject` do org.json não preserva
     * ordem de inserção.
     */
    fun stateJson(rejected: List<Rejected> = emptyList()): String = buildString {
        append("{\"rev\":").append(state.rev)
        append(",\"camera\":{\"mode\":").append(JSONObject.quote(state.camera.mode))
        append(",\"active\":").append(JSONObject.quote(state.camera.active)).append('}')
        append(",\"video\":{\"width\":").append(state.video.width)
        append(",\"height\":").append(state.video.height)
        append(",\"fps\":").append(state.video.fps)
        append(",\"bitrateKbps\":").append(state.video.bitrateKbps)
        append(",\"bitrateAuto\":").append(state.video.bitrateAuto).append('}')
        append(",\"presentation\":{\"mirror\":{\"back\":").append(state.presentation.mirror.back)
        append(",\"front\":").append(state.presentation.mirror.front)
        append("},\"rotation\":{\"back\":").append(state.presentation.rotation.back)
        append(",\"front\":").append(state.presentation.rotation.front).append("}}")
        append(",\"audio\":{\"enabled\":").append(state.audio.enabled)
        append(",\"gain\":").append(state.audio.gain.toString()).append('}')
        // 1.2: `controls` só se a câmera ativa anunciou controles (peer 1.1 não vê o campo).
        if (validator.controlsCaps(state.camera.active) != null) {
            append(",\"controls\":").append(ControlsReducer.json(state.controls))
        }
        if (rejected.isNotEmpty()) {
            append(",\"rejected\":[")
            rejected.forEachIndexed { i, r ->
                if (i > 0) append(',')
                append("{\"key\":").append(JSONObject.quote(r.key))
                append(",\"reason\":").append(JSONObject.quote(r.reason)).append('}')
            }
            append(']')
        }
        append('}')
    }

    // ------------------------------ aplicação ------------------------------

    /**
     * Aplica um item já validado pelo [StateValidator.check]. `null` = no-op
     * (valor igual ao atual). Em `camera.active`, se o modo atual não existir
     * na câmera de destino, escolhe o modo mais próximo (F6-T01b) **no mesmo
     * rev**; [CaptureChange] sai não nulo quando câmera/resolução/fps mudam
     * (o F6-T02 consome com debounce — D5).
     */
    private fun applyOne(
        cur: AppState,
        key: String,
        value: SetValue,
    ): Pair<AppState, CaptureChange?>? =
        when (key) {
            "camera.active" -> {
                val target = (value as SetValue.Str).value
                if (target == cur.camera.active) null
                else {
                    var video = cur.video
                    if (!validator.modeExists(target, video.width, video.height, video.fps)) {
                        validator.pickNearest(target, video.width, video.height, video.fps)?.let { m ->
                            video = VideoState(m.w, m.h, m.fps, video.bitrateKbps, video.bitrateAuto)
                        }
                    }
                    cur.copy(
                        camera = cur.camera.copy(active = target),
                        video = video,
                        controlsByCamera = ControlsReducer.onCameraSwitch(cur, target, validator.controlsCaps(target)),
                    ) to
                        CaptureChange(target, video.width, video.height, video.fps)
                }
            }
            "video.width", "video.height", "video.fps" -> {
                val n = (value as SetValue.IntNum).value.toInt()
                val nv = when (key) {
                    "video.width" -> cur.video.copy(width = n)
                    "video.height" -> cur.video.copy(height = n)
                    else -> cur.video.copy(fps = n)
                }
                if (nv == cur.video) null
                else cur.copy(video = nv) to CaptureChange(cur.camera.active, nv.width, nv.height, nv.fps)
            }
            "video.bitrateKbps" -> {
                val n = (value as SetValue.IntNum).value.toInt()
                val nv = cur.video.copy(bitrateKbps = n)
                if (nv == cur.video) null else cur.copy(video = nv) to null
            }
            "video.bitrateAuto" -> {
                val b = (value as SetValue.Bool).value
                val nv = cur.video.copy(bitrateAuto = b)
                if (nv == cur.video) null else cur.copy(video = nv) to null
            }
            "presentation.mirror.back" -> mirror(cur, value, back = true)
            "presentation.mirror.front" -> mirror(cur, value, back = false)
            "presentation.rotation.back" -> rotation(cur, value, back = true)
            "presentation.rotation.front" -> rotation(cur, value, back = false)
            "audio.enabled" -> {
                val b = (value as SetValue.Bool).value
                if (b == cur.audio.enabled) null else cur.copy(audio = cur.audio.copy(enabled = b)) to null
            }
            "audio.gain" -> {
                val g = when (value) {
                    is SetValue.IntNum -> value.value.toDouble()
                    is SetValue.FloatNum -> value.value
                    else -> return null
                }
                if (g == cur.audio.gain) null else cur.copy(audio = cur.audio.copy(gain = g)) to null
            }
            // `camera.mode` "single" (no-op) e chaves desconhecidas: o
            // validador já decidiu; aqui não há nada a aplicar.
            else -> null
        }

    private fun mirror(cur: AppState, value: SetValue, back: Boolean): Pair<AppState, CaptureChange?>? {
        val b = (value as SetValue.Bool).value
        val m = cur.presentation.mirror
        if (b == (if (back) m.back else m.front)) return null
        val nm = Sides(if (back) b else m.back, if (back) m.front else b)
        return cur.copy(presentation = cur.presentation.copy(mirror = nm)) to null
    }

    private fun rotation(cur: AppState, value: SetValue, back: Boolean): Pair<AppState, CaptureChange?>? {
        val n = (value as SetValue.IntNum).value.toInt()
        if (n !in ROTATIONS) return null
        val r = cur.presentation.rotation
        if (n == (if (back) r.back else r.front)) return null
        val nr = Sides(if (back) n else r.back, if (back) r.front else n)
        return cur.copy(presentation = cur.presentation.copy(rotation = nr)) to null
    }

    private companion object {
        private const val TAG = "StateReducer"
        private val ROTATIONS = setOf(0, 90, 180, 270)
    }
}
