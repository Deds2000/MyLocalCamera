package com.localcamera.app.state

import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import org.junit.Assert.assertEquals
import org.junit.Test
import kotlin.random.Random

/**
 * UT-6.05 (F6-T01b; decisões D2/D6/D14): convergência entre o reducer REAL
 * do celular e um modelo simples do PC. 10 000 casos com `Random(seed =
 * 6_05)`: sequências aleatórias de SETs do PC e mudanças da UI do celular;
 * o modelo do PC aplica de forma otimista, guarda `pending` (timeout de 2 s
 * — D3) e aceita `STATE` pela regra de `rev` (D2; D6: "reconexão" zera o
 * `lastRev`). Ao fim de cada caso, após quiescência (pending expirado), o
 * estado do modelo == o do celular. Sem dependência nova (kotlin.random).
 */
class ConvergencePropertyTest {

    private companion object {
        const val CASES = 10_000
        const val SEED = 6_05
        const val PENDING_TIMEOUT_MS = 2_000

        val CAPS = listOf(
            CameraCaps("back", listOf(
                CameraCaps.Mode(1920, 1080, listOf(24, 30)),
                CameraCaps.Mode(1280, 1080, listOf(30)),
                CameraCaps.Mode(1280, 720, listOf(30)),
                CameraCaps.Mode(640, 480, listOf(24, 30)),
            )),
            CameraCaps("front", listOf(
                CameraCaps.Mode(1920, 1080, listOf(30)),
                CameraCaps.Mode(1280, 720, listOf(30)),
            )),
        )

        /** Pool de chaves com valores válidos, inválidos e no-op (rejeição ocorre). */
        val VALUES: Map<String, List<SetValue>> = mapOf(
            "camera.active" to listOf(SetValue.Str("back"), SetValue.Str("front"), SetValue.Str("side")),
            "camera.mode" to listOf(SetValue.Str("single"), SetValue.Str("dual")),
            "video.width" to listOf(SetValue.IntNum(1920), SetValue.IntNum(1280), SetValue.IntNum(1000)),
            "video.height" to listOf(SetValue.IntNum(1080), SetValue.IntNum(720), SetValue.IntNum(480)),
            "video.fps" to listOf(SetValue.IntNum(30), SetValue.IntNum(24), SetValue.IntNum(999)),
            "video.bitrateKbps" to listOf(
                SetValue.IntNum(8000), SetValue.IntNum(2000), SetValue.IntNum(20000),
                SetValue.IntNum(1999), SetValue.IntNum(100),
            ),
            "video.bitrateAuto" to listOf(SetValue.Bool(true), SetValue.Bool(false)),
            "presentation.mirror.back" to listOf(SetValue.Bool(true), SetValue.Bool(false)),
            "presentation.mirror.front" to listOf(SetValue.Bool(true), SetValue.Bool(false)),
            "presentation.rotation.back" to listOf(
                SetValue.IntNum(0), SetValue.IntNum(90), SetValue.IntNum(180),
                SetValue.IntNum(270), SetValue.IntNum(45),
            ),
            "presentation.rotation.front" to listOf(
                SetValue.IntNum(0), SetValue.IntNum(90), SetValue.IntNum(180), SetValue.IntNum(270),
            ),
            "audio.enabled" to listOf(SetValue.Bool(true), SetValue.Bool(false)),
            "audio.gain" to listOf(SetValue.IntNum(1)),
            "future.thing" to listOf(SetValue.IntNum(1), SetValue.Str("x")),
        )
    }

    @Test
    fun ut605_convergence() {
        val rnd = Random(SEED)
        repeat(CASES) { case ->
            val phone = StateReducer(caps = CAPS) { } // logger injetado: Log.d não existe na JVM
            val pc = PcModel()
            val actions = 1 + rnd.nextInt(12)
            repeat(actions) {
                pc.now += rnd.nextInt(0, 2_500)
                pc.expirePending()
                when (rnd.nextInt(10)) {
                    0 -> pc.reconnect() // D6: PC zera o lastRev
                    1 -> { // mudança da UI do celular
                        val res = phone.applyLocal(randomItems(rnd))
                        if (res.changed || res.rejected.isNotEmpty()) pc.onState(res)
                    }
                    else -> { // SET do PC: otimista no modelo + aplicado no celular
                        val items = randomItems(rnd)
                        pc.sendSet(items)
                        val res = phone.applyLocal(items)
                        if (res.changed || res.rejected.isNotEmpty()) pc.onState(res)
                    }
                }
            }
            // Quiescência: pending expira (D3) → o modelo converge para o celular.
            pc.now += PENDING_TIMEOUT_MS + 3_000
            pc.expirePending()
            assertEquals("case $case: PC != celular", phone.state, pc.view())
        }
    }

