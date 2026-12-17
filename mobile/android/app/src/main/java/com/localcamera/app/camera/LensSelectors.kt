package com.localcamera.app.camera

import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.CameraSelector

/** Seletor CameraX por id Camera2 (F10-T07, spike T01: `addCameraFilter` acha a ultra-wide/tele). */
@androidx.annotation.OptIn(markerClass = [ExperimentalCamera2Interop::class])
internal object LensSelectors {
    fun forCameraId(id: String): CameraSelector =
        CameraSelector.Builder()
            .requireLensFacing(CameraSelector.LENS_FACING_BACK)
            .addCameraFilter { infos -> infos.filter { Camera2CameraInfo.from(it).cameraId == id } }
            .build()
}
