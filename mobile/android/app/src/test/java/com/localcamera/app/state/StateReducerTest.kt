package com.localcamera.app.state

import com.localcamera.app.protocol.AudioState
import com.localcamera.app.protocol.CameraState
import com.localcamera.app.protocol.Presentation
import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.protocol.Sides
import com.localcamera.app.protocol.VideoState
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * UT-2.06 — `StateReducer`: estado, `rev`, `STATE` no formato canônico 1.1 e
 * aplicação de `SET` (vetores `set_single`/`set_list` de
 * `docs/protocol-vectors.json`). O F6-T01b acrescenta a validação por caps
 * (UT-6.02–6.04), valores extremos (ST-6.01) e injeção inerte (ST-6.03); os
 * testes anteriores ao cartão foram ajustados só onde a regra mudou de
 * propósito (comentário em cada um).
 */
class StateReducerTest {

    companion object {
        /** Projeção 1.0: exatamente o vetor `state_basic` (sem `bitrateAuto`). */
        private const val EXACT_STATE_10 =
            """{"rev":1,"camera":{"mode":"single","active":"back"},"video":{"width":1920,"height":1080,"fps":30,"bitrateKbps":8000},"presentation":{"mirror":{"back":false,"front":false},"rotation":{"back":0,"front":0}},"audio":{"enabled":true,"gain":1.0}}"""

        /** Canônico 1.1: a projeção 1.0 + `"bitrateAuto":true` no vídeo. */
        private const val EXACT_STATE_11 =
            """{"rev":1,"camera":{"mode":"single","active":"back"},"video":{"width":1920,"height":1080,"fps":30,"bitrateKbps":8000,"bitrateAuto":true},"presentation":{"mirror":{"back":false,"front":false},"rotation":{"back":0,"front":0}},"audio":{"enabled":true,"gain":1.0}}"""

        /**
         * Caps falsas (F6-T01b): back 1080p (24/30 fps), 1280x1080 (o vetor
         * `set_list` muda o width sozinho — D4 valida a combinação final),
         * 720p e 480p; front 1080p/720p a 30 fps.
         */
        private val caps = listOf(
            CameraCaps("back", listOf(
                CameraCaps.Mode(1920, 1080, listOf(24, 30)),
                CameraCaps.Mode(1280, 1080, listOf(30)),
                CameraCaps.Mode(1280, 720, listOf(30)),
                CameraCaps.Mode(640, 480, listOf(30)),
            )),
            CameraCaps("front", listOf(
                CameraCaps.Mode(1920, 1080, listOf(30)),
                CameraCaps.Mode(1280, 720, listOf(30)),
            )),
        )

        private val vectorsFile = File("../../../docs/protocol-vectors.json")
        private val vectorsText: String = run {
            assertTrue("arquivo de vetores não encontrado: rode a partir da raiz do repo", vectorsFile.exists())
            vectorsFile.readText(Charsets.UTF_8)
        }

        /**
         * Texto cru do campo `json` do vetor (objeto `{}` ou lista `[]`),
         * extraído do arquivo — o `JSONObject` do org.json não preserva ordem
         * de campos nem a forma `1.0` de um double inteiro, e o byte a byte
         * do `STATE` importa aqui.
         */
        private fun rawJson(name: String): String {
            val anchor = vectorsText.indexOf("\"name\": \"$name\"")
            check(anchor >= 0) { "vetor não encontrado: $name" }
            val colon = vectorsText.indexOf("\"json\":", anchor)
            check(colon >= 0) { "vetor $name sem campo 'json'" }
            val rest = vectorsText.substring(colon)
            val start = rest.indexOfFirst { it == '{' || it == '[' }
            check(start >= 0) { "vetor $name: 'json' não é objeto nem lista" }
            val open = rest[start]
            val close = if (open == '{') '}' else ']'
            var depth = 0
            for (i in start until rest.length) {
                when (rest[i]) {
                    open -> depth++
                    close -> {
                        depth--
                        if (depth == 0) return vectorsText.substring(colon + start, colon + i + 1)
                    }
                }
            }
            error("vetor $name: objeto incompleto")
        }
    }

