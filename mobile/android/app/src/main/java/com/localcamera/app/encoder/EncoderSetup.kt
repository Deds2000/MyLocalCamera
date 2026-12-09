package com.localcamera.app.encoder

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.util.Log

/**
 * Escolha e configuração do codec para o [VideoEncoder] (cartão F2-T08):
 * enumeração via `MediaCodecList` (**sem nome fixo**), fallback
 * perfil (High → Main → Baseline, por capability) × `KEY_LOW_LATENCY`
 * (try/ignore — G781B rejeita); CBR é apenas solicitado quando aceito pelo
 * codec, sem garantia de bitrate constante.
 * Separado da classe para manter o [VideoEncoder] dentro do limite de linhas.
 */

/** `MimeTypes.VIDEO_AVC` (classe removida dos stubs a partir da API 34). */
internal const val MIME_AVC = "video/avc"

/** Tag de log comum (classe + configuração). */
internal const val LOG_TAG = "VideoEncoder"

// Chaves/parâmetros ausentes dos stubs públicos (android.jar 34+); valores
// da fonte AOSP (frameworks/av) e receita validada no spike S3 (aparelho):
internal const val KEY_BITRATE_MODE = "bitrate-mode"
internal const val PRIORITY_REAL_TIME = 0 // = CodecCapabilities.PRIORITY_REAL_TIME

/** MediaFormat.KEY_MAX_B_FRAMES foi adicionado na API 29; 0 proíbe B-frames. */
internal fun supportsMaxBFrames(apiLevel: Int): Boolean = apiLevel >= 29

/** MediaFormat.KEY_LOW_LATENCY foi adicionado na API 30. */
internal fun supportsLowLatency(apiLevel: Int): Boolean = apiLevel >= Build.VERSION_CODES.R

/** MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES foi adicionado na API 29. */
internal fun supportsPrependHeaderToSyncFrames(apiLevel: Int): Boolean = apiLevel >= Build.VERSION_CODES.Q

/**
 * Enumera os encoders H.264 do aparelho: devolve [candidates] (para
 * [pickEncoder]) e as capacidades completas (para o log de diagnóstico).
 */
internal fun scanEncoders(
    cfg: EncoderConfig,
): Pair<List<EncoderCandidate>, Map<String, MediaCodecInfo.CodecCapabilities>> {
    val infos = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
    val candidates = ArrayList<EncoderCandidate>()
    val capsMap = HashMap<String, MediaCodecInfo.CodecCapabilities>()
    for (i in infos) {
        if (!i.isEncoder) continue
        // `getCapabilitiesForType` LANÇA (IllegalArgumentException) para codec
        // sem o mime — não devolve null; envelopa e segue.
        val caps = try { i.getCapabilitiesForType(MIME_AVC) } catch (e: IllegalArgumentException) { null } ?: continue
        capsMap[i.name] = caps
        candidates += EncoderCandidate(
            name = i.name,
            canEncode = caps.isFormatSupported(probeFormat(cfg)),
            supportedProfiles = (caps.profileLevels ?: emptyArray()).map { it.profile },
            // Input surface obrigatória (câmera → inputSurface). Não existe
            // constante FEATURE_INPUT_SURFACE na API (conf. AOSP main/8.1):
            // o framework permite `createInputSurface()` só quando o formato
            // de superfície está nos formatos de entrada do codec.
            supportsInputSurface = (caps.colorFormats ?: IntArray(0))
                .contains(MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface),
        )
    }
    return candidates to capsMap
}

/** Formato de sondagem (`isFormatSupported`): resolução/fps/bitrate pedidos. */
internal fun probeFormat(cfg: EncoderConfig): MediaFormat {
    val fmt = MediaFormat.createVideoFormat(MIME_AVC, cfg.width, cfg.height)
    fmt.setInteger(MediaFormat.KEY_BIT_RATE, cfg.bitrateKbps * 1000)
    fmt.setInteger(MediaFormat.KEY_FRAME_RATE, cfg.fps)
    return fmt
}

/** Perfis aceitos pela capability, na ordem preferida; `null` = sem KEY_PROFILE. */
internal fun profileAttempts(supported: List<Int>): List<Int?> =
    H264Profile.preferred.filter { wanted ->
        H264Profile.acceptedFor(wanted).any { supported.contains(it) }
    } + null

internal data class CodecConfiguration(
    val profile: Int?,
    val lowLatency: Boolean,
    val bFramesDisabled: Boolean,
)

