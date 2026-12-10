package com.localcamera.app.net

import com.localcamera.app.net.discovery.Discovery
import com.localcamera.app.store.PairingStore
import java.net.InetSocketAddress

/**
 * Etapa da cadeia de reconexão (F5-T09). Só códigos — a UI traduz por chave
 * i18n (`mobile.reconnect.*`) na sobreposição de reconexão; nunca frases daqui.
 * [code] é o vocabulário do evento JS `reconnectStage`.
 */
enum class ReconnectStage(val code: String) {
    /** Achou pelo mDNS (descoberta NSD por `pcId`, F5-T08). */
    Discovery("discovery"),

    /** mDNS falhou; tentando os últimos `hosts` salvos. */
    LastAddresses("lastAddresses"),

    /** Todas as rodadas falharam; pedir QR/endereço manual. */
    Failed("failed"),
}

/** Alvos de uma rodada de (re)conexão + a etapa que os produziu. */
data class ResolvedTargets(
    val targets: List<InetSocketAddress>,
    val stage: ReconnectStage,
)

/**
 * Fornece os alvos de cada rodada de (re)conexão (F5-T09). O
 * [PrimaryConnection] pede alvos ao resolver a cada rodada em vez de usar a
 * lista fixa do construtor (que continua existindo como caminho estático —
 * sem [TargetResolver], o comportamento é o de antes).
 */
interface TargetResolver {
    /** [round] começa em 0 na primeira tentativa e cresce a cada rodada. */
    suspend fun resolve(round: Int): ResolvedTargets
}

/**
 * Cadeia de reconexão (F5-T09): **(1) mDNS** por `pcId` (até
 * [discoveryTimeoutMs], F5-T08) → **(2) últimos `hosts` salvos**
 * (deduplicados) → **(3) [fallbackHosts]**. Se o mDNS achar, o alvo é o IP do
 * mDNS **primeiro** + os demais (cada um na [port] conhecida); senão, só os
 * salvos/fallback. [fallbackHosts] são os hosts da URI de conexão — na
 * primeira conexão (antes o `remember()` gravar o PC) eles **são** os hosts
 * salvos; em PCs conhecidos coincidem com o topo de `hosts` (dedup).
 * [onStage]Notifica a etapa (para o [PrimaryConnection] emitir o evento de
 * etapa à UI).
 *
 * [Discovery] (com [com.localcamera.app.net.discovery.NsdPort] falso nos
 * testes JVM) e [PairingStore] (diretório temporário) são injetáveis;
 * [discoveryTimeoutMs] existe para testes rápidos — produção usa o padrão de
 * [Discovery] (3 s, cartão).
 */
class ReconnectChain(
    private val discovery: Discovery,
    private val store: PairingStore,
    private val pcId: String,
    private val port: Int,
    private val discoveryTimeoutMs: Long = Discovery.DEFAULT_TIMEOUT_MS,
    private val fallbackHosts: List<String> = emptyList(),
    private val onStage: (ReconnectStage) -> Unit = {},
) : TargetResolver {

    override suspend fun resolve(round: Int): ResolvedTargets {
        val saved = (store.getPc(pcId)?.hosts.orEmpty() + fallbackHosts).distinct()
        val discovered = discovery.find(pcId, discoveryTimeoutMs)
        if (discovered != null) {
            onStage(ReconnectStage.Discovery)
            // F5-T10 (passo 3): o "visto há…" atualiza quando o mDNS acha o
            // PC (Kotlin, persistido). PC desconhecido → no-op no store.
            store.touchLastSeen(pcId, System.currentTimeMillis())
            val ordered = LinkedHashSet<InetSocketAddress>()
            ordered += InetSocketAddress(discovered.host, discovered.port)
            saved.forEach { ordered += InetSocketAddress(it, port) }
            return ResolvedTargets(ordered.toList(), ReconnectStage.Discovery)
        }
        onStage(ReconnectStage.LastAddresses)
        return ResolvedTargets(saved.map { InetSocketAddress(it, port) }, ReconnectStage.LastAddresses)
    }
}