    // UT-2.06: estado inicial = mínimo da Fase 2 (padrão do vetor state_basic).
    @Test
    fun ut206_initialState() {
        val r = StateReducer()
        assertEquals(1L, r.state.rev)
        assertEquals(CameraState("single", "back"), r.state.camera)
        assertEquals(VideoState(1920, 1080, 30, 8000), r.state.video)
        assertEquals(Presentation(Sides(false, false), Sides(0, 0)), r.state.presentation)
        assertEquals(AudioState(true, 1.0), r.state.audio)
    }

    // UT-2.06 (protocolo 1.1): stateJson() é o formato canônico — o vetor
    // `state_basic` (1.0) + `video.bitrateAuto` (sempre anunciado); sem
    // `rejected` quando a lista está vazia.
    @Test
    fun ut206_stateJsonExactVectorFormat() {
        // O canônico difere da projeção 1.0 só pelo `"bitrateAuto":true`.
        assertEquals(
            EXACT_STATE_10.replace("\"bitrateKbps\":8000", "\"bitrateKbps\":8000,\"bitrateAuto\":true"),
            EXACT_STATE_11,
        )
        assertEquals(EXACT_STATE_11, StateReducer().stateJson())
        // A projeção 1.0 continua sendo o vetor `state_basic` (org.json não
        // preserva ordem: compara o toString normalizado).
        assertEquals(JSONObject(EXACT_STATE_10).toString(), JSONObject(rawJson("state_basic")).toString())
    }

    // UT-2.06: set_single aplica camera.active, incrementa rev e reflete no STATE.
    @Test
    fun ut206_setSingleIncrementsRev() {
        // F6-T01b: a troca de câmera precisa do facing nas caps (D4).
        val r = StateReducer(caps = caps)
        val res = r.applySet(rawJson("set_single")) // {"key":"camera.active","value":"front"}
        val after = res.state
        assertEquals("front", after.camera.active)
        assertEquals(2L, after.rev)
        assertEquals(after, r.state)
        // F6-T01b: a troca de câmera emite captureChange (o F6-T02 consome).
        assertEquals(CaptureChange("front", 1920, 1080, 30), res.captureChange)

        val o = JSONObject(r.stateJson())
        assertEquals(2, o.getLong("rev"))
        assertEquals("front", o.getJSONObject("camera").getString("active"))
        assertEquals(1920, o.getJSONObject("video").getInt("width"))
        assertEquals(1.0, o.getJSONObject("audio").getDouble("gain"), 0.0)
    }

    // UT-2.06: set_list (fps sem mudança + width muda) → um único incremento.
    @Test
    fun ut206_setListSingleIncrement() {
        // F6-T01b: as caps falsas incluem 1280x1080 porque o vetor muda o
        // width sozinho (D4 valida a combinação final (1280, 1080, 30)).
        val r = StateReducer(caps = caps)
        r.applySet(rawJson("set_list")) // [{"video.fps":30},{"video.width":1280}]
        assertEquals(30, r.state.video.fps)
        assertEquals(1280, r.state.video.width)
        assertEquals(1080, r.state.video.height) // intocado
        assertEquals(2L, r.state.rev)
    }

