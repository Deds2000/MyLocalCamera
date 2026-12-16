package com.localcamera.app.camera

import android.util.Log
import android.util.Size
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import java.util.concurrent.Executor

/**
 * `ImageAnalysis` pequeno que alimenta a prévia do celular (F7-T03, P1–P3).
 * Entra no mesmo `bindToLifecycle` do `Preview` do encoder; escondido ou com a
 * Activity em segundo plano, o analisador só fecha a imagem (sem converter),
 * então ligar/desligar a prévia nunca reinicia a captura.
 */
internal object PreviewAnalysis {

    private const val TAG = "PreviewAnalysis"
    private const val TARGET_WIDTH = 640
    private const val TARGET_HEIGHT = 360

    fun build(executor: Executor): ImageAnalysis {
        val selector = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(
                ResolutionStrategy(
                    Size(TARGET_WIDTH, TARGET_HEIGHT),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                )
            )
            .build()
        val analysis = ImageAnalysis.Builder()
            .setResolutionSelector(selector)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
            .build()
        val gate = PreviewGate()
        analysis.setAnalyzer(executor) { image -> analyze(image, gate) }
        return analysis
    }

    private fun analyze(image: ImageProxy, gate: PreviewGate) {
        try {
            PreviewHub.framesAnalyzed++
            if (!gate.accept(System.nanoTime(), PreviewHub.wanted)) return
            val sink = PreviewHub.sink ?: return
            sink.onFrame(image.toBitmap(), image.imageInfo.rotationDegrees)
            PreviewHub.framesOffered++
        } catch (t: Throwable) {
            // Nunca derruba a captura: perde só este quadro da prévia.
            Log.w(TAG, "quadro da prévia descartado: ${t.javaClass.simpleName}")
        } finally {
            image.close()
        }
    }
}
