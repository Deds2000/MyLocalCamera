package com.localcamera.app.net

import android.util.Log
import com.localcamera.app.protocol.Auth
import com.localcamera.app.protocol.Bye
import com.localcamera.app.protocol.Frame
import com.localcamera.app.protocol.FrameReader
import com.localcamera.app.protocol.FrameWriter
import com.localcamera.app.protocol.Hello
import com.localcamera.app.protocol.MessageType
import com.localcamera.app.protocol.encodeBye
import com.localcamera.app.store.PairingStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withTimeout
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Relógio injetável (F2-T09): fonte dos timestamps (payload dos `PING`)
 * e de **todos** os esperas (PING, liveness, backoff) — nada de `sleep`
 * fixo. Em produção, [SystemClock]; nos testes, relógio virtual.
 */
interface Clock {
    /** Agora, em ms (só diferenças são usadas). */
    fun nowMs(): Long

    /** Aguarda [ms] (virtual nos testes). */
    suspend fun delay(ms: Long)
}

/** Relógio de produção: hora do sistema + `kotlinx.coroutines.delay`. */
object SystemClock : Clock {
    override fun nowMs(): Long = System.currentTimeMillis()
    override suspend fun delay(ms: Long) = kotlinx.coroutines.delay(ms)
}

/** Resultado de uma tentativa de conexão/sessão (interno ao laço de reconexão). */
internal sealed class Outcome {
    /** Falha de conexão/handshake: reconecta com backoff (sem evento `lost`). */
    data object Retry : Outcome()

    /** Sessão ativa morreu (liveness, peer fechado, falha de escrita): `lost` + backoff. */
    data object SessionEnded : Outcome()

    /** Definitivo (`revoked`, `version_mismatch`, `BYE`): para **sem** reconectar. */
    data class Terminal(val why: String) : Outcome()
}

/**
 * Socket principal do celular (F2-T09):
 *
 * - tenta [targets] **em paralelo** (2 s por host; o 1º sucesso vence,
 *   perdedores fechados); com [resolver] (F5-T09), os alvos de cada rodada
 *   vêm da cadeia de reconexão (mDNS → últimos hosts salvos) em vez da lista
 *   fixa, e a etapa usada vira [ConnectionEvent.Reconnect];
 * - envia `HELLO` e trata `PENDING`/`WELCOME` (§6.5/6.6);
 * - `deviceKey` recebida vai para [pairingStore] — nunca para eventos/logs;
 * - mantém `PING` a cada 2 s e `PONG` para os `PING` do PC; 6 s sem `PONG`
 *   = conexão perdida → reconecta com backoff 1-2-4-8-8 s (relógio injetável);
 * - erros definitivos (`revoked`, `version_mismatch`, `BYE`) param o laço
 *   **sem** reconectar; `revoked` apaga a `deviceKey` ([ConnectionEvent.Denied]);
 * - `REQUEST_KEYFRAME` → [ConnectionEvent.KeyframeRequested].
 *
 * Escritor único: HELLO/PING/PONG/BYE e os frames do chamador passam por
 * [sendFrame] (uma lock) — a `SendQueue` (F2-T10) entra por aí em F2-T12.
 * [start] roda até erro definitivo, [close] ou cancelamento do job chamador.
 */