    // UT-2.06: chaves fora do escopo, valores inválidos e JSON malformado
    // não mudam estado nem rev (e logam). F6-T01b: cada uma tem um reason
    // próprio (unsupported/out_of_range), mas o estado continua intocado.
    @Test
    fun ut206_unknownAndInvalidIgnored() {
        val logs = mutableListOf<String>()
        val r = StateReducer(caps = caps) { logs += it }
        r.applySet("""{"key":"audio.gain","value":3}""")        // fora de [0, 2] → out_of_range
        r.applySet("""{"key":"camera.mode","value":"dual"}""")  // Fase 7 → unsupported
        r.applySet("""{"key":"presentation.rotation.back","value":45}""") // fora de 0/90/180/270
        r.applySet("""{"key":"video.fps","value":"fast"}""")    // tipo errado
        r.applySet("isto não é json")
        assertEquals(AppState.initial(), r.state)
        assertEquals(1L, r.state.rev)
        assertTrue("deveria logar os SETs ignorados", logs.isNotEmpty())
    }

    // FT-6.04 (protocolo 1.1 §9): chave totalmente desconhecida é ignorada
    // sem exceção — estado (mesma referência), `rev` e `rejected` inalterados.
    @Test
    fun ft604_unknownKeyIgnored() {
        val r = StateReducer(caps = caps) { } // logger injetado: `Log.d` não existe na JVM
        val before = r.state
        val res = r.applySet("""{"key":"future.thing","value":1}""")
        assertSame(before, res.state)
        assertEquals(before, res.state)
        assertFalse(res.changed)
        assertTrue("chave desconhecida não pode gerar rejected", res.rejected.isEmpty())
        assertEquals(1L, r.state.rev)
    }

    // UT-2.06: SET com o mesmo valor → sem incremento de rev.
    @Test
    fun ut206_noOpSetKeepsRev() {
        val r = StateReducer()
        r.applySet("""{"key":"video.fps","value":30}""")
        r.applySet("""[{"key":"camera.active","value":"back"},{"key":"presentation.mirror.front","value":false}]""")
        assertEquals(1L, r.state.rev)
        assertEquals(EXACT_STATE_11, r.stateJson())
    }

    // UT-2.06: rotação → onRotation só quando a rotação da câmera ativa muda.
    @Test
    fun ut206_rotationCallback() {
        val events = mutableListOf<Int>()
        val r = StateReducer(caps = caps) // F6-T01b: o set_single exige front nas caps
        r.onRotation = { events += it }

        r.applySet("""{"key":"presentation.rotation.back","value":90}""") // ativa = back
        assertEquals(listOf(90), events)
        assertEquals(2L, r.state.rev)

        r.applySet("""{"key":"presentation.rotation.front","value":180}""") // ativa ainda back
        assertEquals(listOf(90), events)
        assertEquals(3L, r.state.rev)

        r.applySet(rawJson("set_single")) // ativa → front (rotação 180)
        assertEquals(listOf(90, 180), events)
        assertEquals(4L, r.state.rev)
        assertEquals("front", r.state.camera.active)
    }

    // UT-2.06: presentation.mirror.* e apresentação geral aplicam e refletem no STATE.
    @Test
    fun ut206_presentationKeys() {
        val r = StateReducer()
        r.applySet(
            """[{"key":"presentation.mirror.back","value":true},
               |{"key":"presentation.rotation.front","value":270}]""".trimMargin(),
        )
        assertTrue(r.state.presentation.mirror.back)
        assertFalse(r.state.presentation.mirror.front)
        assertEquals(0, r.state.presentation.rotation.back)
        assertEquals(270, r.state.presentation.rotation.front)
        assertEquals(2L, r.state.rev) // 1 chamada com mudanças → +1

        val p = JSONObject(r.stateJson()).getJSONObject("presentation")
        assertTrue(p.getJSONObject("mirror").getBoolean("back"))
        assertEquals(270, p.getJSONObject("rotation").getInt("front"))
    }

