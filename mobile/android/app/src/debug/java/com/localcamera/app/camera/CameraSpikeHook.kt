package com.localcamera.app.camera

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.hardware.camera2.CameraCharacteristics
import org.json.JSONObject

/**
 * F10-T01 (debug-only, nunca em main/release): `adb shell am broadcast -p com.localcamera.app
 * -a com.localcamera.app.debug.CAMERA_SPIKE`. Imprime linhas `LcSpike {json}`; ultima linha `{"done":true,...}`.
 */
class CameraSpikeHook : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        if (running) { Spike.emit(JSONObject().put("t", "busy")); return }
        running = true
        Thread({
            val t0 = System.currentTimeMillis()
            var err: String? = null
            try {
                Spike.emit(JSONObject().put("t", "start").put("sdk", android.os.Build.VERSION.SDK_INT))
                val chars = CameraSpikeInfo.characteristics(app)
                CameraSpikeBind.setContext(app)
                val tested = CameraSpikeBind.run(app, chars)
                val back = CameraCharacteristics.LENS_FACING_BACK
                chars.filter { (id, v) -> id !in tested && (v.first == back || v.first == null) }.keys.forEach { id ->
                    CameraSpikeCamera2.probe(app, id)
                    Thread.sleep(500)
                }
            } catch (e: Throwable) {
                err = e.javaClass.simpleName + ":" + (e.message ?: "").take(120)
            } finally {
                running = false
                Spike.emit(JSONObject().put("done", true).put("err", err ?: JSONObject.NULL)
                    .put("elapsedMs", System.currentTimeMillis() - t0))
            }
        }, "lc-spike").start()
    }

    companion object { @Volatile private var running = false }
}
