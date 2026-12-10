package com.localcamera.app.net.discovery

import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * PT-5.03 (F5-T09, **aparelho real**): 20 chamadas de [Discovery.find] contra o
 * desktop real anunciando (F5-T06) na mesma rede. Meta ≥ 95% (≥ 19/20), dentro
 * de 10 min (pior caso 20 × 3 s + intervalos ≈ 70 s).
 *
 * Pré-condições: Samsung físico desbloqueado na mesma rede do desktop + desktop
 * anunciando `_localcamera._tcp.`. Orquestrado por
 * `scripts/tests/fase-5/Test-LcReconnectReal.ps1` (etapa `pt503`).
 *
 * Logs: só `pcId` curto (4 chars) e IP **mascarado** (1º octeto) — nunca
 * serial/IP/segredo completos.
 */
@RunWith(AndroidJUnit4::class)
class Discovery20Test {

    @Test
    fun find_20_calls_by_pcId() {
        val args = InstrumentationRegistry.getArguments()
        val pcId = args.getString(ARG_PC_ID)
        assertTrue("argumento pcId ausente (-e pcId=<id>)", !pcId.isNullOrBlank())
        val context = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext
        val discovery = Discovery(NsdManagerPort(context)) { Log.i(TAG, it) }
        val shortId = pcId!!.take(4)

        var ok = 0
        val times = mutableListOf<Long>()
        repeat(REPETITIONS) { i ->
            val start = SystemClock.elapsedRealtime()
            val pc = runBlocking { discovery.find(pcId, TIMEOUT_MS) }
            val elapsed = SystemClock.elapsedRealtime() - start
            times += elapsed
            if (pc != null) ok++
            Log.i(
                TAG,
                "PT-5.03 rep=${i + 1} ok=${pc != null} elapsed=${elapsed}ms host=${maskHost(pc?.host)}",
            )
            if (i < REPETITIONS - 1) Thread.sleep(BETWEEN_MS)
        }

        Log.i(TAG, "PT-5.03 RESULT pcId=$shortId ok=$ok/$REPETITIONS times=$times")
        assertTrue("taxa de sucesso $ok/$REPETITIONS < $MIN_OK (meta 95%)", ok >= MIN_OK)
    }

    /** Mascara o IP: mantém só o 1º octeto (evidência sem IP completo). */
    private fun maskHost(host: String?): String {
        if (host == null) return "null"
        return "${host.substringBefore(".")}.x.x.x"
    }

    private companion object {
        const val TAG = "Discovery20Test"
        const val ARG_PC_ID = "pcId"
        const val REPETITIONS = 20
        const val MIN_OK = 19
        const val TIMEOUT_MS = 3_000L
        const val BETWEEN_MS = 500L
    }
}