    // F2-T14 → F6-T01b (regra mudou de propósito, com comentário): o
    // `videoModeLocked` geral saiu; resolução/fps agora são validados contra
    // as caps — modo fora das caps é rejeitado (out_of_range, atômico) e o
    // bitrate continua aplicável direto (D5).
    @Test
    fun f214_sessionLocksVideoModeButAllowsBitrate() {
        val logs = mutableListOf<String>()
        val r = StateReducer(caps = caps, log = { logs += it })

        val res = r.applySet(
            """[{"key":"video.width","value":1280},{"key":"video.height","value":720},{"key":"video.fps","value":24}]""",
        )
        assertFalse(res.changed)
        assertEquals(1920, r.state.video.width)
        assertEquals(1080, r.state.video.height)
        assertEquals(30, r.state.video.fps)
        assertEquals(1L, r.state.rev)
        // 1280x720 existe mas 24 fps não é anunciado naquele modo → atômico:
        // nada aplicado e só a culpada em rejected (D3).
        assertEquals(listOf("video.fps"), res.rejected.map { it.key })
        assertEquals("out_of_range", res.rejected.single().reason)

        r.applySet("""{"key":"video.bitrateKbps","value":6000}""")
        assertEquals(6000, r.state.video.bitrateKbps)
        assertEquals(2L, r.state.rev)
        assertTrue(logs.any { "video.fps" in it })
    }

    // F6-T02 (casos B/F): o par {width,height} num SET em lista é validado
    // pela combinação final (1280x720@30 existe nas caps) — a validação por
    // chave contra os intermediários rejeitava o par (1280x1080 e 1920x720
    // não são modos), bloqueando toda troca de resolução via SET.
    @Test
    fun f6t02_videoPairCombinationApplies() {
        val r = StateReducer(caps = caps) { } // logger injetado: Log.d não existe na JVM

        val res = r.applySet("""[{"key":"video.width","value":1280},{"key":"video.height","value":720}]""")

        assertTrue(res.changed)
        assertEquals(1280, r.state.video.width)
        assertEquals(720, r.state.video.height)
        assertEquals(30, r.state.video.fps)
        assertEquals(2L, r.state.rev) // uma única vez (D2)
        assertTrue(res.rejected.isEmpty())
        val cc = res.captureChange ?: throw AssertionError("captureChange esperado para troca de modo")
        assertEquals("back", cc.facing)
        assertEquals(1280, cc.width)
        assertEquals(720, cc.height)
        assertEquals(30, cc.fps)
    }

    // Combinação inexistente (1000x720 não é modo anunciado): etapa 1 falhou →
    // todas as chaves de vídeo culpadas (D3), atômico (rev igual, nada aplicado).
    @Test
    fun f6t02_videoCombinationMissingModeRejectsAllVideoKeys() {
        val r = StateReducer(caps = caps) { }

        val res = r.applySet("""[{"key":"video.width","value":1000},{"key":"video.height","value":720}]""")

        assertFalse(res.changed)
        assertEquals(1920, r.state.video.width)
        assertEquals(1080, r.state.video.height)
        assertEquals(1L, r.state.rev) // rejeição pura não incrementa rev (D2)
        assertEquals(listOf("video.width", "video.height"), res.rejected.map { it.key })
        assertEquals(listOf("out_of_range", "out_of_range"), res.rejected.map { it.reason })
        assertTrue(res.captureChange == null)
    }

    // Falha fechada preservada (F6-T01b): sem caps, toda chave de vídeo é
    // rejeitada — inclusive fps sozinho (a combinação não tem modos p/ validar).
    @Test
    fun f6t01b_videoKeysFailClosedWithoutCaps() {
        val r = StateReducer(caps = emptyList()) { }

        val res = r.applySet("""{"key":"video.fps","value":24}""")

        assertFalse(res.changed)
        assertEquals(1L, r.state.rev)
        assertEquals(listOf("video.fps"), res.rejected.map { it.key })
        assertEquals("out_of_range", res.rejected.single().reason)
    }