    private fun randomItems(rnd: Random): List<SetItem> {
        val keys = VALUES.keys.toList()
        val n = 1 + rnd.nextInt(2)
        return (1..n).map {
            val k = keys.random(rnd)
            SetItem(k, VALUES.getValue(k).random(rnd))
        }
    }

    /**
     * Modelo simples do PC: estado adotado (último `STATE` aceito) +
     * `pending` (overlay otimista, timeout de 2 s — D3) + regra de `rev`
     * (D2/D6). Relógio virtual em ms.
     */
    private class PcModel {
        var adopted = AppState.initial()
            private set
        var lastRev = 0L
        var now = 0L
        private val pending = LinkedHashMap<String, Pair<SetValue, Long>>()

        /** PC envia SET: registra pending (overlay otimista sai em [view]). */
        fun sendSet(items: List<SetItem>) {
            for (item in items) pending[item.key] = item.value to now
        }

        /** Aceita STATE pela regra de rev: `rev > last` ou `rev == last` com `rejected` (D2). */
        fun onState(res: ReducerResult) {
            val rev = res.state.rev
            if (rev > lastRev || (rev == lastRev && res.rejected.isNotEmpty())) {
                adopted = res.state
                lastRev = rev
                pending.clear() // STATE é a verdade do celular: liquida tudo
            }
        }

        /** "Reconexão" (D6): o primeiro STATE da sessão vira a nova base. */
        fun reconnect() {
            lastRev = 0
        }

        /** Descarta pending com 2 s ou mais (D3: chaves voltam ao STATE adotado). */
        fun expirePending() {
            val it = pending.entries.iterator()
            while (it.hasNext()) {
                if (now - it.next().value.second >= PENDING_TIMEOUT_MS) it.remove()
            }
        }

        /** Visão atual do PC: adotado + overlay pending. */
        fun view(): AppState {
            var v = adopted
            for ((k, p) in pending) v = applyKey(v, k, p.first)
            return v
        }

        /** Aplicação otimista de uma chave (espelho das chaves do reducer). */
        private fun applyKey(cur: AppState, key: String, value: SetValue): AppState = when (key) {
            "camera.active" -> (value as? SetValue.Str)
                ?.let { cur.copy(camera = cur.camera.copy(active = it.value)) } ?: cur
            "camera.mode" -> (value as? SetValue.Str)
                ?.let { cur.copy(camera = cur.camera.copy(mode = it.value)) } ?: cur
            "video.width" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(video = cur.video.copy(width = it.value.toInt())) } ?: cur
            "video.height" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(video = cur.video.copy(height = it.value.toInt())) } ?: cur
            "video.fps" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(video = cur.video.copy(fps = it.value.toInt())) } ?: cur
            "video.bitrateKbps" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(video = cur.video.copy(bitrateKbps = it.value.toInt())) } ?: cur
            "video.bitrateAuto" -> (value as? SetValue.Bool)
                ?.let { cur.copy(video = cur.video.copy(bitrateAuto = it.value)) } ?: cur
            "presentation.mirror.back" -> (value as? SetValue.Bool)
                ?.let { cur.copy(presentation = cur.presentation.copy(mirror = cur.presentation.mirror.copy(back = it.value))) } ?: cur
            "presentation.mirror.front" -> (value as? SetValue.Bool)
                ?.let { cur.copy(presentation = cur.presentation.copy(mirror = cur.presentation.mirror.copy(front = it.value))) } ?: cur
            "presentation.rotation.back" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(presentation = cur.presentation.copy(rotation = cur.presentation.rotation.copy(back = it.value.toInt()))) } ?: cur
            "presentation.rotation.front" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(presentation = cur.presentation.copy(rotation = cur.presentation.rotation.copy(front = it.value.toInt()))) } ?: cur
            "audio.enabled" -> (value as? SetValue.Bool)
                ?.let { cur.copy(audio = cur.audio.copy(enabled = it.value)) } ?: cur
            "audio.gain" -> (value as? SetValue.IntNum)
                ?.let { cur.copy(audio = cur.audio.copy(gain = it.value.toDouble())) } ?: cur
            else -> cur // chave desconhecida: o modelo também ignora
        }
    }
}