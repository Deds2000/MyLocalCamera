package com.localcamera.app.protocol

import org.json.JSONArray
import org.json.JSONObject

// ---------------------------------------------------------------------------
// Protocolo 1.2: controles de câmera (F10-T03). `caps.cameras[].controls` e
// `STATE.controls`; todos os blocos são opcionais (peer 1.0/1.1 não os envia).
// Codec ligado a Messages.kt (decodeHello/decodeState) e MessagesEncode.kt.
// ---------------------------------------------------------------------------

/** Lente anunciada em `controls.zoom.lenses` (`kind` ∈ ultrawide|main|tele). */
data class ZoomLensCap(val kind: String, val from: Double)
data class ZoomCaps(val min: Double, val max: Double, val step: Double, val lenses: List<ZoomLensCap> = emptyList())
data class EvCaps(val min: Double, val max: Double, val step: Double)
data class FocusCaps(val tap: Boolean = false, val lock: Boolean = false, val noFocusLenses: List<String> = emptyList())

/** `caps.cameras[].controls`: bloco ausente = recurso não suportado nessa câmera. */
data class CameraControlsCaps(
    val zoom: ZoomCaps? = null,
    val ev: EvCaps? = null,
    val aeLock: Boolean = false,
    val focus: FocusCaps? = null,
)

/** Foco em `STATE.controls`: `mode` ∈ auto|tap|locked; `x`,`y` (0..1) só em `tap`. */
data class FocusState(val mode: String = "auto", val x: Double? = null, val y: Double? = null)

/** `STATE.controls` da câmera ativa. */
data class ControlsState(
    val zoom: Double = 1.0,
    val lens: String = "main",
    val ev: Double = 0.0,
    val aeLock: Boolean = false,
    val focus: FocusState = FocusState(),
)

internal fun decodeControlsCaps(o: JSONObject): CameraControlsCaps = CameraControlsCaps(
    zoom = o.optT<JSONObject>("zoom")?.let { z ->
        ZoomCaps(
            z.reqDouble("min"), z.reqDouble("max"), z.reqDouble("step"),
            z.optT<JSONArray>("lenses")?.list()?.map { el ->
                val l = el as? JSONObject ?: throw CodecError.BadJson("lente não é objeto")
                ZoomLensCap(l.req<String>("kind"), l.reqDouble("from"))
            } ?: emptyList(),
        )
    },
    ev = o.optT<JSONObject>("ev")?.let { EvCaps(it.reqDouble("min"), it.reqDouble("max"), it.reqDouble("step")) },
    aeLock = o.optT<Boolean>("aeLock") ?: false,
    focus = o.optT<JSONObject>("focus")?.let { f ->
        FocusCaps(
            tap = f.optT<Boolean>("tap") ?: false,
            lock = f.optT<Boolean>("lock") ?: false,
            noFocusLenses = f.optT<JSONArray>("noFocusLenses")?.list()?.map { el ->
                el as? String ?: throw CodecError.BadJson("campo 'noFocusLenses' com tipo errado")
            } ?: emptyList(),
        )
    },
)

internal fun encodeControlsCaps(c: CameraControlsCaps): JSONObject = JSONObject().apply {
    c.zoom?.let { z ->
        put("zoom", JSONObject().apply {
            put("min", z.min); put("max", z.max); put("step", z.step)
            put("lenses", JSONArray().apply {
                z.lenses.forEach { put(JSONObject().apply { put("kind", it.kind); put("from", it.from) }) }
            })
        })
    }
    c.ev?.let { put("ev", JSONObject().apply { put("min", it.min); put("max", it.max); put("step", it.step) }) }
    put("aeLock", c.aeLock)
    c.focus?.let { f ->
        put("focus", JSONObject().apply {
            put("tap", f.tap); put("lock", f.lock)
            put("noFocusLenses", JSONArray().apply { f.noFocusLenses.forEach { put(it) } })
        })
    }
}

internal fun decodeControlsState(o: JSONObject): ControlsState {
    val f = o.req<JSONObject>("focus")
    return ControlsState(
        zoom = o.reqDouble("zoom"),
        lens = o.req<String>("lens"),
        ev = o.reqDouble("ev"),
        aeLock = o.req<Boolean>("aeLock"),
        focus = FocusState(
            f.req<String>("mode"),
            f.optT<Number>("x")?.toDouble(),
            f.optT<Number>("y")?.toDouble(),
        ),
    )
}

internal fun encodeControlsState(c: ControlsState): JSONObject = JSONObject().apply {
    put("zoom", c.zoom); put("lens", c.lens); put("ev", c.ev); put("aeLock", c.aeLock)
    put("focus", JSONObject().apply {
        put("mode", c.focus.mode)
        c.focus.x?.let { put("x", it) }
        c.focus.y?.let { put("y", it) }
    })
}
