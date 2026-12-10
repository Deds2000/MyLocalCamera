package com.localcamera.app.debug

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith

/**
 * F5-T09 passo 6 — rota de **debug** (simulação S de `F5-CARDS.md`:
 * "`hosts` salvo inválido no lugar da mudança de IP do PC"): grava um
 * `hosts` inválido para o `pcId` em `pairings.json`, para a cadeia de
 * reconexão (mDNS → hosts salvos) ter de achar o PC pelo mDNS.
 *
 * **Não existe no build release nem no APK do app**: vive no source set
 * `androidTest`, que nunca é empacotado no APK do aplicativo (critério de
 * pronto do cartão: conferir pelo source set). Só roda via `am instrument`
 * explícito, com o APK de teste instalado.
 *
 * Uso (harness `scripts/tests/fase-5/Test-LcReconnectReal.ps1`):
 * ```text
 * adb shell am force-stop com.localcamera.app   # PairingStore fora de memória
 * adb shell am instrument -w -e class com.localcamera.app.debug.DebugHostsPoisonTest \
 *     -e pcId <pcId> -e host 203.0.113.9 \
 *     com.localcamera.app.test/androidx.test.runner.AndroidJUnitRunner
 * # … depois, iniciar o app do zero para ele recarregar o arquivo envenenado
 * ```
 * O app deve estar **parado** antes: o `PairingStore` mantém o estado em
 * memória e regrava o arquivo em cada `save()` — gravar com o app vivo seria
 * sobreposto. Após o teste, o app é iniciado novo (carrega o pairings.json
 * envenenado).
 *
 * Sem segredos: só `pcId` (não é segredo) e o host inválido; nada é logado.
 */
@RunWith(AndroidJUnit4::class)
class DebugHostsPoisonTest {

    @Test
    fun poisonHostsForPcId() {
        val args = InstrumentationRegistry.getArguments()
        val pcId = args.getString(ARG_PC_ID)
        val host = args.getString(ARG_HOST)
        if (pcId.isNullOrBlank()) fail("argumento ausente: $ARG_PC_ID")
        if (host.isNullOrBlank() || !IPV4.matches(host)) {
            fail("argumento ausente/inválido: $ARG_HOST (IPv4 pontuado)")
        }

        val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.filesDir, "pairings.json")
        if (!file.exists()) fail("pairings.json ausente — pareie o PC antes (seed do harness)")

        val root = JSONObject(file.readText(Charsets.UTF_8))
        val pcs = root.optJSONArray("pcs")
        if (pcs == null) {
            fail("pairings.json sem a chave 'pcs'")
            return
        }
        var found = false
        for (i in 0 until pcs.length()) {
            val o = pcs.optJSONObject(i) ?: continue
            if (o.optString("pcId") == pcId) {
                o.put("hosts", JSONArray().put(host))
                found = true
            }
        }
        if (!found) fail("pcId $ARG_PC_ID não está em pairings.json")

        // Escrita atômica (mesmo padrão de PairingStore.atomicWrite).
        val tmp = File(file.parentFile, file.name + ".poison.tmp")
        tmp.writeText(root.toString(), Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            file.delete()
            if (!tmp.renameTo(file)) {
                tmp.delete()
                fail("não foi possível gravar pairings.json")
            }
        }
    }

    private companion object {
        const val ARG_PC_ID = "pcId"
        const val ARG_HOST = "host"
        val IPV4 = Regex("""^\d{1,3}(\.\d{1,3}){3}$""")
    }
}