    // F2-T14 → F6-T01b (ajustado, com comentário): a troca de câmera é vetada
    // por canChangeCamera (reason `busy`); com o destino anunciado e o modo
    // atual suportado, a troca aplica no mesmo ciclo e emite captureChange.
    @Test
    fun f214_cameraChangeRequiresSupportedMode() {
        val r = StateReducer(caps = caps) { } // logger injetado: Log.d não existe na JVM
        r.canChangeCamera = { false }

        val blocked = r.applySet("""{"key":"camera.active","value":"front"}""")
        assertFalse(blocked.changed)
        assertEquals("back", r.state.camera.active)
        assertEquals(1L, r.state.rev)
        assertEquals(listOf("camera.active"), blocked.rejected.map { it.key })
        assertEquals("busy", blocked.rejected.single().reason)

        r.canChangeCamera = { true }
        val ok = r.applySet("""{"key":"camera.active","value":"front"}""")
        assertTrue(ok.changed)
        assertEquals("front", r.state.camera.active)
        assertEquals(2L, r.state.rev)
        assertEquals(CaptureChange("front", 1920, 1080, 30), ok.captureChange)
    }

    // UT-6.02 (F6-T01b): SET igual ao estado → no-op: changed=false, mesma
    // referência, rev igual e rejected vazio.
    @Test
    fun ut602_sameValueIsNoop() {
        val r = StateReducer(caps = caps)
        val before = r.state
        val res = r.applySet("""{"key":"video.bitrateKbps","value":8000}""")
        assertFalse(res.changed)
        assertTrue(res.rejected.isEmpty())
        assertSame(before, res.state)
        assertEquals(1L, r.state.rev)
        // no-op em lista: nada muda, rev continua.
        val res2 = r.applySet("""[{"key":"camera.active","value":"back"},{"key":"video.fps","value":30}]""")
        assertFalse(res2.changed)
        assertTrue(res2.rejected.isEmpty())
        assertEquals(1L, r.state.rev)
    }

    // D2: o no-op é do resultado, não de cada item — uma lista que se anula
    // (ida e volta na mesma chave) não incrementa rev nem pede captura.
    @Test
    fun ut602_listThatCancelsItselfIsNoop() {
        val r = StateReducer(caps = caps)
        val before = r.state
        val res = r.applySet(
            """[{"key":"presentation.mirror.back","value":true},""" +
                """{"key":"presentation.mirror.back","value":false}]""",
        )
        assertFalse(res.changed)
        assertTrue(res.rejected.isEmpty())
        assertTrue(res.captureChange == null)
        assertSame(before, r.state)
    }

    // D4: 1080p24 existe, 720p só a 30. Trocar só a resolução levaria a 720p24,
    // que não é um modo anunciado: as chaves que mudam o par são as culpadas.
    @Test
    fun f6t01b_resolutionIncompatibleWithCurrentFpsIsRejected() {
        val r = StateReducer(caps = caps) { }
        assertTrue(r.applySet("""{"key":"video.fps","value":24}""").changed)

        val res = r.applySet("""[{"key":"video.width","value":1280},{"key":"video.height","value":720}]""")

        assertFalse(res.changed)
        assertEquals(VideoState(1920, 1080, 24, 8000), r.state.video)
        assertEquals(2L, r.state.rev)
        assertEquals(listOf("video.width", "video.height"), res.rejected.map { it.key })
    }

    // D4: repetir no SET o fps atual não o torna válido na resolução nova.
    @Test
    fun f6t01b_explicitFpsEqualToCurrentIsValidatedAgainstNewResolution() {
        val r = StateReducer(caps = caps) { }
        assertTrue(r.applySet("""{"key":"video.fps","value":24}""").changed)

        val res = r.applySet(
            """[{"key":"video.width","value":1280},{"key":"video.height","value":720},""" +
                """{"key":"video.fps","value":24}]""",
        )

        assertFalse(res.changed)
        assertEquals(VideoState(1920, 1080, 24, 8000), r.state.video)
        assertEquals(listOf("video.fps"), res.rejected.map { it.key })
    }

