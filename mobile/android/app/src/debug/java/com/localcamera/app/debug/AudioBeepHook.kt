package com.localcamera.app.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.sin

/**
 * F8-T08: estímulo FÍSICO para o teste ponta a ponta do áudio. Toca bipes no alto-falante do
 * próprio celular (AudioTrack); o microfone real (AudioRecord do app) é quem os grava. Não
 * simula o microfone. Só no source set debug; protegido por android.permission.DUMP (adb shell).
 *
 *   adb shell am broadcast -n com.localcamera.app/com.localcamera.app.debug.AudioBeepHook \
 *       -a com.localcamera.app.debug.AUDIO_BEEP --ei count 30 --ei freq 1000 --ez stop false --es runId abc
 *
 * Extras (todos opcionais): count (1..120, padrão 30 — um bipe por segundo), freq (Hz, padrão 1000),
 * beepMs (padrão 300), volumePct (1..100, padrão 40), runId (eco no log), stop=true (interrompe).
 */
class AudioBeepHook : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.getBooleanExtra("stop", false)) {
            stopRequested.set(true)
            Log.i(TAG, "BEEP_STOP_REQUESTED")
            return
        }
        val count = intent.getIntExtra("count", 30).coerceIn(1, 120)
        val freq = intent.getIntExtra("freq", 1000).coerceIn(100, 4000)
        val beepMs = intent.getIntExtra("beepMs", 300).coerceIn(50, 800)
        val volume = intent.getIntExtra("volumePct", 40).coerceIn(1, 100) / 100f
        val runId = (intent.getStringExtra("runId") ?: "none").take(16)
        if (!running.compareAndSet(false, true)) {
            Log.w(TAG, "BEEP_BUSY runId=$runId")
            return
        }
        stopRequested.set(false)
        // O processo continua vivo pelo serviço em primeiro plano do app; a thread dura ~count s.
        Thread({ play(count, freq, beepMs, volume, runId) }, "audio-beep-hook").start()
    }

    private fun play(count: Int, freq: Int, beepMs: Int, volume: Float, runId: String) {
        var track: AudioTrack? = null
        var played = 0
        try {
            val second = ShortArray(RATE) // 1 s: bipe no começo, resto silêncio
            val beepSamples = RATE * beepMs / 1000
            val fade = RATE / 200 // 5 ms evita clique
            for (i in 0 until beepSamples) {
                val edge = minOf(i, beepSamples - 1 - i)
                val env = if (edge < fade) edge.toFloat() / fade else 1f
                second[i] = (Short.MAX_VALUE * 0.9 * env * sin(2.0 * PI * freq * i / RATE)).toInt().toShort()
            }
            val minBuf = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(RATE)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setBufferSizeInBytes(minBuf * 2)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track.setVolume(volume)
            track.play()
            Log.i(TAG, "BEEP_START runId=$runId count=$count freq=$freq beepMs=$beepMs")
            // write() bloqueante em modo STREAM dá o ritmo de 1 s por bipe.
            while (played < count && !stopRequested.get()) {
                track.write(second, 0, second.size)
                played++
            }
            track.stop()
        } catch (e: Exception) {
            Log.e(TAG, "BEEP_ERROR runId=$runId type=${e.javaClass.simpleName}")
        } finally {
            try { track?.release() } catch (_: Exception) {}
            running.set(false)
            Log.i(TAG, "BEEP_DONE runId=$runId played=$played")
        }
    }

    private companion object {
        const val TAG = "AudioBeepHook"
        const val RATE = 48_000
        val running = AtomicBoolean(false)
        val stopRequested = AtomicBoolean(false)
    }
}
