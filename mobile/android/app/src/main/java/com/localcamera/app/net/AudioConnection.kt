package com.localcamera.app.net

import android.util.Log
import com.localcamera.app.protocol.AudioHello
import com.localcamera.app.protocol.Bye
import com.localcamera.app.protocol.Frame
import com.localcamera.app.protocol.FrameReader
import com.localcamera.app.protocol.FrameWriter
import com.localcamera.app.protocol.MessageType
import com.localcamera.app.protocol.ReaderResult
import com.localcamera.app.protocol.decodeWelcome
import com.localcamera.app.protocol.encodeAudioHello
import com.localcamera.app.protocol.encodeBye
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.LinkedBlockingQueue

/**
 * Socket de áudio (F8-T03, protocolo §3/§10/§11): abre **depois** do `WELCOME`
 * do principal no mesmo endereço, com `AUDIO_HELLO{sessionId, ticket}`; o PC
 * responde `WELCOME{accepted}`. Depois: `AUDIO` (stream 3) vindo da [queue] e
 * `PING`/`PONG` a cada 2 s (sem `PONG` por 6 s → reabre). A queda do áudio
 * **nunca** derruba o principal: a reabertura pede novo ticket por
 * [requestTicket] (`AUDIO_TICKET_REQUEST` no principal) e chega em [offerTicket].
 *
 * Uso único (após [stop], crie outra instância). A captura nunca espera esta classe: ela só consome a [AudioQueue]. Tickets
 * (uso único, 10 s) nunca vão a log.
 */