    // D4: a combinação final é validada sobre o modo que a troca de câmera
    // deixa (aqui a frontal cai em 900p24), qualquer que seja a ordem da lista.
    @Test
    fun f6t01b_cameraSwitchPlusResolutionNeverYieldsUnannouncedMode() {
        val mixedCaps = listOf(
            CameraCaps("back", listOf(CameraCaps.Mode(1920, 1080, listOf(30)))),
            CameraCaps("front", listOf(
                CameraCaps.Mode(1600, 900, listOf(24)),
                CameraCaps.Mode(1280, 720, listOf(30, 60)),
            )),
        )
        val camera = """{"key":"camera.active","value":"front"}"""
        val size = """{"key":"video.width","value":1280},{"key":"video.height","value":720}"""
        for (set in listOf("[$camera,$size]", "[$size,$camera]")) {
            val r = StateReducer(caps = mixedCaps) { }
            val res = r.applySet(set)
            assertFalse(set, res.changed)
            assertEquals(set, AppState.initial(), r.state)
            assertEquals(set, listOf("video.width", "video.height"), res.rejected.map { it.key })
        }

        val r = StateReducer(caps = mixedCaps) { }
        val ok = r.applySet("""[$camera,$size,{"key":"video.fps","value":30}]""")
        assertTrue(ok.changed)
        assertEquals(VideoState(1280, 720, 30, 8000), r.state.video)
        assertEquals(CaptureChange("front", 1280, 720, 30), ok.captureChange)
    }

    // UT-6.03 (F6-T01b, D3): lista com uma chave inválida → atômico: nada
    // aplicado, rejected só com a culpada e rev igual.
    @Test
    fun ut603_listWithOneInvalidIsAtomic() {
        val r = StateReducer(caps = caps) { } // logger injetado: Log.d não existe na JVM
        val before = r.state
        val res = r.applySet(
            """[{"key":"video.bitrateKbps","value":5000},{"key":"video.fps","value":999}]""",
        )
        assertFalse(res.changed)
        assertSame(before, res.state)
        assertEquals(1L, r.state.rev)
        assertEquals(listOf("video.fps"), res.rejected.map { it.key })
        assertEquals("out_of_range", res.rejected.single().reason)
        assertEquals(8000, r.state.video.bitrateKbps) // a válida NÃO foi aplicada
    }

    // UT-6.04 (F6-T01b): sequência intercalada applySet/applyLocal na mesma
    // chave → estado final = último aplicado (caminho único serializado).
    @Test
    fun ut604_lastArrivalWins() {
        val r = StateReducer(caps = caps)
        r.applySet("""{"key":"presentation.rotation.back","value":90}""")
        r.applyLocal(listOf(SetItem("presentation.rotation.back", SetValue.IntNum(180))))
        assertEquals(180, r.state.presentation.rotation.back)
        assertEquals(3L, r.state.rev)
        r.applySet("""{"key":"presentation.rotation.back","value":270}""")
        r.applyLocal(listOf(SetItem("presentation.rotation.back", SetValue.IntNum(0))))
        assertEquals(0, r.state.presentation.rotation.back)
        assertEquals(5L, r.state.rev)
    }

