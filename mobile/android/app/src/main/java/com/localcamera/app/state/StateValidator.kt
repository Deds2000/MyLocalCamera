package com.localcamera.app.state

import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.protocol.decodeControlsCaps
import com.localcamera.app.protocol.VideoState
import org.json.JSONArray
import org.json.JSONObject

/**
 * Caps do aparelho (HELLO `caps`, F6-T01b/D4): câmeras com facing e modos de
 * vídeo (par w×h × lista de fps). Kotlin puro (org.json roda na JVM).
 */
data class CameraCaps(
    val facing: String,
    val modes: List<Mode>,
    /** Controles de câmera anunciados (protocolo 1.2, F10-T03); `null` = sem controles. */
    val controls: CameraControlsCaps? = null,
) {

    /** Modo de vídeo: par w×h e fps suportados. */
    data class Mode(val w: Int, val h: Int, val fps: List<Int>)

    companion object {
        /**
         * Faz o parse do JSON `caps` do HELLO (formato de
         * `CapabilitiesProbe.probe`) em lista pura. JSON malformado ou campo
         * inválido → lista vazia (falha fechada: sem caps o validador rejeita
         * chaves de modo).
         */
        fun parse(capsJson: String): List<CameraCaps> = try {
            val cameras = JSONObject(capsJson).optJSONArray("cameras") ?: JSONArray()
            (0 until cameras.length()).mapNotNull { i ->
                val c = cameras.optJSONObject(i) ?: return@mapNotNull null
                val modesJson = c.optJSONArray("modes") ?: JSONArray()
                CameraCaps(
                    facing = c.optString("facing", ""),
                    modes = (0 until modesJson.length()).mapNotNull { j ->
                        val m = modesJson.optJSONObject(j) ?: return@mapNotNull null
                        val w = m.optInt("w", 0)
                        val h = m.optInt("h", 0)
                        if (w <= 0 || h <= 0) return@mapNotNull null
                        val fpsJson = m.optJSONArray("fps") ?: JSONArray()
                        val fps = (0 until fpsJson.length()).map { fpsJson.optInt(it, 0) }.filter { it > 0 }
                        Mode(w, h, fps)
                    },
                    controls = c.optJSONObject("controls")?.let { runCatching { decodeControlsCaps(it) }.getOrNull() },
                )
            }
        } catch (e: Exception) {
            emptyList()
        }
    }
}

/**
 * Pedido de modo de vídeo de um `SET` inteiro: [base] é o vídeo antes dos itens
 * de vídeo (já com o efeito de uma troca de câmera do mesmo `SET`), [target] é a
 * combinação final e [setsFps] diz se o `SET` traz `video.fps`.
 */
data class VideoTarget(val base: VideoState, val target: VideoState, val setsFps: Boolean)

/** Modo escolhido por [StateValidator.pickNearest]: w×h com um fps concreto. */
data class NearestMode(val w: Int, val h: Int, val fps: Int)

/**
 * Valida chaves de `SET` contra as caps do aparelho (F6-T01b, decisões
 * D3/D4). Os reasons seguem o protocolo 1.1 §9: `unsupported` |
 * `out_of_range` | `busy`. Puro (JVM): nenhum tipo Android. Chave
 * desconhecida devolve `null` (ignorada sem `rejected` — FT-6.04); no-op
 * também devolve `null` (o reducer detecta a igualdade ao aplicar).
 */
