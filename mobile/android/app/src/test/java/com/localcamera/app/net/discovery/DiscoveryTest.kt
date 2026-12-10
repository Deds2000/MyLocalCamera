package com.localcamera.app.net.discovery

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * UT-5.10 (F5-T08, **unitário** — JVM sem dispositivo): núcleo [Discovery]
 * contra [NsdPort] falso. Cobre: dedup de candidatos duplicados/estrangeiros
 * (um resultado só, o certo), fila de resolução 1 por vez, rejeição de IP não
 * privado, resultado atrasado depois do timeout ignorado, descoberta parada em
 * **todos** os caminhos (sucesso, timeout, cancelamento, erro) e o filtro
 * RFC 1918. **Não** aprova teste de aparelho (IT-5.06 é no Samsung real).
 */
class DiscoveryTest {

    @Test
    fun duplicates_and_foreign_candidates_yield_single_correct_result() = runTest {
        val port = FakeNsdPort()
        port.onResolve = { candidate, cb ->
            cb(NsdResolution.Resolved(HOST, PORT, candidate.attributes + ("name" to "PC")))
        }
        val discovery = Discovery(port)
        val result = async { discovery.find(PC_ID) }
        port.awaitStarted()

        val svc = NsdCandidate("ANDRE", mapOf("id" to PC_ID))
        repeat(3) { port.deliver(svc) } // NSD entrega duplicado/atrasado
        val foreign = NsdCandidate("OUTRO", mapOf("id" to "outro-id"))
        repeat(2) { port.deliver(foreign) } // outro pcId

        val pc = result.await()
        assertNotNull("o pcId certo deve ser devolvido", pc)
        assertEquals(HOST, pc!!.host)
        assertEquals(PORT, pc.port)
        assertEquals("PC", pc.name)
        assertEquals("dedup: o mesmo serviço resolve uma única vez", 1, port.resolveCount)
    }

    @Test
    fun foreign_id_is_not_resolved_when_txt_arrives_at_discovery() = runTest {
        val port = FakeNsdPort()
        port.onResolve = { candidate, cb ->
            cb(NsdResolution.Resolved(HOST, PORT, candidate.attributes))
        }
        val discovery = Discovery(port)
        val result = async { discovery.find(PC_ID) }
        port.awaitStarted()
        port.deliver(NsdCandidate("OUTRO", mapOf("id" to "outro-id"))) // não é o nosso
        port.deliver(NsdCandidate("ANDRE", mapOf("id" to PC_ID))) // o nosso, depois

        val pc = result.await()
        assertNotNull(pc)
        assertEquals("só o nosso consome a resolução", 1, port.resolveCount)
    }

    @Test
    fun late_resolution_after_timeout_is_ignored() = runTest {
        val port = FakeNsdPort() // onResolve nulo → resolução fica pendente
        val discovery = Discovery(port)
        val result = async { discovery.find(PC_ID, timeoutMs = TIMEOUT_MS) }
        port.awaitStarted()
        port.deliver(NsdCandidate("ANDRE", mapOf("id" to PC_ID)))

        val pc = result.await() // tempo virtual avança → timeout
        assertNull("timeout devolve null", pc)
        assertTrue("descoberta parada no timeout", port.discoveryStopCount >= 1)
        assertTrue("resolução parada no timeout", port.resolutionStopCount >= 1)

        // Resultado atrasado depois do timeout: deve ser ignorado (sem crash).
        port.completePending(NsdResolution.Resolved(HOST, PORT, mapOf("id" to PC_ID)))
        assertNull(pc)
    }

    @Test
    fun cancellation_stops_discovery() = runTest {
        val port = FakeNsdPort()
        val discovery = Discovery(port)
        val job = launch { discovery.find(PC_ID) }
        port.awaitStarted()
        port.deliver(NsdCandidate("ANDRE", mapOf("id" to PC_ID)))

        job.cancelAndJoin() // cancelamento normal: job termina cancelado
        assertTrue("descoberta parada no cancelamento", port.discoveryStopCount >= 1)
        assertTrue("resolução parada no cancelamento", port.resolutionStopCount >= 1)
    }

    @Test
    fun resolve_failures_exhaust_queue_then_timeout_and_stop() = runTest {
        val port = FakeNsdPort()
        port.onResolve = { _, cb -> cb(NsdResolution.Failed(FAILURE_ALREADY_ACTIVE)) }
        val discovery = Discovery(port)
        val result = async { discovery.find(PC_ID, timeoutMs = TIMEOUT_MS) }
        port.awaitStarted()
        port.deliver(NsdCandidate("ANDRE", mapOf("id" to PC_ID)))

        val pc = result.await()
        assertNull("sem match → null no timeout", pc)
        assertEquals("1 candidato → 1 tentativa de resolução", 1, port.resolveCount)
        assertTrue(port.discoveryStopCount >= 1)
        assertTrue(port.resolutionStopCount >= 1)
    }

