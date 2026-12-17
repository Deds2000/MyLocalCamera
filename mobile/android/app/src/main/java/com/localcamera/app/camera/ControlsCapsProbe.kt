package com.localcamera.app.camera

import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build
import android.util.Log
import com.localcamera.app.protocol.CameraControlsCaps

/**
 * Lê as `CameraCharacteristics` e devolve `controls` por id de câmera (F10-T05). Só a primeira câmera
 * de cada facing (a que o CameraX abre por padrão) recebe `controls`; lentes extras entram em `zoom.lenses`.
 */
internal object ControlsCapsProbe {
    private const val TAG = "ControlsCaps"

    fun probe(cameraManager: CameraManager): Map<String, CameraControlsCaps> {
        val data = cameraManager.cameraIdList.mapNotNull { id ->
            try {
                toLensData(id, cameraManager.getCameraCharacteristics(id))
            } catch (t: Throwable) {
                null // câmera sem dados legíveis: não anuncia controles
            }
        }
        val result = linkedMapOf<String, CameraControlsCaps>()
        for (back in listOf(true, false)) {
            val group = data.filter { it.back == back }
            val main = group.firstOrNull() ?: continue
            result[main.id] = ControlsCapsMapper.map(main, group.drop(1))
        }
        Log.i(TAG, "controls caps: ${result.values.joinToString { summary(it) }}")
        return result
    }

    private fun summary(c: CameraControlsCaps): String =
        "zoom=${c.zoom?.min}-${c.zoom?.max} lenses=${c.zoom?.lenses?.joinToString("/") { it.kind }} " +
            "ev=${c.ev != null} aeLock=${c.aeLock} af=${c.focus?.tap}"

    internal fun toLensData(id: String, ch: CameraCharacteristics): LensData? {
        val facing = ch.get(CameraCharacteristics.LENS_FACING)
        if (facing != CameraCharacteristics.LENS_FACING_BACK && facing != CameraCharacteristics.LENS_FACING_FRONT) return null
        val focal = ch.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull() ?: return null
        val size = ch.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE) ?: return null
        val zoomMin: Double
        val zoomMax: Double
        val ratio = if (Build.VERSION.SDK_INT >= 30) ch.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE) else null
        if (ratio != null) {
            zoomMin = ratio.lower.toDouble(); zoomMax = ratio.upper.toDouble()
        } else {
            zoomMin = 1.0
            zoomMax = (ch.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM) ?: 1f).toDouble()
        }
        val range = ch.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
        val step = ch.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)
        return LensData(
            id = id,
            back = facing == CameraCharacteristics.LENS_FACING_BACK,
            focalMm = focal.toDouble(),
            sensorWidthMm = size.width.toDouble(),
            sensorHeightMm = size.height.toDouble(),
            zoomMin = zoomMin,
            zoomMax = zoomMax,
            minFocusDistance = (ch.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f).toDouble(),
            aeMinIndex = range?.lower ?: 0,
            aeMaxIndex = range?.upper ?: 0,
            aeStep = step?.toDouble() ?: 0.0,
            aeLockAvailable = ch.get(CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE) == true,
        )
    }
}
