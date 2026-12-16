package com.localcamera.app.state

import com.localcamera.app.protocol.SetValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * UT-6.01 (F6-T01b): o validador contra a tabela da decisão D4 — cada
 * linha: válido, inválido e nos limites (2000/20000/1999/20001; fps fora da
 * lista; w×h inexistente). Puro JVM (sem Android).
 */
class StateValidatorTest {

    private val caps = listOf(
        CameraCaps("back", listOf(
            CameraCaps.Mode(1920, 1080, listOf(24, 30)),
            CameraCaps.Mode(1280, 1080, listOf(30)), // width de chave única (D4)
            CameraCaps.Mode(1280, 720, listOf(30)),
            CameraCaps.Mode(640, 480, listOf(30)),
        )),
        CameraCaps("front", listOf(
            CameraCaps.Mode(1920, 1080, listOf(30)),
            CameraCaps.Mode(1280, 720, listOf(30)),
        )),
    )
    private val v = StateValidator(caps)
    private val cur = AppState.initial()
    private val allow = { _: String -> true }

    // --- camera.active: facing anunciado, tipo, veto da sessão ---
    @Test
    fun ut601_cameraActive() {
        assertNull(v.check(cur, "camera.active", SetValue.Str("front"), allow))
        assertNull(v.check(cur, "camera.active", SetValue.Str("back"), allow)) // no-op
        assertEquals("out_of_range", v.check(cur, "camera.active", SetValue.Str("side"), allow))
        assertEquals("out_of_range", v.check(cur, "camera.active", SetValue.IntNum(3), allow))
        // facing não anunciado nas caps (só back):
        val onlyBack = StateValidator(listOf(caps[0]))
        assertEquals("unsupported", onlyBack.check(cur, "camera.active", SetValue.Str("front"), allow))
        // veto da sessão → busy:
        assertEquals("busy", v.check(cur, "camera.active", SetValue.Str("front")) { false })
        // no-op vence o veto (estado já é back):
        assertNull(v.check(cur, "camera.active", SetValue.Str("back")) { false })
    }

    // --- camera.mode: single no-op; dual → unsupported (Fase 7) ---
    @Test
    fun ut601_cameraMode() {
        assertNull(v.check(cur, "camera.mode", SetValue.Str("single"), allow))
        assertEquals("unsupported", v.check(cur, "camera.mode", SetValue.Str("dual"), allow))
        assertEquals("out_of_range", v.check(cur, "camera.mode", SetValue.Bool(true), allow))
    }