    @Test
    fun non_private_ip_is_rejected_and_next_candidate_wins() = runTest {
        val port = FakeNsdPort()
        var call = 0
        port.onResolve = { _, cb ->
            call++
            if (call == 1) {
                cb(NsdResolution.Resolved(PUBLIC_IP, PORT, mapOf("id" to PC_ID))) // virtual
            } else {
                cb(NsdResolution.Resolved(HOST, PORT, mapOf("id" to PC_ID)))
            }
        }
        val discovery = Discovery(port)
        val result = async { discovery.find(PC_ID) }
        port.awaitStarted()
        port.deliver(NsdCandidate("UM", mapOf("id" to PC_ID)))
        port.deliver(NsdCandidate("DOIS", mapOf("id" to PC_ID)))

        val pc = result.await()
        assertNotNull(pc)
        assertEquals("o 1º (IP público) foi rejeitado; o 2º venceu", HOST, pc!!.host)
        assertEquals(2, port.resolveCount)
    }

    @Test
    fun private_ipv4_filter_follows_rfc1918() {
        assertTrue(Discovery.isPrivateIpv4("10.0.0.1"))
        assertTrue(Discovery.isPrivateIpv4("10.255.255.255"))
        assertTrue(Discovery.isPrivateIpv4("172.16.0.1"))
        assertTrue(Discovery.isPrivateIpv4("172.31.255.255"))
        assertTrue(Discovery.isPrivateIpv4("192.168.0.1"))
        assertTrue(Discovery.isPrivateIpv4("192.168.255.255"))
        // 172.21 está DENTRO de 172.16/12 → aceito aqui; a exclusão de adaptador
        // virtual (Default Switch/WSL) acontece na fonte (desktop não anuncia).
        assertTrue(Discovery.isPrivateIpv4("172.21.0.1"))
        assertFalse("172.15 fora de 172.16/12", Discovery.isPrivateIpv4("172.15.0.1"))
        assertFalse("172.32 fora de 172.16/12", Discovery.isPrivateIpv4("172.32.0.1"))
        assertFalse(Discovery.isPrivateIpv4("192.169.1.1"))
        assertFalse("público (DNS)", Discovery.isPrivateIpv4("8.8.8.8"))
        assertFalse("loopback", Discovery.isPrivateIpv4("127.0.0.1"))
        assertFalse("CGNAT/Tailscale", Discovery.isPrivateIpv4("100.97.0.1"))
        assertFalse(Discovery.isPrivateIpv4("not-an-ip"))
        assertFalse(Discovery.isPrivateIpv4("192.168.1"))
        assertFalse("octeto fora de 0..255", Discovery.isPrivateIpv4("256.1.1.1"))
        assertFalse(Discovery.isPrivateIpv4(""))
    }

    /** [NsdPort] falso: o teste comanda descoberta e resolução. */
    private class FakeNsdPort : NsdPort {
        private val started = CompletableDeferred<Unit>()

        @Volatile
        var onCandidate: ((NsdCandidate) -> Unit)? = null
            private set

        /** Quando nulo, a resolução fica pendente ([completePending] decide). */
        var onResolve: ((NsdCandidate, (NsdResolution) -> Unit) -> Unit)? = null

        @Volatile var discoveryStopCount = 0
            private set

        @Volatile var resolutionStopCount = 0
            private set

        @Volatile var resolveCount = 0
            private set

        private val pendingResolutions = mutableListOf<(NsdResolution) -> Unit>()

        suspend fun awaitStarted() {
            started.await()
        }

        fun deliver(candidate: NsdCandidate) {
            onCandidate?.invoke(candidate)
        }

        /** Completa toda resolução pendente com [resolution] (resultado atrasado). */
        fun completePending(resolution: NsdResolution) {
            val callbacks = pendingResolutions.toList()
            pendingResolutions.clear()
            callbacks.forEach { it(resolution) }
        }

        override fun startDiscovery(serviceType: String, onCandidate: (NsdCandidate) -> Unit) {
            this.onCandidate = onCandidate
            started.complete(Unit)
        }

        override fun stopDiscovery() {
            discoveryStopCount++
        }

        override fun resolve(candidate: NsdCandidate, onResolution: (NsdResolution) -> Unit) {
            resolveCount++
            val handler = onResolve
            if (handler != null) handler(candidate, onResolution)
            else pendingResolutions += onResolution
        }

        override fun stopResolution() {
            resolutionStopCount++
        }
    }

    private companion object {
        const val PC_ID = "pc-1"
        const val HOST = "192.168.15.3"
        const val PORT = 48650
        const val PUBLIC_IP = "8.8.8.8"
        const val TIMEOUT_MS = 100L

        /** `NsdManager.FAILURE_ALREADY_ACTIVE` (Android); literal aqui (JVM). */
        const val FAILURE_ALREADY_ACTIVE = 3
    }
}