    // ST-6.01 (F6-T01b): valores extremos são rejeitados (out_of_range) ou
    // viram BadJson no decoder — sem exceção não tratada; estado e rev
    // intocados.
    @Test
    fun st601_extremeValues() {
        val r = StateReducer(caps = caps) { }
        val before = r.state
        val bigString = "x".repeat(1024 * 1024) // 1 MiB
        val payloads = listOf(
            """{"key":"video.bitrateKbps","value":9223372036854775808}""", // 2^63
            "{\"key\":\"camera.active\",\"value\":\"$bigString\"}",
            """{"key":"camera.active","value":3}""", // número onde se espera string
            """{"key":"video.bitrateKbps","value":null}""", // null → BadJson
            """{"key":"camera.active","value":{"deep":{"x":1}}}""", // objeto aninhado → BadJson
            """{"key":"presentation.mirror.back","value":[true]}""", // lista → BadJson
            """{"key":"video.fps"}""", // value ausente → BadJson
        )
        for (p in payloads) {
            val res = r.applySet(p) // não pode lançar
            assertFalse("valor extremo mudou o estado: ${p.take(60)}", res.changed)
            assertEquals(before, r.state)
            assertTrue(
                "reason inesperada: ${res.rejected}",
                res.rejected.all { it.reason in setOf("out_of_range", "unsupported") },
            )
        }
        assertEquals(1L, r.state.rev)
    }

    // ST-6.03 (F6-T01b): payloads de injeção são inertes — todas as chaves
    // rejeitam (ou ignoram, no caso da desconhecida); estado e rev intactos.
    // A revisão do grep (Runtime.exec/ProcessBuilder/File em state/ e
    // service/) está registrada no PROGRESS.md.
    @Test
    fun st603_injectionPayloadsAreInert() {
        val r = StateReducer(caps = caps) { }
        val before = r.state
        val payloads = listOf("\"; rm -rf /\"", "\"\$(reboot)\"", "\"../../x\"")
        val keys = listOf(
            "camera.active", "camera.mode", "video.width", "video.height", "video.fps",
            "video.bitrateKbps", "video.bitrateAuto", "presentation.mirror.back",
            "presentation.mirror.front", "presentation.rotation.back", "presentation.rotation.front",
            "audio.enabled", "audio.gain", "future.thing",
        )
        for (key in keys) {
            for (p in payloads) {
                val res = r.applySet("""{"key":"$key","value":$p}""")
                assertFalse("payload mudou o estado em $key", res.changed)
                if (key == "future.thing") {
                    assertTrue("chave desconhecida não pode gerar rejected", res.rejected.isEmpty())
                } else {
                    assertTrue("faltou rejeição em $key", res.rejected.isNotEmpty())
                }
            }
        }
        assertEquals(before, r.state)
        assertEquals(1L, r.state.rev)
    }

    // F8-T03 (D1): audio.* aplicados, guardados e devolvidos no STATE.
    @Test
    fun f8t03_audioKeysAppliedAndReported() {
        val r = StateReducer(caps = caps) { }
        val res = r.applySet("""[{"key":"audio.enabled","value":false},{"key":"audio.gain","value":1.5}]""")
        assertTrue(res.changed)
        assertTrue(res.rejected.isEmpty())
        assertEquals(false, r.state.audio.enabled)
        assertEquals(1.5, r.state.audio.gain, 0.0)
        assertEquals(2L, r.state.rev)
        assertTrue(r.stateJson().contains("\"audio\":{\"enabled\":false,\"gain\":1.5}"))
        // Inteiro vira ganho decimal; fora da faixa rejeita e não muda nada (atômico).
        assertTrue(r.applySet("""{"key":"audio.gain","value":2}""").changed)
        assertEquals(2.0, r.state.audio.gain, 0.0)
        val bad = r.applySet("""{"key":"audio.gain","value":2.5}""")
        assertFalse(bad.changed)
        assertEquals("out_of_range", bad.rejected.single().reason)
        assertEquals(2.0, r.state.audio.gain, 0.0)
    }

    @Test
    fun f8t03_enableWithoutMicFailsAndVideoUnaffected() {
        val r = StateReducer(caps = caps, initialAudioEnabled = false, micAllowed = { false }) { }
        assertEquals(false, r.state.audio.enabled)
        val res = r.applySet("""{"key":"audio.enabled","value":true}""")
        assertFalse(res.changed)
        assertEquals("failed", res.rejected.single().reason)
        assertEquals(false, r.state.audio.enabled)
        assertEquals(1L, r.state.rev)
    }
}