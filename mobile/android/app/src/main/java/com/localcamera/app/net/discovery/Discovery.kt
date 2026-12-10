package com.localcamera.app.net.discovery

import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

/** Um PC descoberto via mDNS: IPv4 privado + porta + nome. */
data class DiscoveredPc(val host: String, val port: Int, val name: String)

/**
 * F5-T08 — descoberta de `_localcamera._tcp` por `pcId` via NSD do Android.
 *
 * Fluxo: descoberta → candidatos (dedup por instância) → fila de resolução
 * **1 por vez** (exigência do `resolveService` pré-API 34; ver [NsdPort]) até o
 * `id` do TXT casar → aceita **somente IPv4 privado** (RFC 1918) → devolve
 * `{host, port, name}`. Timeout total via [withTimeoutOrNull] (padrão 3 s);
 * resultados atrasados depois de timeout/cancelamento são **ignorados**;
 * [NsdPort.stopDiscovery]/[NsdPort.stopResolution] rodam sempre no `finally`
 * (sucesso, timeout, cancelamento e erro).
 *
 * Logs usam só o `pcId` curto (4 chars) e a porta — nunca o IP completo.
 */
class Discovery(
    private val port: NsdPort,
    private val log: (String) -> Unit = {},
) {

    /**
     * Procura o PC com [pcId]. Devolve `null` se nadacasar dentro de
     * [timeoutMs] (descoberta parada no `finally` em qualquer caminho).
     */
    suspend fun find(pcId: String, timeoutMs: Long = DEFAULT_TIMEOUT_MS): DiscoveredPc? {
        require(pcId.isNotBlank()) { "pcId vazio" }
        val state = FindState(pcId)
        return try {
            withTimeoutOrNull(timeoutMs) {
                suspendCancellableCoroutine { cont ->
                    state.attach(cont)
                    port.startDiscovery(SERVICE_TYPE) { candidate -> state.onCandidate(candidate) }
                }
            }
        } finally {
            state.finish()
            runCatching { port.stopDiscovery() }
            runCatching { port.stopResolution() }
        }
    }

    /**
     * Estado por chamada de [find]: dedup por instância, fila de resolução e
     * guarda de callbacks atrasados. Os campos mutáveis são tocados apenas pela
     * thread de callback do NSD (serializada pelo framework) e por
     * [attach]/[finish]; [cont] é `@Volatile` porque o timeout/cancelamento
     * (thread da coroutine) marca [done] enquanto callbacks leem em outra thread.
     */
    private inner class FindState(private val pcId: String) {
        private val done = AtomicBoolean(false)
        private val seen = mutableSetOf<String>()
        private val pending = ArrayDeque<NsdCandidate>()
        private var resolving = false
        @Volatile private var cont: CancellableContinuation<DiscoveredPc>? = null
        private val shortId = pcId.take(4)

        fun attach(cont: CancellableContinuation<DiscoveredPc>) {
            this.cont = cont
            cont.invokeOnCancellation { done.set(true) }
        }

        fun finish() {
            done.set(true)
        }

        fun onCandidate(candidate: NsdCandidate) {
            if (done.get()) return // atrasado (timeout/cancelamento): ignora
            val c = cont ?: return
            if (!c.isActive) return
            if (!seen.add(candidate.serviceName)) return // dedup por instância
            val id = candidate.attributes["id"]
            // Só enfileira quem *pode* ser o nosso: id desconhecido (TXT ainda
            // não veio na descoberta) ou igual ao pedido. Outro pcId não gasta
            // a resolução (1 por vez).
            if (id != null && id != pcId) return
            pending.addLast(candidate)
            pump()
        }

        /** Resolve o próximo da fila, um por vez (contrato do `resolveService`). */
        private fun pump() {
            if (resolving || pending.isEmpty()) return
            val c = cont ?: return
            if (done.get() || !c.isActive) return
            val next = pending.removeFirst()
            resolving = true
            port.resolve(next) { resolution ->
                resolving = false
                if (done.get() || !c.isActive) return@resolve // atrasado: ignora
                when (resolution) {
                    is NsdResolution.Failed -> {
                        log("NSD: falha ao resolver (código ${resolution.errorCode})")
                        pump() // tenta o próximo
                    }
                    is NsdResolution.Resolved -> {
                        // O id pode estar no TXT da descoberta ou só no do resolve.
                        val id = resolution.attributes["id"] ?: next.attributes["id"]
                        if (id == pcId && isPrivateIpv4(resolution.host)) {
                            val name = resolution.attributes["name"]
                                ?: next.attributes["name"]
                                ?: next.serviceName
                            log("NSD: pcId $shortId encontrado (porta ${resolution.port})")
                            done.set(true)
                            c.resumeWith(Result.success(DiscoveredPc(resolution.host, resolution.port, name)))
                        } else {
                            pump() // não é o nosso (ou IP não privado): próximo
                        }
                    }
                }
            }
        }
    }

    companion object {
        const val DEFAULT_TIMEOUT_MS = 3_000L
        const val SERVICE_TYPE = "_localcamera._tcp."

        /**
         * RFC 1918: 10/8, 172.16/12, 192.168/16. Rejeita público, loopback,
         * CGNAT (100.64/10, ex. Tailscale) e qualquer coisa que não seja IPv4
         * pontuado — adaptadores virtuais nunca viram destino.
         */
        internal fun isPrivateIpv4(host: String): Boolean {
            val parts = host.split(".")
            if (parts.size != 4) return false
            val o = IntArray(4)
            for (i in 0..3) {
                val v = parts[i].toIntOrNull() ?: return false
                if (v < 0 || v > 255) return false
                o[i] = v
            }
            return when {
                o[0] == 10 -> true
                o[0] == 172 && o[1] in 16..31 -> true
                o[0] == 192 && o[1] == 168 -> true
                else -> false
            }
        }
    }
}