class AudioConnection(
    private val queue: AudioQueue,
    private val socketFactory: () -> Socket,
    private val requestTicket: () -> Unit,
    private val log: (String) -> Unit = { Log.i(TAG, it) },
    private val nowMs: () -> Long = System::currentTimeMillis,
) {
    private class Ticket(val value: String, val atMs: Long)

    private val tickets = LinkedBlockingQueue<Ticket>()
    private val writeLock = Any()

    @Volatile private var thread: Thread? = null
    @Volatile private var closed = false
    @Volatile private var activeSocket: Socket? = null

    /** `true` entre [start] e [stop]. */
    val isStarted: Boolean get() = thread != null && !closed

    @Synchronized
    fun start(sessionId: String, remote: InetSocketAddress) {
        if (thread != null || closed) return // uso único: religar = nova instância
        val t = Thread({ run(sessionId, remote) }, "lc-audio-conn")
        t.isDaemon = true
        thread = t
        t.start()
    }

    /** Ticket novo (do `WELCOME` ou do `AUDIO_TICKET`). */
    fun offerTicket(ticket: String) {
        tickets.offer(Ticket(ticket, nowMs()))
    }

    /** Fecha com `BYE{reason}` (best effort, enviado pela thread de escrita). Idempotente. */
    fun stop() {
        val t: Thread?
        synchronized(this) {
            if (closed && thread == null) return
            closed = true
            t = thread
            thread = null
        }
        tickets.clear()
        if (t != null) {
            // Escrita travada não pode prender o encerramento: corta o socket depois de 1,5 s.
            Thread({
                runCatching { t.join(HARD_CLOSE_MS) }
                if (t.isAlive) activeSocket?.closeQuietly()
            }, "lc-audio-conn-stop").apply { isDaemon = true }.start()
        }
    }

    // ------------------------------------------------------------------

    private fun run(sessionId: String, remote: InetSocketAddress) {
        var attempt = 0
        while (!closed) {
            val ticket = nextTicket()
            if (ticket == null) {
                if (!closed) sleepMs(RETRY_MS)
                continue
            }
            attempt++
            val ok = runSocket(sessionId, remote, ticket)
            if (closed) break
            log("socket de áudio encerrado (ok=$ok, tentativa=$attempt); reabrindo")
            sleepMs(RETRY_MS)
        }
        log("conexão de áudio encerrada")
    }

    /** Ticket ainda válido (≤ [TICKET_MAX_AGE_MS]); senão pede um novo e espera. */
    private fun nextTicket(): String? {
        while (!closed) {
            val t = tickets.poll() ?: break
            if (nowMs() - t.atMs <= TICKET_MAX_AGE_MS) return t.value
        }
        // Folga: o ticket do WELCOME costuma chegar logo atrás; evita um pedido inútil.
        tickets.poll(GRACE_MS, java.util.concurrent.TimeUnit.MILLISECONDS)?.let {
            if (nowMs() - it.atMs <= TICKET_MAX_AGE_MS) return it.value
        }
        if (closed) return null
        requestTicket()
        var waited = 0L
        while (!closed && waited < TICKET_WAIT_MS) {
            val t = tickets.poll(SLICE_MS, java.util.concurrent.TimeUnit.MILLISECONDS)
            if (t != null && nowMs() - t.atMs <= TICKET_MAX_AGE_MS) return t.value
            waited += SLICE_MS
        }
        return null
    }

    /** Uma vida de socket. `true` se chegou a abrir (WELCOME aceito). */
    private fun runSocket(sessionId: String, remote: InetSocketAddress, ticket: String): Boolean {
        var opened = false
        val s = try {
            socketFactory()
        } catch (e: Exception) {
            log("socket de áudio: não criado (${e.javaClass.simpleName})")
            return false
        }
        activeSocket = s
        try {
            s.tcpNoDelay = true
            s.connect(remote, CONNECT_TIMEOUT_MS)
            writeFrame(s, Frame(MessageType.AUDIO_HELLO.code, 0, STREAM_AUDIO, 0, encodeAudioHello(AudioHello(sessionId, ticket))))
            val reader = FrameReader(MAX_CONTROL_PAYLOAD)
            val rest = awaitWelcome(s, reader) ?: return false
            opened = true
            log("socket de áudio aberto")
            queue.clear() // nada de áudio velho de antes da (re)abertura
            val lastPong = LongHolder(nowMs())
            val rd = Thread({ readLoop(s, reader, rest, lastPong) }, "lc-audio-read").apply { isDaemon = true }
            rd.start()
            writeLoop(s, lastPong, rd)
            if (closed) {
                runCatching { writeFrame(s, Frame(MessageType.BYE.code, 0, 0, 0, encodeBye(Bye(BYE_REASON_USER)))) }
            }
        } catch (e: IOException) {
            log("socket de áudio: ${e.javaClass.simpleName}")
        } finally {
            activeSocket = null
            s.closeQuietly()
        }
        return opened
    }

    /** Lê até o `WELCOME{accepted}`; devolve os frames que vieram junto, ou `null` (recusado/erro). */
    private fun awaitWelcome(s: Socket, reader: FrameReader): List<Frame>? {
        s.soTimeout = WELCOME_TIMEOUT_MS
        val buf = ByteArray(READ_BUF)
        val deadline = nowMs() + WELCOME_TIMEOUT_MS
        while (!closed && nowMs() < deadline) {
            val n = try { s.getInputStream().read(buf) } catch (e: SocketTimeoutException) { return null }
            if (n < 0) return null
            val r = reader.feed(buf.copyOfRange(0, n))
            if (r !is ReaderResult.Ok) return null
            val i = r.frames.indexOfFirst { it.type == MessageType.WELCOME }
            if (i >= 0) {
                val w = runCatching { decodeWelcome(r.frames[i].payload) }.getOrNull() ?: return null
                if (!w.accepted) {
                    log("áudio recusado: ${w.reason?.takeIf { it.length <= 24 } ?: "?"}")
                    return null
                }
                return r.frames.drop(i + 1)
            }
        }
        return null
    }

    private fun writeLoop(s: Socket, lastPong: LongHolder, rd: Thread) {
        var nextPing = nowMs() + PrimaryConnection.PING_INTERVAL_MS
        while (!closed && rd.isAlive) {
            val b = queue.poll(POLL_MS)
            if (b != null) writeFrame(s, Frame(MessageType.AUDIO.code, 0, STREAM_AUDIO, b.ptsUs, b.pcm))
            val now = nowMs()
            if (now >= nextPing) {
                writeFrame(s, Frame(MessageType.PING.code, 0, 0, 0, u64Le(now)))
                nextPing = now + PrimaryConnection.PING_INTERVAL_MS
            }
        }
    }

    /** Lê o socket: `PING`→`PONG`, `PONG` renova o liveness, `BYE`/6 s sem `PONG` fecham. */
    private fun readLoop(s: Socket, reader: FrameReader, first: List<Frame>, lastPong: LongHolder) {
        try {
            s.soTimeout = READ_SLICE_MS
            val buf = ByteArray(READ_BUF)
            var pending = first
            while (!closed) {
                for (f in pending) {
                    when (f.type) {
                        MessageType.PING -> writeFrame(s, Frame(MessageType.PONG.code, 0, 0, 0, f.payload))
                        MessageType.PONG -> lastPong.value = nowMs()
                        MessageType.BYE -> return
                        else -> Unit
                    }
                }
                pending = emptyList()
                try {
                    val n = s.getInputStream().read(buf)
                    if (n < 0) return
                    val r = reader.feed(buf.copyOfRange(0, n))
                    if (r !is ReaderResult.Ok) return
                    pending = r.frames
                } catch (e: SocketTimeoutException) {
                    if (nowMs() - lastPong.value >= PrimaryConnection.LIVENESS_TIMEOUT_MS) {
                        log("áudio sem PONG por 6 s; reabrindo")
                        return
                    }
                }
            }
        } catch (e: IOException) {
            // socket fechado
        } finally {
            s.closeQuietly() // destrava o escritor, se estiver bloqueado
        }
    }

    private fun writeFrame(s: Socket, f: Frame) {
        val bytes = FrameWriter.write(f)
        synchronized(writeLock) {
            s.getOutputStream().write(bytes)
            s.getOutputStream().flush()
        }
    }

    private fun sleepMs(ms: Long) {
        var left = ms
        while (left > 0 && !closed) {
            val step = minOf(left, SLICE_MS)
            try { Thread.sleep(step) } catch (e: InterruptedException) { return }
            left -= step
        }
    }

    private fun u64Le(ms: Long): ByteArray = ByteArray(8) { i -> ((ms ushr (8 * i)) and 0xFF).toByte() }

    private fun Socket.closeQuietly() {
        try { close() } catch (e: IOException) { /* já fechado */ }
    }

    private class LongHolder(@Volatile var value: Long)

    companion object {
        private const val TAG = "AudioConnection"
        private const val STREAM_AUDIO = 3
        private const val BYE_REASON_USER = "user"
        private const val CONNECT_TIMEOUT_MS = 2000
        private const val WELCOME_TIMEOUT_MS = 3000
        private const val READ_SLICE_MS = 1000
        private const val READ_BUF = 4096
        private const val MAX_CONTROL_PAYLOAD = 16 * 1024
        private const val POLL_MS = 20L
        private const val SLICE_MS = 100L
        private const val GRACE_MS = 300L
        private const val RETRY_MS = 1000L
        private const val TICKET_WAIT_MS = 3000L
        private const val TICKET_MAX_AGE_MS = 8000L
        private const val HARD_CLOSE_MS = 1500L
    }
}
