package com.localcamera.app.net

import com.localcamera.app.net.discovery.Discovery
import com.localcamera.app.net.discovery.NsdCandidate
import com.localcamera.app.net.discovery.NsdPort
import com.localcamera.app.net.discovery.NsdResolution
import com.localcamera.app.store.KnownPc
import com.localcamera.app.store.PairingStore
import com.localcamera.app.store.SecureStore
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * UT-5.08 (F5-T09, **unitário** — JVM sem dispositivo): [ReconnectChain] contra
 * [Discovery] real com [NsdPort] falso (mesmo padrão do `DiscoveryTest`) e
 * [PairingStore] em diretório temporário. Roteiros daqui: mDNS ok → IP do mDNS
 * **primeiro** + `hosts` salvos deduplicados (etapa [ReconnectStage.Discovery]);
 * mDNS falha → `hosts` salvos (etapa [ReconnectStage.LastAddresses]); sem hosts
 * salvos → alvos vazios. O roteiro "tudo falha → backoff 1-2-4-8 +
 * [ReconnectStage.Failed] + eventos na ordem" vive no laço de conexão
 * ([PrimaryConnection], relógio virtual) — ver `PrimaryConnectionTest`.
 * **Não** aprova teste de aparelho (PT-5.02/AT-5.05/FT-5.05 são no Samsung
 * real, com a simulação de `hosts` inválido).
 */
class ReconnectChainTest {

    @get:Rule
    val tmp = TemporaryFolder()

    private fun newStore(): PairingStore = PairingStore(tmp.root, FakeSecureStore()) { }

    private fun seedSaved(hosts: List<String>) {
        newStore().upsertPc(
            KnownPc(pcId = PC_ID, name = "PC-TESTE", hosts = hosts, port = PORT, lastAccessed = null),
        )
    }

    @Test
    fun mdns_ok_puts_discovered_ip_first_and_dedups_saved_hosts() = runTest {
        seedSaved(listOf("192.168.15.7", MDNS_HOST))
        val np = FakeNsdPort()
        np.onResolve = { candidate, cb ->
            cb(NsdResolution.Resolved(MDNS_HOST, PORT, candidate.attributes))
        }
        val stages = mutableListOf<ReconnectStage>()
        val chain = ReconnectChain(Discovery(np), newStore(), PC_ID, PORT, onStage = { stages += it })

        val result = async { chain.resolve(0) }
        np.awaitStarted()
        np.deliver(NsdCandidate("PC-TESTE", mapOf("id" to PC_ID)))
        val resolved = result.await()

        assertEquals(ReconnectStage.Discovery, resolved.stage)
        assertEquals(
            "IP do mDNS primeiro; a cópia salva do mesmo IP:porta deduplica",
            listOf("$MDNS_HOST:$PORT", "192.168.15.7:$PORT"),
            resolved.targets.map { "${it.hostString}:${it.port}" },
        )
        assertEquals(listOf(ReconnectStage.Discovery), stages)
    }

    @Test
    fun mdns_failure_falls_back_to_saved_hosts() = runTest {
        seedSaved(listOf("192.168.15.7", "192.168.15.8"))
        val np = FakeNsdPort() // sem candidato: o Discovery expira (tempo virtual)
        val stages = mutableListOf<ReconnectStage>()
        val chain = ReconnectChain(
            Discovery(np), newStore(), PC_ID, PORT,
            discoveryTimeoutMs = TIMEOUT_MS, onStage = { stages += it },
        )

        val result = async { chain.resolve(0) }
        np.awaitStarted()
        val resolved = result.await()

        assertEquals(ReconnectStage.LastAddresses, resolved.stage)
        assertEquals(
            listOf("192.168.15.7:$PORT", "192.168.15.8:$PORT"),
            resolved.targets.map { "${it.hostString}:${it.port}" },
        )
        assertEquals(listOf(ReconnectStage.LastAddresses), stages)
    }

    @Test
    fun mdns_failure_without_saved_hosts_yields_empty_targets() = runTest {
        val np = FakeNsdPort() // PC não semeado no store
        val chain = ReconnectChain(Discovery(np), newStore(), PC_ID, PORT, discoveryTimeoutMs = TIMEOUT_MS)

        val result = async { chain.resolve(0) }
        np.awaitStarted()
        val resolved = result.await()

        assertEquals(ReconnectStage.LastAddresses, resolved.stage)
        assertTrue("sem mDNS e sem hosts salvos → sem alvos", resolved.targets.isEmpty())
    }

