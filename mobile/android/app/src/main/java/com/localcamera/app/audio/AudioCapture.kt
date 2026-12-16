package com.localcamera.app.audio

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaRecorder
import android.os.Process
import android.util.Log

/** Bloco de PCM capturado: [ptsUs] = relógio do vídeo (`System.nanoTime()/1000`) da 1ª amostra. */
class AudioBlock(val ptsUs: Long, val pcm: ByteArray)

/** Códigos de erro de áudio (estáveis; a UI traduz — F8-T03). */
object AudioErrorCodes {
    const val MIC_DENIED = "mic_denied"
    const val CAPTURE_FAILED = "capture_failed"
}

/**
 * Captura do microfone (F8-T03, D2): `AudioRecord` fonte `MIC`, 48 kHz mono
 * PCM16, blocos de 10 ms (960 bytes) lidos numa thread de prioridade de áudio.
 *
 * - `ptsUs` no **mesmo relógio do vídeo** (`System.nanoTime()/1000`, que no
 *   Android é CLOCK_MONOTONIC): âncora de `AudioRecord.getTimestamp(...,
 *   TIMEBASE_MONOTONIC)` + índice de quadros; sem âncora, `agora − duração`.
 * - [start]/[stop] idempotentes; [stop] espera a thread e **libera** o
 *   `AudioRecord` (some o indicador de microfone).
 * - `ERROR_DEAD_OBJECT` → recria até [MAX_RECREATE] vezes; depois [onError]
 *   `capture_failed`. `SecurityException` → `mic_denied`.
 * - O PCM nunca vai a log.
 */
class AudioCapture(
    private val onBlock: (AudioBlock) -> Unit,
    private val onError: (String) -> Unit,
    private val log: (String) -> Unit = { Log.i(TAG, it) },
    private val nanoTime: () -> Long = System::nanoTime,
) {
    @Volatile private var thread: Thread? = null
    @Volatile private var running = false

    @Synchronized
    fun start() {
        if (running) return
        running = true
        val t = Thread({ runLoop() }, "lc-audio-capture")
        thread = t
        t.start()
    }

    /** Para e libera o recurso (idempotente; espera até ~1 s pela thread). */
    fun stop() {
        val t: Thread?
        synchronized(this) {
            if (!running && thread == null) return
            running = false
            t = thread
            thread = null
        }
        if (t != null && t !== Thread.currentThread()) {
            runCatching { t.join(JOIN_MS) }
        }
    }

    private fun runLoop() {
        runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO) }
        var recreated = 0
        while (running) {
            val rec = try {
                open()
            } catch (e: SecurityException) {
                log("microfone negado (SecurityException)")
                fail(AudioErrorCodes.MIC_DENIED)
                return
            } catch (e: Exception) {
                log("AudioRecord não abriu (${e.javaClass.simpleName})")
                fail(AudioErrorCodes.CAPTURE_FAILED)
                return
            }
            if (rec == null) {
                fail(AudioErrorCodes.CAPTURE_FAILED)
                return
            }
            val dead = try {
                pump(rec)
            } finally {
                runCatching { rec.stop() }
                rec.release()
            }
            if (!dead) return // parada normal
            if (++recreated > MAX_RECREATE) {
                log("AudioRecord morto $recreated vezes; desistindo")
                fail(AudioErrorCodes.CAPTURE_FAILED)
                return
            }
            log("AudioRecord morto; recriando ($recreated/$MAX_RECREATE)")
        }
    }

    private fun fail(code: String) {
        running = false
        onError(code)
    }

    // RECORD_AUDIO: o AudioPipeline só inicia a captura com a permissão
    // concedida, e o único chamador (runLoop) trata SecurityException como
    // `mic_denied`. O lint não enxerga o tratamento fora deste método.
    @SuppressLint("MissingPermission")
    private fun open(): AudioRecord? {
        val min = AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) return null // ERROR / ERROR_BAD_VALUE
        val size = maxOf(min, BLOCK_BYTES * BUFFER_BLOCKS)
        val rec = AudioRecord(
            MediaRecorder.AudioSource.MIC, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT, size,
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            return null
        }
        rec.startRecording()
        if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            rec.release()
            return null
        }
        return rec
    }

    /** Lê blocos até parar. `true` = `ERROR_DEAD_OBJECT` (recriar). */
    private fun pump(rec: AudioRecord): Boolean {
        val anchor = AudioTimestamp()
        var frames = 0L // quadros (amostras mono) lidos desde o início
        var base: Long? = null // nanoTime do quadro 0, da âncora
        var nextAnchorAtBlock = 0
        var block = 0
        while (running) {
            val buf = ByteArray(BLOCK_BYTES)
            var got = 0
            while (got < BLOCK_BYTES && running) {
                val n = rec.read(buf, got, BLOCK_BYTES - got)
                if (n == AudioRecord.ERROR_DEAD_OBJECT) return true
                if (n < 0) { // ERROR / ERROR_BAD_VALUE / ERROR_INVALID_OPERATION
                    log("AudioRecord.read erro=$n")
                    fail(AudioErrorCodes.CAPTURE_FAILED)
                    return false
                }
                got += n
            }
            if (got < BLOCK_BYTES) return false // parado no meio do bloco
            val now = nanoTime()
            if (block >= nextAnchorAtBlock) {
                nextAnchorAtBlock = block + ANCHOR_EVERY_BLOCKS
                if (rec.getTimestamp(anchor, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) {
                    base = anchor.nanoTime - anchor.framePosition * NS_PER_S / SAMPLE_RATE
                }
            }
            val ptsUs = blockPtsUs(base, frames, now)
            frames += BLOCK_FRAMES
            block++
            onBlock(AudioBlock(ptsUs, buf))
        }
        return false
    }

    companion object {
        private const val TAG = "AudioCapture"
        const val SAMPLE_RATE = 48_000
        const val BLOCK_FRAMES = 480 // 10 ms
        const val BLOCK_BYTES = BLOCK_FRAMES * 2 // 960
        private const val BUFFER_BLOCKS = 8
        private const val MAX_RECREATE = 3
        private const val ANCHOR_EVERY_BLOCKS = 100 // ~1 s
        private const val JOIN_MS = 1000L
        private const val NS_PER_S = 1_000_000_000L

        /**
         * `ptsUs` da 1ª amostra do bloco cujo índice de quadro é [frameIndex]:
         * com âncora ([baseNs] = nanoTime do quadro 0) é exato; sem, o instante
         * de leitura menos a duração do bloco (fallback do cartão, D2).
         */
        fun blockPtsUs(baseNs: Long?, frameIndex: Long, nowNs: Long): Long {
            val ns = if (baseNs != null) {
                baseNs + frameIndex * NS_PER_S / SAMPLE_RATE
            } else {
                nowNs - BLOCK_FRAMES * NS_PER_S / SAMPLE_RATE
            }
            return ns / 1000
        }
    }
}
