package com.localcamera.app.net.discovery

/**
 * Porta NSD (F5-T08): wrapper fino sobre `android.net.nsd.NsdManager` para o
 * núcleo de lógica ([Discovery]) ficar testável na JVM **sem** Android.
 *
 * Fatos da API confirmados na documentação oficial (passo 1 do cartão),
 * alvo Samsung SM-G781B / Android 13 (`ro.build.version.sdk` = 33):
 *
 * - **(a)** `NsdManager` existe desde a API 16 (`Context.NSD_SERVICE`); o SDK
 *   33 do alvo atende. `discoverServices` dura até `stopServiceDiscovery`;
 *   `onServiceFound` pode entregar **duplicados/atrasados** (dedup por instância
 *   no [Discovery]).
 * - **(b)** `resolveService` aceita **uma** resolução por vez: uma segunda chamada
 *   com outra ativa devolve `onResolveFailure(FAILURE_ALREADY_ACTIVE)` = código
 *   **3** (há race conhecida quando dois `onServiceFound` chegam juntos —
 *   issuetracker 36997151). As APIs novas com resolução concorrente
 *   (`registerServiceInfoCallback`/`stopServiceInfoCallback`) são **API 34+**,
 *   indisponíveis no SDK 33 → o [Discovery] mantém uma **fila de resolução
 *   1 por vez**. Não há como cancelar uma resolução ativa antes da API 34.
 * - **(c)** host/porta só vêm **depois** de `resolveService`; o TXT
 *   (`NsdServiceInfo.getAttributes()`) normalmente já chega na descoberta, mas o
 *   [Discovery] confere o `id` **nos dois** lugares (candidato e resolvido) para
 *   não depender de isso ser garantido.
 * - **(d)** reception multicast: **antes** das T-extensions 7 (Android ≤ 12 e
 *   Android 13 sem o update de 2023) o app precisa de
 *   `WifiManager.MulticastLock` + permissão `CHANGE_WIFI_MULTICAST_STATE` para
 *   receber pacotes mDNS mesmo em foreground; a partir delas o sistema gerencia.
 *   O [NsdManagerPort] adquire o lock **defensivamente** durante a descoberta
 *   (permissão *normal*, install-time, **sem** prompt de runtime).
 */
interface NsdPort {

    /**
     * Inicia a descoberta de [serviceType]; chama [onCandidate] por instância
     * encontrada (pode repetir/atrasar — o [Discovery] deduplica).
     */
    fun startDiscovery(serviceType: String, onCandidate: (NsdCandidate) -> Unit)

    /** Para a descoberta e libera recursos (idempotente). */
    fun stopDiscovery()

    /**
     * Resolve [candidate] (uma por vez). [onResolution] é chamado **uma** vez
     * (sucesso ou falha). Se o resolvedor estiver ocupado, a implementação deve
     * reportar [NsdResolution.Failed] com o código `FAILURE_ALREADY_ACTIVE` (3)
     * — o [Discovery] então tenta o próximo da fila.
     */
    fun resolve(candidate: NsdCandidate, onResolution: (NsdResolution) -> Unit)

    /** Encerra/cancela resolução pendente, se a API permitir (idempotente). */
    fun stopResolution()
}

/**
 * Candidato descoberto: nome da instância + pares TXT decodificados (UTF-8).
 * [handle] carrega o objeto nativo (`NsdServiceInfo`) para o adaptador real
 * resolver; o núcleo de lógica **nunca** o toca (mantém o JVM livre de Android).
 */
data class NsdCandidate(
    val serviceName: String,
    val attributes: Map<String, String>,
    val handle: Any? = null,
)

/** Desfecho de uma resolução NSD. */
sealed interface NsdResolution {
    /** Resolvido: IPv4/host textual, porta e TXT (se disponível após resolve). */
    data class Resolved(
        val host: String,
        val port: Int,
        val attributes: Map<String, String>,
    ) : NsdResolution

    /** Falhou: [errorCode] (ex.: 3 = `FAILURE_ALREADY_ACTIVE`). */
    data class Failed(val errorCode: Int) : NsdResolution
}