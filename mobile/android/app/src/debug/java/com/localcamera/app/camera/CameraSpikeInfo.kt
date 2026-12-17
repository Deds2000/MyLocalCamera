package com.localcamera.app.camera

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/** F10-T01 (debug-only): saida `LcSpike` (uma linha JSON por objeto) e sondagem de CameraCharacteristics. */
object Spike {
    const val TAG = "LcSpike"
    private const val MAX = 3300

    /** Emite o objeto; se passar de ~3,3 kB, divide as chaves em varias linhas (t/id repetidos + "part"). */
    fun emit(o: JSONObject) {
        val s = o.toString()
        if (s.length <= MAX) { Log.i(TAG, s); return }
        val keys = o.keys().asSequence().toList()
        var part = 0
        var cur = JSONObject().also { head(o, it) }
        for (k in keys) {
            if (k == "t" || k == "id") continue
            val probe = JSONObject(cur.toString()).put(k, o.get(k))
            if (probe.toString().length > MAX && cur.length() > 2) {
                Log.i(TAG, cur.put("part", part++).toString())
                cur = JSONObject().also { head(o, it) }
            }
            cur.put(k, o.get(k))
        }
        Log.i(TAG, cur.put("part", part).toString())
    }

    private fun head(src: JSONObject, dst: JSONObject) {
        if (src.has("t")) dst.put("t", src.get("t"))
        if (src.has("id")) dst.put("id", src.get("id"))
    }

    fun arr(vararg v: Any?): JSONArray = JSONArray().also { a -> v.forEach { a.put(it) } }
    fun floats(f: FloatArray?): Any = if (f == null) JSONObject.NULL else JSONArray().also { a -> f.forEach { a.put(it.toDouble()) } }
    fun ints(f: IntArray?): Any = if (f == null) JSONObject.NULL else JSONArray().also { a -> f.forEach { a.put(it) } }
}

@SuppressLint("NewApi")
object CameraSpikeInfo {
    /** Perguntas 1 e 9: caracteristicas. Retorna o mapa id -> (facing, fisicos) para os que responderam. */
    fun characteristics(ctx: Context): Map<String, Pair<Int?, Set<String>>> {
        val cm = ctx.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val listed = cm.cameraIdList.toSet()
        Spike.emit(JSONObject().put("t", "idList").put("ids", JSONArray(listed.toList())))
        val out = linkedMapOf<String, Pair<Int?, Set<String>>>()
        val ids = (listed + (0..60).map { it.toString() }).toList()
            .sortedWith(compareBy({ it.toIntOrNull() ?: 999 }, { it }))
        val failed = JSONArray()
        for (id in ids) {
            try {
                val c = cm.getCameraCharacteristics(id)
                val phys = c.physicalCameraIds
                out[id] = c.get(CameraCharacteristics.LENS_FACING) to phys
                Spike.emit(describe(id, c, id in listed))
            } catch (e: Throwable) {
                if (id in listed) failed.put(id + ":" + e.javaClass.simpleName)
            }
        }
        Spike.emit(JSONObject().put("t", "charsSummary").put("answered", JSONArray(out.keys.toList()))
            .put("listedButFailed", failed))
        return out
    }

    private fun describe(id: String, c: CameraCharacteristics, listed: Boolean): JSONObject {
        val sz = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val zr = c.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE)
        val ae = c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
        val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)
        val maxZoom = c.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM)
        val active = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
        return JSONObject().put("t", "chars").put("id", id).put("listed", listed)
            .put("facing", c.get(CameraCharacteristics.LENS_FACING) ?: JSONObject.NULL)
            .put("sensorOrientation", c.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: JSONObject.NULL)
            .put("focalLengths", Spike.floats(c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)))
            .put("physicalSizeMm", if (sz == null) JSONObject.NULL else Spike.arr(sz.width.toDouble(), sz.height.toDouble()))
            .put("activeArray", if (active == null) JSONObject.NULL else Spike.arr(active.width(), active.height()))
            .put("zoomRatioRange", if (zr == null) JSONObject.NULL else Spike.arr(zr.lower.toDouble(), zr.upper.toDouble()))
            .put("maxDigitalZoom", maxZoom?.toDouble() ?: JSONObject.NULL)
            .put("minFocusDistance", c.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE)?.toDouble() ?: JSONObject.NULL)
            .put("physicalIds", JSONArray(c.physicalCameraIds.toList()))
            .put("aeCompRange", if (ae == null) JSONObject.NULL else Spike.arr(ae.lower, ae.upper))
            .put("aeCompStep", c.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toString() ?: JSONObject.NULL)
            .put("aeLockAvailable", c.get(CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE) ?: JSONObject.NULL)
            .put("afModes", Spike.ints(c.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES)))
            .put("hwLevel", c.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL) ?: JSONObject.NULL)
            .put("capabilities", Spike.ints(caps))
    }
}
