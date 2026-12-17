package com.localcamera.app.camera

import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager

/**
 * Descobre o id Camera2 de cada lente traseira (F10-T07), com a mesma detecção por FOV do
 * [ControlsCapsMapper] (a principal é a primeira traseira, como o CameraX abre por padrão).
 */
internal object LensLocator {
    /** Lente → id Camera2 (a principal fica de fora: é o padrão do CameraX). */
    fun backLensIds(cameraManager: CameraManager): Map<LensKind, String> {
        val back = cameraManager.cameraIdList.mapNotNull { id ->
            try {
                val ch = cameraManager.getCameraCharacteristics(id)
                if (ch.get(CameraCharacteristics.LENS_FACING) != CameraCharacteristics.LENS_FACING_BACK) null
                else ControlsCapsProbe.toLensData(id, ch)
            } catch (t: Throwable) {
                null
            }
        }
        val main = back.firstOrNull() ?: return emptyMap()
        return ControlsCapsMapper.detectLenses(main, back.drop(1))
            .filter { it.kind != LensKind.MAIN }
            .associate { it.kind to it.data.id }
    }
}