/** Tenta perfil, B-frames=0, lowLatency e CBR; devolve a combinação aceita. */
internal fun configureCodec(
    c: MediaCodec,
    cfg: EncoderConfig,
    profiles: List<Int?>,
): CodecConfiguration {
    val lowLatencyOptions = if (supportsLowLatency(Build.VERSION.SDK_INT)) listOf(true, false) else listOf(false)
    val bFrameOptions = if (supportsMaxBFrames(Build.VERSION.SDK_INT)) listOf(0, null) else listOf(null)
    for (p in profiles) {
        for (maxBFrames in bFrameOptions) {
            for (lowLatency in lowLatencyOptions) {
                if (tryConfigure(c, cfg, p, lowLatency, maxBFrames = maxBFrames)) {
                    return CodecConfiguration(p, lowLatency, maxBFrames == 0)
                }
            }
        }
    }
    // Último recurso: sem a chave "bitrate-mode" (encoder que a rejeite).
    val last = profiles.lastOrNull()
    if (tryConfigure(c, cfg, last, lowLatency = false, cbr = false)) {
        return CodecConfiguration(last, lowLatency = false, bFramesDisabled = false)
    }
    throw IllegalStateException("encoder ${c.name} rejeitou todas as configurações")
}

internal fun tryConfigure(
    c: MediaCodec,
    cfg: EncoderConfig,
    profile: Int?,
    lowLatency: Boolean,
    cbr: Boolean = true,
    maxBFrames: Int? = null,
): Boolean {
    try {
        // `inputSurface=null` no configure: a superfície de entrada é criada com
        // `createInputSurface()` **depois** (javadoc AOSP 13: só entre configure
        // e start; receita validada no spike S3). O formato já traz
        // KEY_COLOR_FORMAT=COLOR_FormatSurface, que habilita a superfície.
        c.configure(
            buildFormat(cfg, profile, lowLatency, cbr, maxBFrames),
            null,
            null,
            MediaCodec.CONFIGURE_FLAG_ENCODE,
        )
        Log.i(LOG_TAG, "configure aceito: cbrSolicitado=$cbr bitrateSolicitado=${cfg.bitrateKbps * 1000}bps")
        return true
    } catch (t: IllegalArgumentException) {
        Log.w(
            LOG_TAG,
            "configure rejeitado (profile=${profile?.let(H264Profile::name) ?: "any"}, " +
                "maxBFrames=$maxBFrames, lowLatency=$lowLatency, cbr=$cbr): ${t.message}",
        )
        return false
    } catch (e: MediaCodec.CodecException) {
        Log.w(
            LOG_TAG,
            "configure falhou no codec (profile=${profile?.let(H264Profile::name) ?: "any"}, " +
                "maxBFrames=$maxBFrames, lowLatency=$lowLatency, cbr=$cbr): ${e.message}",
        )
        return false
    }
}

/** Formato do encoder: CBR 8 Mbps padrão do cartão, tempo real, sem B-frames. */
internal fun buildFormat(
    cfg: EncoderConfig,
    profile: Int?,
    lowLatency: Boolean,
    cbr: Boolean,
    maxBFrames: Int? = null,
): MediaFormat {
    val fmt = MediaFormat.createVideoFormat(MIME_AVC, cfg.width, cfg.height)
    fmt.setInteger(MediaFormat.KEY_BIT_RATE, cfg.bitrateKbps * 1000)
    if (cbr) {
        // "bitrate-mode": CBR pelo valor de EncoderCapabilities (receta do S3).
        fmt.setInteger(KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
    }
    fmt.setInteger(MediaFormat.KEY_FRAME_RATE, cfg.fps)
    fmt.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, cfg.keyframeIntervalS)
    fmt.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
    fmt.setInteger(MediaFormat.KEY_PRIORITY, PRIORITY_REAL_TIME) // tempo real (cartão)
    if (maxBFrames != null && supportsMaxBFrames(Build.VERSION.SDK_INT)) {
        fmt.setInteger(MediaFormat.KEY_MAX_B_FRAMES, maxBFrames)
    }
    // `MediaFormat` só tem setInteger: os flags booleanos usam 1 (convenção AOSP).
    if (supportsPrependHeaderToSyncFrames(Build.VERSION.SDK_INT)) {
        fmt.setInteger(MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES, 1)
    }
    if (profile != null) fmt.setInteger(MediaFormat.KEY_PROFILE, profile)
    if (lowLatency && supportsLowLatency(Build.VERSION.SDK_INT)) fmt.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
    return fmt
}

/** Níveis suportados pelo perfil escolhido (diagnóstico; valor bruto, como no S3). */
internal fun levelsFor(caps: MediaCodecInfo.CodecCapabilities?, profile: Int?): String {
    if (profile == null || caps == null) return "n/a"
    val accepted = H264Profile.acceptedFor(profile)
    val levels = caps.profileLevels
        ?.filter { it.profile in accepted }
        ?.map { it.level }
        ?.distinct()
        ?: emptyList()
    return levels.joinToString(",")
}
