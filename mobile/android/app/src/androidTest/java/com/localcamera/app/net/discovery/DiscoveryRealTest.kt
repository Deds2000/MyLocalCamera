package com.localcamera.app.net.discovery

import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * IT-5.06 (F5-T08, **aparelho real**): [Discovery] contra o desktop real
 * anunciando (F5-T06) na mesma rede. O `pcId` vem por argumento de instrumentação
 * (`-e pcId=<id>`); 5 repetições, cada `find` ≤ 3 s, tempos logados para a
 * evidência (`docs/tests/evidence/fase-5/F5-T08/`).
 *
 * Pré-condições: Samsung físico desbloqueado na mesma rede do desktop + desktop
 * anunciando `_localcamera._tcp.`. Orquestrado por `Test-LcNsdReal.ps1`.
 *
 * Logs: só `pcId` curto (4 chars), porta e IP **mascarado** (1º octeto) — nunca
 * serial/IP/segredo completos.
 */
@RunWith(AndroidJUnit4::class)
class DiscoveryRealTest {

    @Test
    fun find_localcamera_service_by_pcId() {
        val args = InstrumentationRegistry.getArguments()
        val pcId = args.getString(ARG_PC_ID)
        assertNotNull("argumento pcId ausente (-e pcId=<id>)", pcId)
        val context = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext
        val discovery = Discovery(NsdManagerPort(context)) { Log.i(TAG, it) }
        val shortId = pcId!!.take(4)

        val times = mutableListOf<Long>()
        repeat(REPETITIONS) { i ->
            val start = SystemClock.elapsedRealtime()
            val pc = runBlocking { discovery.find(pcId, TIMEOUT_MS) }
            val elapsed = SystemClock.elapsedRealtime() - start
            times += elapsed
            Log.i(
                TAG,
                "IT-5.06 rep=${i + 1} elapsed=${elapsed}ms port=${pc?.port} host=${maskHost(pc?.host)}",
            )
            assertNotNull("rep ${i + 1}: pcId $shortId não encontrado em ${TIMEOUT_MS} ms", pc)
            if (i < REPETITIONS - 1) Thread.sleep(BETWEEN_MS)
        }

        val worst = times.max()
        Log.i(TAG, "IT-5.06 RESULT pcId=$shortId times=$times worst=${worst}ms")
        assertTrue("pior caso ${worst} ms > ${TIMEOUT_MS} ms", worst <= TIMEOUT_MS)
    }

    /** Mascara o IP: mantém só o 1º octeto (evidência sem IP completo). */
    private fun maskHost(host: String?): String {
        if (host == null) return "null"
        val first = host.substringBefore(".")
        return "$first.x.x.x"
    }

    private companion object {
        const val TAG = "DiscoveryRealTest"
        const val ARG_PC_ID = "pcId"
        const val REPETITIONS = 5
        const val TIMEOUT_MS = 3_000L
        const val BETWEEN_MS = 800L
    }
}