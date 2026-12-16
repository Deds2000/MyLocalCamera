package com.localcamera.app.store

import org.json.JSONException
import org.json.JSONObject
import java.io.File

data class StreamPrefs(
    val cameraActive: String = "back",
    val width: Int = 1920,
    val height: Int = 1080,
    val fps: Int = 30,
    val bitrateKbps: Int = 8000,
    val bitrateAuto: Boolean = true,
)

/** Preferências de captura (F6-T10). Arquivo de versão futura não é lido nem sobrescrito. */
class StreamPrefsStore(private val file: File, private val log: (String) -> Unit = {}) {

    @Synchronized
    fun load(): StreamPrefs? {
        val json = read() ?: return null
        if (json.optInt("schemaVersion", VERSION) > VERSION) {
            log("prefs_future_version")
            return null
        }
        val d = StreamPrefs()
        val facing = json.optString("cameraActive", d.cameraActive)
        return StreamPrefs(
            cameraActive = if (facing == "front") "front" else "back",
            width = json.optInt("width", d.width),
            height = json.optInt("height", d.height),
            fps = json.optInt("fps", d.fps),
            bitrateKbps = json.optInt("bitrateKbps", d.bitrateKbps).coerceIn(2_000, 20_000),
            bitrateAuto = json.optBoolean("bitrateAuto", d.bitrateAuto),
        )
    }

    @Synchronized
    fun save(prefs: StreamPrefs) {
        val existing = read()
        if (existing != null && existing.optInt("schemaVersion", VERSION) > VERSION) return
        val json = JSONObject()
            .put("schemaVersion", VERSION)
            .put("cameraActive", prefs.cameraActive)
            .put("width", prefs.width)
            .put("height", prefs.height)
            .put("fps", prefs.fps)
            .put("bitrateKbps", prefs.bitrateKbps)
            .put("bitrateAuto", prefs.bitrateAuto)
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(json.toString())
        if (!tmp.renameTo(file)) {
            file.delete()
            if (!tmp.renameTo(file)) log("prefs_write_failed")
        }
    }

    private fun read(): JSONObject? {
        if (!file.exists()) return null
        return try {
            JSONObject(file.readText())
        } catch (e: JSONException) {
            log("prefs_corrupt")
            null
        }
    }

    private companion object {
        const val VERSION = 1
    }
}
