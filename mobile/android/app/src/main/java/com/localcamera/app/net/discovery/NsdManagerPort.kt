package com.localcamera.app.net.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.util.Log

/**
 * Adaptador real de [NsdPort] sobre o `NsdManager` do Android.
 *
 * Limites do SDK 33 (alvo Samsung) documentados no KDoc de [NsdPort]:
 * - uma resolução por vez — se sobrar uma resolução ativa de um `find`
 *   anterior (não há cancelamento pré-API 34), o `resolveService` devolve
 *   `FAILURE_ALREADY_ACTIVE` (3) via [NsdManager.ResolveListener.onResolveFailed]
 *   e o [Discovery] tenta o próximo candidato; a resolução velha conclui sozinha
 *   em milissegundos e libera o resolvedor.
 * - reception multicast: [WifiManager.MulticastLock] adquirido de forma
 *   defensiva na descoberta (necessário antes das T-extensions 7, incl. Android
 *   13 sem o update de 2023; inofensivo depois — o sistema ignora em foreground).
 *   Permissão `CHANGE_WIFI_MULTICAST_STATE` é *normal* (install-time).
 */
class NsdManagerPort(context: Context) : NsdPort {

    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val wifi =
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager

    private var multicastLock: WifiManager.MulticastLock? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    override fun startDiscovery(serviceType: String, onCandidate: (NsdCandidate) -> Unit) {
        acquireMulticastLock()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String?) = Unit
            override fun onDiscoveryStopped(regType: String?) = Unit
            override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
                Log.w(TAG, "falha ao iniciar descoberta (código $errorCode)")
            }

            override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) = Unit
            override fun onServiceLost(service: NsdServiceInfo?) = Unit
            override fun onServiceFound(service: NsdServiceInfo) {
                onCandidate(toCandidate(service))
            }
        }
        discoveryListener = listener
        try {
            nsd.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "discoverServices rejeitado: ${e.message}")
        }
    }

    override fun stopDiscovery() {
        val listener = discoveryListener ?: return
        discoveryListener = null
        runCatching { nsd.stopServiceDiscovery(listener) }
        releaseMulticastLock()
    }

    override fun resolve(candidate: NsdCandidate, onResolution: (NsdResolution) -> Unit) {
        val info = candidate.handle as? NsdServiceInfo
        if (info == null) {
            onResolution(NsdResolution.Failed(FAILURE_NO_INFO))
            return
        }
        val listener = object : NsdManager.ResolveListener {
            override fun onServiceResolved(resolved: NsdServiceInfo) {
                val host = resolved.host?.hostAddress
                if (host == null) {
                    onResolution(NsdResolution.Failed(FAILURE_NO_HOST))
                } else {
                    onResolution(NsdResolution.Resolved(host, resolved.port, decodeTxt(resolved)))
                }
            }

            override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {
                // errorCode 3 = FAILURE_ALREADY_ACTIVE (resolvedor ocupado).
                onResolution(NsdResolution.Failed(errorCode))
            }
        }
        try {
            nsd.resolveService(info, listener)
        } catch (e: IllegalArgumentException) {
            onResolution(NsdResolution.Failed(FAILURE_NO_INFO))
        }
    }

    override fun stopResolution() {
        // Pré-API 34 não há como cancelar uma resolução ativa (`stopServiceResolution`
        // e irmãs são Tiramisu+); ela conclui sozinha e o [Discovery] lida com o
        // `FAILURE_ALREADY_ACTIVE` tentando o próximo candidato.
    }

    private fun toCandidate(info: NsdServiceInfo): NsdCandidate =
        NsdCandidate(info.serviceName.orEmpty(), decodeTxt(info), info)

    /** TXT → Map<String, String> (UTF-8); valores binários viram string substituída. */
    private fun decodeTxt(info: NsdServiceInfo): Map<String, String> {
        val attrs = info.attributes ?: return emptyMap()
        val out = HashMap<String, String>(attrs.size)
        for ((k, v) in attrs) out[k] = String(v, Charsets.UTF_8)
        return out
    }

    private fun acquireMulticastLock() {
        if (multicastLock != null) return
        multicastLock = runCatching {
            wifi.createMulticastLock(TAG).apply {
                setReferenceCounted(false)
                acquire()
            }
        }.getOrNull() // sem permissão/concessionária: segue (T-extensions ≥ 7 resolve)
    }

    private fun releaseMulticastLock() {
        val lock = multicastLock ?: return
        multicastLock = null
        runCatching { if (lock.isHeld) lock.release() }
    }

    private companion object {
        const val TAG = "LcDiscovery"
        const val FAILURE_NO_INFO = -100
        const val FAILURE_NO_HOST = -101
    }
}