class PrimaryConnection(
    private val targets: List<InetSocketAddress>,
    private val pcId: String,
    private val socketFactory: (InetSocketAddress) -> Socket,
    private val clock: Clock = SystemClock,
    private val pairingStore: PairingStore? = null,
    private val onEvent: (ConnectionEvent) -> Unit,
    private val log: (String) -> Unit = { msg -> Log.i(TAG, msg) },
    /**
     * F2-T12: se presente, os frames **internos** (`HELLO`/`PING`/`PONG`)
     * passam por este sink (faixa CTRL da `SendQueue`) em vez de [sendFrame] —
     * **escritor único** no socket (protocolo §11): a fila serializa tudo.
     * `null` (testes/padrão) → [sendFrame].
     */
    private val ctrlSink: ((Frame) -> Boolean)? = null,

    /**
     * F5-T09: cadeia de reconexão — quando presente, cada rodada pede os
     * alvos a ele ([TargetResolver.resolve]; em produção, [ReconnectChain]:
     * mDNS → últimos hosts salvos) e a etapa usada vira
     * [ConnectionEvent.Reconnect]. `null` (padrão) → os [targets] fixos do
     * construtor (comportamento anterior: resolver estático).
     */
    private val resolver: TargetResolver? = null,
) {

    private val phase = SessionPhase(clock, pcId, pairingStore, onEvent, log)
    private val backoff = Backoff()
    private val writeLock = Any()
    private val starting = AtomicBoolean(false)

    @Volatile private var activeSocket: Socket? = null
    @Volatile private var closing = false

    /** Socket ativo (ou `null`): F2-T10/T12 o usa p/ `SO_SNDBUF`/NODELAY. */
    val socket: Socket? get() = activeSocket

    /**
     * Conecta (paralelo, 2 s/host) e mantém a sessão com reconexão.
     * Retorna em erro definitivo, [close] ou cancelamento. Chamada
     * repetida enquanto ativa é ignorada.
     */
    suspend fun start(hello: Hello) {
        if (!starting.compareAndSet(false, true)) return
        try {
            // Escopo próprio: filhos (conexões paralelas, leitura) terminam
            // antes que start retorne e são cancelados junto com o job.
            coroutineScope { loop(hello) }
        } finally {
            starting.set(false)
        }
    }

    /**
     * Encerra: envia `BYE{reason}` (best effort) e fecha o socket;
     * [start] retorna **sem** reconectar. Sem cancelamento do job, o
     * retorno acontece ao fim do atraso de backoff em curso.
     */
    @Synchronized
    fun close(reason: String) {
        if (closing) return
        closing = true
        activeSocket?.let { s ->
            try {
                val bytes = FrameWriter.write(Frame(MessageType.BYE.code, 0, 0, 0, encodeBye(Bye(reason))))
                synchronized(writeLock) {
                    s.getOutputStream().write(bytes)
                    s.getOutputStream().flush()
                }
            } catch (e: IOException) {
                log("BYE: falha de escrita (ignorado)")
            }
            s.closeQuietly()
        }
    }

    /**
     * Envia [frame] no socket ativo (I/O bloqueante — chamar de thread de
     * fundo). `false` se não houver socket ativo ou a escrita falhar.
     */
    fun sendFrame(frame: Frame): Boolean {
        val s = activeSocket ?: return false
        return try {
            val bytes = FrameWriter.write(frame)
            synchronized(writeLock) {
                s.getOutputStream().write(bytes)
                s.getOutputStream().flush()
            }
            true
        } catch (e: IOException) {
            log("frame ${frame.type}: falha de escrita")
            false
        }
    }

    // ------------------------------------------------------------------
    // Laço de reconexão
    // ------------------------------------------------------------------

    private suspend fun CoroutineScope.loop(hello: Hello) {
        var round = 0
        var failedRounds = 0
        while (!closing) {
            currentCoroutineContext().ensureActive()
            // F5-T09: com [resolver], cada rodada pede os alvos à cadeia de
            // reconexão (mDNS → últimos hosts salvos) e emite a etapa usada;
            // sem ele, os [targets] fixos do construtor (comportamento anterior).
            val attemptTargets =
                if (resolver != null) {
                    val resolved = resolver.resolve(round)
                    onEvent(ConnectionEvent.Reconnect(resolved.stage))
                    resolved.targets
                } else {
                    targets
                }
            val attemptHello = helloForAttempt(hello)
            val authMode = when (attemptHello.auth) {
                is Auth.Pair -> "pair"
                is Auth.Device -> "device"
            }
            log("nova tentativa de conexão auth=$authMode rodada=$round")
            when (val outcome = attemptOnce(attemptHello, attemptTargets)) {
                is Outcome.Terminal -> {
                    log("definitivo: ${outcome.why}")
                    return
                }
                Outcome.SessionEnded -> {
                    if (closing) return
                    log("sessão perdida; nova tentativa")
                    onEvent(ConnectionEvent.Lost)
                    backoff.reset() // sessão bem-sucedida → volta a 1 s
                    failedRounds = 0
                }
                Outcome.Retry -> {
                    log("tentativa sem sessão; nova tentativa")
                    failedRounds++
                    // F5-T09 / protocolo §12: "erros de rede levam a
                    // Reconnecting com backoff até um limite configurável".
                    // O código não tinha limite → escolha registrada:
                    // [MAX_FAILED_ROUNDS] rodadas consecutivas sem sucesso
                    // (escada completa 1-2-4-8-8) → etapa Failed e o laço
                    // para; a UI pede QR/endereço manual. Sem resolver (alvos
                    // fixos) o laço segue como antes, sem limite novo.
                    if (resolver != null && failedRounds >= MAX_FAILED_ROUNDS) {
                        log("limite de rodadas sem sucesso; etapa Failed")
                        onEvent(ConnectionEvent.Reconnect(ReconnectStage.Failed))
                        return
                    }
                }
            }
            currentCoroutineContext().ensureActive()
            delayBackoff(backoff.next())
            round++
        }
    }

    /**
     * O servidor rotaciona o token de pareamento após aprovação. Depois que
     * `WELCOME` persiste a deviceKey, retries devem autenticar como dispositivo
     * confiável, não reutilizar o token do QR armazenado no HELLO inicial.
     */
    private fun helloForAttempt(hello: Hello): Hello {
        val key = pairingStore?.deviceKey(pcId) ?: return hello
        val keyHex = try {
            key.toHex()
        } finally {
            key.fill(0)
        }
        return hello.copy(auth = Auth.Device(hello.device.id, keyHex))
    }

    /** Aguarda o backoff em passos curtos para [close] ser notado logo. */
    private suspend fun delayBackoff(ms: Long) {
        var remaining = ms
        while (remaining > 0 && !closing) {
            val step = minOf(remaining, CLOSE_POLL_MS)
            clock.delay(step)
            remaining -= step
        }
    }

    private suspend fun CoroutineScope.attemptOnce(
        hello: Hello,
        attemptTargets: List<InetSocketAddress>,
    ): Outcome {
        val socket = connectPhase(attemptTargets) ?: return Outcome.Retry
        activeSocket = socket
        try {
            socket.tcpNoDelay = true // §3: TCP_NODELAY nos dois sentidos
            val reader = FrameReader()
            val data = Channel<ByteArray>(Channel.UNLIMITED)
            val readJob = launch(Dispatchers.IO) { phase.pumpReads(socket, data) }
            try {
                val send: (Frame) -> Boolean =
                    { frame -> ctrlSink?.let { it(frame) } ?: sendFrame(frame) }
                return phase.run(socket, send, hello, reader, data)
            } finally {
                readJob.cancel()
            }
        } finally {
            activeSocket = null
            socket.closeQuietly()
        }
    }

    /**
     * Tenta [addrs] em paralelo, 2 s cada; o 1º sucesso vence (perdedores
     * fechados). `null` se a lista for vazia ou todos falharem.
     *
     * O limite usa o [clock] (injetável): com `withTimeout` real, um relógio
     * virtual (testes) avançaria o prazo antes do factory — que roda em I/O
     * real — concluir, e todo host "falharia". Aqui cada passo é um
     * [CLOSE_POLL_MS] do clock.
     */
    private suspend fun connectPhase(addrs: List<InetSocketAddress>): Socket? {
        if (addrs.isEmpty()) return null
        val winners = Channel<Socket>(addrs.size)
        var connected: Socket? = null
        coroutineScope {
            addrs.forEach { addr ->
                launch(Dispatchers.IO) {
                    val s = tryConnect(addr)
                    if (s != null) winners.trySend(s)
                }
            }
            // Limite 2× p/ margem de um connect que termine logo após os 2 s.
            val deadline = clock.nowMs() + CONNECT_TIMEOUT_MS * 2
            while (true) {
                connected = winners.tryReceive().getOrNull()
                if (connected != null || clock.nowMs() >= deadline) break
                clock.delay(CLOSE_POLL_MS)
            }
            // Ao sair do escopo os hosts ainda em conexão são cancelados.
        }
        // Perdedores (ou vitória tardia depois do deadline): fechados.
        while (true) {
            val loser = winners.tryReceive()
            if (loser.isFailure) break // canal vazio: encerra o dreno
            loser.getOrThrow().closeQuietly()
        }
        return connected
    }

    private suspend fun tryConnect(addr: InetSocketAddress): Socket? {
        var created: Socket? = null
        return try {
            withTimeout(CONNECT_TIMEOUT_MS) {
                val s = socketFactory(addr)
                created = s
                s.connect(addr, CONNECT_TIMEOUT_MS.toInt())
                log("socket TCP conectado")
                s
            }
        } catch (e: Exception) {
            created?.closeQuietly()
            log("conexão ${addr.hostString}:${addr.port}: falhou")
            null
        }
    }

    private fun Socket.closeQuietly() {
        try {
            close()
        } catch (e: IOException) {
            // já fechado
        }
    }

    companion object {
        private const val TAG = "PrimaryConn"

        /** Timeout por host na conexão paralela (2 s, F2-T09/§4). */
        const val CONNECT_TIMEOUT_MS = 2000L

        /** Intervalo dos `PING` (2 s, CHEATSHEET). */
        const val PING_INTERVAL_MS = 2000L

        /** Sem `PONG` por este tempo = conexão perdida (6 s, CHEATSHEET). */
        const val LIVENESS_TIMEOUT_MS = 6000L

        /** Passos curtos do aguardo de backoff para [close] (interno). */
        private const val CLOSE_POLL_MS = 500L

        /** `reason` que param a reconexão (F2-T09). */
        val TERMINAL_REASONS: Set<String> = setOf("revoked", "version_mismatch")

        /**
         * F5-T09: rodadas **consecutivas** sem sucesso até a etapa Failed
         * (protocolo §12: "até um limite configurável" — o código não tinha
         * valor; a escolha registrada cobre a escada de backoff completa
         * 1-2-4-8-8 ≈ 23 s). Só vale com [resolver] (cadeia F5-T09).
         */
        const val MAX_FAILED_ROUNDS = 5

        private const val HEX = "0123456789abcdef"
    }

    private fun ByteArray.toHex(): String = buildString(size * 2) {
        for (b in this@toHex) {
            append(HEX[(b.toInt() ushr 4) and 0xF])
            append(HEX[b.toInt() and 0xF])
        }
    }
}
