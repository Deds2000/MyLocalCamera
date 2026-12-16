package com.localcamera.app.service

import android.util.Log
import com.localcamera.app.audio.AudioCapture
import com.localcamera.app.audio.AudioErrorCodes
import com.localcamera.app.net.AudioConnection
import com.localcamera.app.net.AudioQueue
import java.net.InetSocketAddress
import java.net.Socket

/**
 * Orquestra captura + fila + socket de áudio de uma [StreamSession] (F8-T03).
 *
 * Roda quando **tudo** vale: `audio.enabled`, sessão com `WELCOME`, permissão
 * de microfone e app visível (a captura só (re)inicia com o app visível — D7).
 * Desligar (ou perder a sessão) para a captura (some o indicador) e fecha o
 * socket com `BYE`; ligar de novo cria captura/fila/conexão novas (novo
 * ticket por `AUDIO_TICKET_REQUEST`). Nada aqui toca o vídeo: erros viram só
 * [onError] (código). Todos os métodos são seguros entre threads.
 */
internal class AudioPipeline(
    private val socketFactory: () -> Socket,
    private val requestTicket: () -> Unit,
    private val micGranted: () -> Boolean,
    private val visible: () -> Boolean,
    private val onError: (String) -> Unit,
    private val log: (String) -> Unit = { Log.i(TAG, it) },
    private val nowMs: () -> Long = System::currentTimeMillis,
) {
    private var enabled = true
    private var sessionId: String? = null
    private var remote: InetSocketAddress? = null
    private var pendingTicket: String? = null
    private var pendingAtMs = 0L
    private var deniedReported = false

    private var capture: AudioCapture? = null
    private var conn: AudioConnection? = null
    @Volatile private var captureFailed = false

    /** `true` com captura e socket em execução. */
    @get:Synchronized val isRunning: Boolean get() = conn != null

    /** `WELCOME` do principal (novo `sessionId`): reinicia o áudio. */
    @Synchronized
    fun onWelcome(sessionId: String, remote: InetSocketAddress) {
        stopRun()
        this.sessionId = sessionId
        this.remote = remote
        pendingTicket = null
        update()
    }

    /** Ticket de áudio (do `WELCOME` ou de um pedido). */
    @Synchronized
    fun onTicket(ticket: String) {
        val c = conn
        if (c != null) c.offerTicket(ticket) else { pendingTicket = ticket; pendingAtMs = nowMs() }
    }

    @Synchronized
    fun setEnabled(value: Boolean) {
        enabled = value
        if (value) deniedReported = false
        update()
    }

    /** O app ficou visível: pode (re)iniciar a captura que esperava. */
    @Synchronized
    fun onVisible() = update()

    /** Principal perdido: o áudio para; volta no próximo `WELCOME`. */
    @Synchronized
    fun onLost() {
        stopRun()
        sessionId = null
    }

    @Synchronized
    fun stop() {
        stopRun()
        sessionId = null
        remote = null
    }

    // ------------------------------------------------------------------

    private fun update() {
        val sid = sessionId
        val addr = remote
        if (!enabled || sid == null || addr == null) { stopRun(); return }
        if (conn != null && !captureFailed) return
        if (conn != null) stopRun() // captura falhou antes: recomeça do zero
        if (!micGranted()) {
            if (!deniedReported) { deniedReported = true; onError(AudioErrorCodes.MIC_DENIED) }
            return
        }
        if (!visible()) { log("áudio aguardando o app ficar visível"); return }
        startRun(sid, addr)
    }

    private fun startRun(sid: String, addr: InetSocketAddress) {
        captureFailed = false
        val queue = AudioQueue()
        val c = AudioConnection(queue, socketFactory, requestTicket, log)
        pendingTicket?.takeIf { nowMs() - pendingAtMs <= TICKET_MAX_AGE_MS }?.let { c.offerTicket(it) }
        pendingTicket = null
        val cap = AudioCapture(
            onBlock = { queue.offer(it) },
            onError = { code -> captureFailed = true; onError(code) },
            log = log,
        )
        conn = c
        capture = cap
        c.start(sid, addr)
        cap.start()
        log("áudio iniciado")
    }

    private fun stopRun() {
        val cap = capture
        val c = conn
        capture = null
        conn = null
        pendingTicket = null
        if (cap == null && c == null) return
        cap?.stop()
        c?.stop()
        log("áudio parado")
    }

    private companion object {
        const val TAG = "AudioPipeline"
        const val TICKET_MAX_AGE_MS = 8000L
    }
}