    // --- video.width/height/fps: modo da câmera ATIVA (D4) ---
    @Test
    fun ut601_videoMode() {
        // fps: 24 existe no modo 1080p; 25/999 não; 30 é no-op.
        assertNull(v.check(cur, "video.fps", SetValue.IntNum(24), allow))
        assertNull(v.check(cur, "video.fps", SetValue.IntNum(30), allow))
        assertEquals("out_of_range", v.check(cur, "video.fps", SetValue.IntNum(25), allow))
        assertEquals("out_of_range", v.check(cur, "video.fps", SetValue.IntNum(999), allow))
        // width de chave única: (1280,1080,30) existe; (1000,1080,30) não.
        assertNull(v.check(cur, "video.width", SetValue.IntNum(1280), allow))
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.IntNum(1000), allow))
        // height de chave única a partir de (1280,1080): (1280,720) existe.
        val at1280 = cur.copy(video = cur.video.copy(width = 1280))
        assertNull(v.check(at1280, "video.height", SetValue.IntNum(720), allow))
        assertEquals("out_of_range", v.check(at1280, "video.height", SetValue.IntNum(480), allow))
        // câmera ativa manda: front não tem 24 fps no 1080p.
        val front = cur.copy(camera = cur.camera.copy(active = "front"))
        assertEquals("out_of_range", v.check(front, "video.fps", SetValue.IntNum(24), allow))
        // tipos errados e absurdos:
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.Str("1280"), allow))
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.FloatNum(1280.5), allow))
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.Bool(true), allow))
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.IntNum(0), allow))
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.IntNum(-1), allow))
        assertEquals("out_of_range", v.check(cur, "video.width", SetValue.IntNum(Long.MAX_VALUE), allow))
    }

    // --- video.bitrateKbps: limites inclusivos [2000, 20000] ---
    @Test
    fun ut601_bitrateBoundaries() {
        assertNull(v.check(cur, "video.bitrateKbps", SetValue.IntNum(2000), allow))
        assertNull(v.check(cur, "video.bitrateKbps", SetValue.IntNum(20000), allow))
        assertNull(v.check(cur, "video.bitrateKbps", SetValue.IntNum(8000), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.IntNum(1999), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.IntNum(20001), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.IntNum(0), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.IntNum(-5), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.Str("8000"), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.FloatNum(7500.5), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateKbps", SetValue.IntNum(Long.MAX_VALUE), allow))
    }

    // --- video.bitrateAuto / presentation.* / audio.* / desconhecida ---
    @Test
    fun ut601_otherKeys() {
        assertNull(v.check(cur, "video.bitrateAuto", SetValue.Bool(true), allow))
        assertNull(v.check(cur, "video.bitrateAuto", SetValue.Bool(false), allow))
        assertEquals("out_of_range", v.check(cur, "video.bitrateAuto", SetValue.IntNum(1), allow))
        assertNull(v.check(cur, "presentation.mirror.back", SetValue.Bool(true), allow))
        assertNull(v.check(cur, "presentation.mirror.front", SetValue.Bool(false), allow))
        assertEquals("out_of_range", v.check(cur, "presentation.mirror.back", SetValue.IntNum(1), allow))
        for (r in listOf(0L, 90L, 180L, 270L)) {
            assertNull(v.check(cur, "presentation.rotation.back", SetValue.IntNum(r), allow))
        }
        assertEquals("out_of_range", v.check(cur, "presentation.rotation.back", SetValue.IntNum(45), allow))
        assertEquals("out_of_range", v.check(cur, "presentation.rotation.back", SetValue.IntNum(-90), allow))
        assertEquals("out_of_range", v.check(cur, "presentation.rotation.front", SetValue.IntNum(360), allow))
        assertEquals("out_of_range", v.check(cur, "presentation.rotation.front", SetValue.Str("90"), allow))
        // F8-T03 (D1): audio.* aceitos; tipo errado e fora de [0, 2] → out_of_range.
        assertNull(v.check(cur, "audio.enabled", SetValue.Bool(false), allow))
        assertNull(v.check(cur, "audio.enabled", SetValue.Bool(true), allow)) // no-op
        assertEquals("out_of_range", v.check(cur, "audio.enabled", SetValue.IntNum(1), allow))
        assertEquals("out_of_range", v.check(cur, "audio.enabled", SetValue.Str("true"), allow))
        for (g in listOf(0.0, 1.0, 2.0)) assertNull(v.check(cur, "audio.gain", SetValue.FloatNum(g), allow))
        assertNull(v.check(cur, "audio.gain", SetValue.IntNum(2), allow))
        assertEquals("out_of_range", v.check(cur, "audio.gain", SetValue.FloatNum(2.01), allow))
        assertEquals("out_of_range", v.check(cur, "audio.gain", SetValue.FloatNum(-0.1), allow))
        assertEquals("out_of_range", v.check(cur, "audio.gain", SetValue.IntNum(3), allow))
        assertEquals("out_of_range", v.check(cur, "audio.gain", SetValue.Bool(true), allow))
        // Sem permissão de microfone: ligar → failed; desligar e no-op seguem válidos.
        val noMic = StateValidator(caps) { false }
        val off = cur.copy(audio = cur.audio.copy(enabled = false))
        assertEquals("failed", noMic.check(off, "audio.enabled", SetValue.Bool(true), allow))
        assertNull(noMic.check(cur, "audio.enabled", SetValue.Bool(false), allow))
        assertNull(noMic.check(off, "audio.enabled", SetValue.Bool(false), allow))
        // FT-6.04: chave desconhecida → null (ignorada sem rejected), qualquer valor.
        assertNull(v.check(cur, "future.thing", SetValue.IntNum(1), allow))
        assertNull(v.check(cur, "future.thing", SetValue.Str("x"), allow))
    }

    // --- modeExists ---
    @Test
    fun ut601_modeExists() {
        assertTrue(v.modeExists("back", 1920, 1080, 30))
        assertTrue(v.modeExists("back", 1920, 1080, 24))
        assertTrue(v.modeExists("back", 1280, 720, 30))
        assertFalse(v.modeExists("back", 1280, 720, 24))
        assertFalse(v.modeExists("back", 1000, 1080, 30))
        assertFalse(v.modeExists("front", 640, 480, 30))
        assertFalse(v.modeExists("side", 1920, 1080, 30))
    }

    // --- pickNearest: mesma proporção, maior ≤ atual; senão o primeiro ---
    @Test
    fun ut601_pickNearest() {
        // 16:9: de 4K → 1080p (front).
        assertEquals(NearestMode(1920, 1080, 30), v.pickNearest("front", 3840, 2160, 30))
        // modo atual existe no destino → o próprio.
        assertEquals(NearestMode(1920, 1080, 30), v.pickNearest("front", 1920, 1080, 30))
        // nada ≤ atual com a mesma proporção → primeiro da proporção.
        val onlyBig = StateValidator(
            listOf(CameraCaps("front", listOf(CameraCaps.Mode(3840, 2160, listOf(24, 30))))),
        )
        assertEquals(NearestMode(3840, 2160, 30), onlyBig.pickNearest("front", 1920, 1080, 30))
        // proporção diferente (atual 4:3, destino só 16:9) → primeiro da câmera.
        assertEquals(NearestMode(1920, 1080, 30), v.pickNearest("front", 640, 480, 30))
        // câmera desconhecida → null.
        assertNull(v.pickNearest("side", 1920, 1080, 30))
    }

    // --- CameraCaps.parse: formato do probe; malformado → vazio (falha fechada) ---
    @Test
    fun ut601_parseCapsJson() {
        val json =
            """{"cameras":[{"id":"0","facing":"back","modes":[{"w":1920,"h":1080,"fps":[30]},{"w":0,"h":1080,"fps":[30]}]},{"id":"1","facing":"front","modes":[]}],"concurrent":false,"audio":true,"codecs":["h264"]}"""
        val parsed = CameraCaps.parse(json)
        assertEquals(listOf("back", "front"), parsed.map { it.facing })
        assertEquals(listOf(CameraCaps.Mode(1920, 1080, listOf(30))), parsed[0].modes) // w=0 descartado
        assertEquals(emptyList<CameraCaps.Mode>(), parsed[1].modes)
        assertEquals(emptyList<CameraCaps>(), CameraCaps.parse("isto não é json"))
        assertEquals(emptyList<CameraCaps>(), CameraCaps.parse(""))
    }
}