    @Test
    fun fallbackHostsCoverFirstConnectBeforeRemember() = runTest {
        // Primeira conexão: o PC ainda não está no store (o `remember()` só
        // grava no WELCOME) — os hosts da URI entram como fallback.
        val np = FakeNsdPort() // mDNS falha (tempo virtual)
        val chain = ReconnectChain(
            Discovery(np), newStore(), PC_ID, PORT,
            discoveryTimeoutMs = TIMEOUT_MS,
            fallbackHosts = listOf("192.168.15.7", "192.168.15.8"),
        )

        val result = async { chain.resolve(0) }
        np.awaitStarted()
        val resolved = result.await()

        assertEquals(ReconnectStage.LastAddresses, resolved.stage)
        assertEquals(
            listOf("192.168.15.7:$PORT", "192.168.15.8:$PORT"),
            resolved.targets.map { "${it.hostString}:${it.port}" },
        )
    }

    // ------------------------- F5-T10 (passo 3) -------------------------

    @Test
    fun mdnsDiscoveryTouchesLastSeen() = runTest {
        // "visto há…" atualiza quando o mDNS acha o PC — persistido (lê-se
        // com outra instância do store, como o app faz após restart).
        newStore().upsertPc(
            KnownPc(pcId = PC_ID, name = "PC-TESTE", hosts = listOf("192.168.15.7"), port = PORT, lastAccessed = 1000L),
        )
        val np = FakeNsdPort()
        np.onResolve = { candidate, cb ->
            cb(NsdResolution.Resolved(MDNS_HOST, PORT, candidate.attributes))
        }
        val chain = ReconnectChain(Discovery(np), newStore(), PC_ID, PORT)

        val result = async { chain.resolve(0) }
        np.awaitStarted()
        np.deliver(NsdCandidate("PC-TESTE", mapOf("id" to PC_ID)))
        result.await()

        val seen = newStore().getPc(PC_ID)?.lastAccessed
        assertNotNull("mDNS deve atualizar lastAccessed", seen)
        assertTrue("lastAccessed deve ter avançado (seed 1000)", seen!! > 1000L)
    }

    @Test
    fun mdnsDiscoveryWithoutSavedPcDoesNotCreateRecord() = runTest {
        // PC desconhecido no store → o touch é no-op (não cria registro).
        val np = FakeNsdPort()
        np.onResolve = { candidate, cb ->
            cb(NsdResolution.Resolved(MDNS_HOST, PORT, candidate.attributes))
        }
        val chain = ReconnectChain(Discovery(np), newStore(), PC_ID, PORT)

        val result = async { chain.resolve(0) }
        np.awaitStarted()
        np.deliver(NsdCandidate("PC-TESTE", mapOf("id" to PC_ID)))
        val resolved = result.await()

        assertEquals(ReconnectStage.Discovery, resolved.stage)
        assertNull("touch não pode criar registro", newStore().getPc(PC_ID))
    }

    /** [NsdPort] falso (mesmo contrato do `DiscoveryTest.FakeNsdPort`). */
    private class FakeNsdPort : NsdPort {
        private val started = CompletableDeferred<Unit>()

        @Volatile
        var onCandidate: ((NsdCandidate) -> Unit)? = null
            private set

        /** Quando nulo, a resolução fica pendente (o timeout virtual decide). */
        var onResolve: ((NsdCandidate, (NsdResolution) -> Unit) -> Unit)? = null

        suspend fun awaitStarted() {
            started.await()
        }

        fun deliver(candidate: NsdCandidate) {
            onCandidate?.invoke(candidate)
        }

        override fun startDiscovery(serviceType: String, onCandidate: (NsdCandidate) -> Unit) {
            this.onCandidate = onCandidate
            started.complete(Unit)
        }

        override fun stopDiscovery() {}

        override fun resolve(candidate: NsdCandidate, onResolution: (NsdResolution) -> Unit) {
            onResolve?.invoke(candidate, onResolution)
        }

        override fun stopResolution() {}
    }

    private class FakeSecureStore : SecureStore {
        private val blobs = ConcurrentHashMap<String, ByteArray>()
        override fun put(keyId: String, secret: ByteArray) { blobs[keyId] = secret.copyOf() }
        override fun get(keyId: String): ByteArray? = blobs[keyId]?.copyOf()
        override fun delete(keyId: String) { blobs.remove(keyId) }
    }

    private companion object {
        const val PC_ID = "pc-1"
        const val MDNS_HOST = "192.168.15.3"
        const val PORT = 48650
        const val TIMEOUT_MS = 100L
    }
}