class StateValidator(
    private val caps: List<CameraCaps>,
    /** F8-T03: `RECORD_AUDIO` concedida? Sem ela, ligar `audio.enabled` falha (`failed`). */
    private val micAllowed: () -> Boolean = { true },
) {

    /**
     * Checa um item contra o estado atual. `null` = válido (incluindo no-op
     * e chave desconhecida); senão o reason da rejeição. [canChangeCamera]
     * veta troca de `camera.active` (`false` → `busy`).
     */
    fun check(cur: AppState, key: String, value: SetValue, canChangeCamera: (String) -> Boolean): String? =
        check(cur, key, value, canChangeCamera, null)

    /**
     * Sobrecarga com [videoTarget]: as chaves de vídeo são validadas pela
     * combinação final (w,h,fps) do SET (D4 — F6-T01b), não pela chave contra
     * os intermediários. `null` = SET sem itens de vídeo ou algum com tipo/faixa
     * inválida: cada chave de vídeo é validada isoladamente.
     */
    fun check(
        cur: AppState,
        key: String,
        value: SetValue,
        canChangeCamera: (String) -> Boolean,
        videoTarget: VideoTarget?,
    ): String? =
        when (key) {
            "camera.active" -> checkCameraActive(cur, value, canChangeCamera)
            "camera.mode" -> checkCameraMode(cur, value)
            "video.width", "video.height", "video.fps" -> checkVideoMode(cur, key, value, videoTarget)
            "video.bitrateKbps" -> checkBitrate(value)
            "video.bitrateAuto" -> if (value is SetValue.Bool) null else "out_of_range"
            "presentation.mirror.back", "presentation.mirror.front" ->
                if (value is SetValue.Bool) null else "out_of_range"
            "presentation.rotation.back", "presentation.rotation.front" -> checkRotation(value)
            "audio.enabled" -> checkAudioEnabled(cur, value)
            "audio.gain" -> checkAudioGain(value)
            "controls.zoom", "controls.ev", "controls.aeLock", "controls.focus.mode", "controls.focus.tap" ->
                (ControlsValidator.validate(key, value, controlsCaps(cur.camera.active), cur.controls)
                    as? ControlsCheck.Rejected)?.reason
            else -> null // chave desconhecida: ignorada sem rejected (FT-6.04)
        }

    /** (facing, w, h, fps) é um modo anunciado pela câmera de destino? */
    fun modeExists(facing: String, w: Int, h: Int, fps: Int): Boolean =
        camera(facing)?.modes?.any { it.w == w && it.h == h && fps in it.fps } == true

    /**
     * Modo mais próximo da câmera de destino quando o modo atual não existe
     * nela (F6-T01b): mesma proporção (produto cruzado inteiro), maior área
     * ≤ atual; se nenhum, o primeiro da mesma proporção; se nenhum modo tem
     * a proporção, o primeiro da câmera. fps: o atual quando suportado,
     * senão o maior da lista.
     */
    fun pickNearest(facing: String, curW: Int, curH: Int, curFps: Int): NearestMode? {
        val modes = camera(facing)?.modes?.takeIf { it.isNotEmpty() } ?: return null
        val sameAspect = modes.filter { it.w.toLong() * curH == curW.toLong() * it.h }
        val pool = sameAspect.ifEmpty { modes }
        val curArea = curW.toLong() * curH
        val best = pool.filter { it.w.toLong() * it.h <= curArea }
            .maxByOrNull { it.w.toLong() * it.h }
            ?: pool.first()
        val fps = if (curFps in best.fps) curFps else best.fps.maxOrNull() ?: curFps
        return NearestMode(best.w, best.h, fps)
    }

    /** Controles anunciados pela câmera [facing] (`null` = não anunciou). */
    fun controlsCaps(facing: String): CameraControlsCaps? = camera(facing)?.controls

    private fun camera(facing: String): CameraCaps? = caps.firstOrNull { it.facing == facing }

    private fun checkCameraActive(
        cur: AppState,
        value: SetValue,
        canChangeCamera: (String) -> Boolean,
    ): String? {
        val v = (value as? SetValue.Str)?.value ?: return "out_of_range" // tipo errado
        if (v == cur.camera.active) return null // no-op
        if (v != "back" && v != "front") return "out_of_range" // valor de facing inválido
        if (!caps.any { it.facing == v }) return "unsupported" // facing não anunciado
        if (!canChangeCamera(v)) return "busy" // veto da sessão (StreamSession)
        return null
    }

    private fun checkCameraMode(cur: AppState, value: SetValue): String? {
        val v = (value as? SetValue.Str)?.value ?: return "out_of_range"
        if (v == cur.camera.mode || v == "single") return null // no-op
        return "unsupported" // dual → Fase 7; qualquer outro que não single
    }

    private fun checkVideoMode(
        cur: AppState,
        key: String,
        value: SetValue,
        videoTarget: VideoTarget?,
    ): String? {
        val n = (value as? SetValue.IntNum)?.value ?: return "out_of_range" // tipo errado
        if (n !in 1..Int.MAX_VALUE.toLong()) return "out_of_range"
        if (videoTarget == null) {
            val v = cur.video
            val w = if (key == "video.width") n.toInt() else v.width
            val h = if (key == "video.height") n.toInt() else v.height
            val f = if (key == "video.fps") n.toInt() else v.fps
            if (w == v.width && h == v.height && f == v.fps) return null // no-op
            return if (modeExists(cur.camera.active, w, h, f)) null else "out_of_range"
        }
        // D4: a validade é do tuplo final — {1280,720} juntos formam um modo
        // real, ainda que 1280x1080 e 1920x720 não formem. Culpadas (D3):
        // w×h inexistente → as chaves que mudam o vídeo; fps fora do modo →
        // `video.fps`, ou as chaves de resolução se o SET não traz fps.
        val (base, t, setsFps) = videoTarget
        if (t == base) return null // no-op
        val baseValue = when (key) {
            "video.width" -> base.width
            "video.height" -> base.height
            else -> base.fps
        }
        val changesKey = n.toInt() != baseValue
        val modes = camera(cur.camera.active)?.modes.orEmpty()
            .filter { it.w == t.width && it.h == t.height }
        val culpable = when {
            modes.isEmpty() -> changesKey
            modes.any { t.fps in it.fps } -> false
            setsFps -> key == "video.fps"
            else -> changesKey
        }
        return if (culpable) "out_of_range" else null
    }

    /** F8-T03 (D1): boolean; ligar sem permissão de microfone → `failed`. */
    private fun checkAudioEnabled(cur: AppState, value: SetValue): String? {
        val b = (value as? SetValue.Bool)?.value ?: return "out_of_range"
        if (b == cur.audio.enabled) return null // no-op
        return if (b && !micAllowed()) "failed" else null
    }

    /** F8-T03 (D1): número em [0, 2] (inteiro ou decimal). */
    private fun checkAudioGain(value: SetValue): String? {
        val g = when (value) {
            is SetValue.IntNum -> value.value.toDouble()
            is SetValue.FloatNum -> value.value
            else -> return "out_of_range"
        }
        return if (g.isNaN() || g < 0.0 || g > 2.0) "out_of_range" else null
    }

    private fun checkBitrate(value: SetValue): String? {
        val n = (value as? SetValue.IntNum)?.value ?: return "out_of_range"
        return if (n in 2000..20000) null else "out_of_range" // limites inclusivos (UT-6.01)
    }

    private fun checkRotation(value: SetValue): String? {
        val n = (value as? SetValue.IntNum)?.value ?: return "out_of_range"
        return if (n in ROTATIONS) null else "out_of_range"
    }

    private companion object {
        val ROTATIONS = setOf(0L, 90L, 180L, 270L)
    }
}