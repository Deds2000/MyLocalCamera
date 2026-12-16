package com.localcamera.app.plugin

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.Outline
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.widget.FrameLayout
import android.widget.ImageView
import com.localcamera.app.camera.PreviewSink
import com.localcamera.app.camera.PreviewTransform
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * View nativa da prévia da câmera (F7-T03, P4/P5) sobreposta à WebView.
 *
 * Posicionada pelo retângulo (em pixels do aparelho, relativo à WebView) que a
 * página informa; o deslocamento da WebView dentro da janela é medido na hora
 * (`getLocationInWindow`), então barra de status/recortes não deslocam a prévia.
 * Não captura toque (a página continua clicável). Todos os métodos públicos,
 * exceto [onFrame], exigem a main thread.
 */
class PreviewOverlay(private val activity: Activity, private val webView: View) : PreviewSink {

    private class Frame(val bitmap: Bitmap, val rotation: Int)

    private val view = ImageView(activity).apply {
        scaleType = ImageView.ScaleType.FIT_CENTER
        setBackgroundColor(BACKGROUND)
        visibility = View.GONE
        isClickable = false
        isFocusable = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val radius = RADIUS_DP * resources.displayMetrics.density
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(v: View, outline: Outline) {
                outline.setRoundRect(0, 0, v.width, v.height, radius)
            }
        }
        clipToOutline = true
    }
    private val pending = AtomicReference<Frame?>(null)
    private val posted = AtomicBoolean(false)
    private var attached = false
    private var userRotation = 0
    private var lastShown: Frame? = null

    // Diagnóstico (getPreviewStats): só números/booleanos.
    @Volatile var framesShown = 0L
        private set
    @Volatile private var lastFrameAtMs = 0L
    @Volatile var visibleFlag = false
        private set
    @Volatile var rect = IntArray(4)
        private set
    private var lastLogMs = 0L

    fun lastFrameAgeMs(): Long = if (lastFrameAtMs == 0L) -1 else SystemClock.elapsedRealtime() - lastFrameAtMs

    /** No máximo 1 linha por segundo (a primeira sempre sai). */
    private fun logLimited(msg: String, force: Boolean = false) {
        val now = SystemClock.elapsedRealtime()
        if (!force && now - lastLogMs < 1000) return
        lastLogMs = now
        Log.i(TAG, msg)
    }

    /** Mostra/move a view para [x],[y],[w],[h] (pixels do aparelho, relativos à WebView). */
    fun show(x: Int, y: Int, w: Int, h: Int) {
        if (w <= 0 || h <= 0) {
            hide()
            return
        }
        val content = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        val web = IntArray(2)
        val host = IntArray(2)
        webView.getLocationInWindow(web)
        content.getLocationInWindow(host)
        val lp = FrameLayout.LayoutParams(w, h).apply {
            leftMargin = web[0] - host[0] + x
            topMargin = web[1] - host[1] + y
        }
        if (!attached) {
            content.addView(view, lp)
            attached = true
        } else {
            view.layoutParams = lp
        }
        view.visibility = View.VISIBLE
        visibleFlag = true
        rect = intArrayOf(x, y, w, h)
        logLimited("rect x=$x y=$y w=$w h=$h attached=$attached")
    }

    fun hide() {
        visibleFlag = false
        logLimited("hide")
        view.visibility = View.GONE
        view.setImageDrawable(null)
        pending.set(null)
        lastShown = null
    }

    /** Espelho da câmera ativa (P5). Girar não se aplica à prévia. */
    fun setMirrored(mirrored: Boolean) {
        view.scaleX = if (mirrored) -1f else 1f
    }

    /** Giro do usuário (STATE `presentation.rotation`): reaplica já ao último quadro, sem reiniciar a câmera. */
    fun setRotation(degrees: Int) {
        userRotation = PreviewTransform.sanitizeUser(degrees)
        lastShown?.let { if (view.visibility == View.VISIBLE) view.setImageBitmap(upright(it)) }
    }

    /** Thread do analisador: guarda só o último quadro; a main aplica a rotação do sensor e exibe. */
    override fun onFrame(bitmap: Bitmap, rotationDegrees: Int) {
        pending.set(Frame(bitmap, rotationDegrees))
        if (!posted.compareAndSet(false, true)) return
        view.post {
            posted.set(false)
            val f = pending.getAndSet(null) ?: return@post
            if (view.visibility != View.VISIBLE) return@post
            lastShown = f
            view.setImageBitmap(upright(f))
            lastFrameAtMs = SystemClock.elapsedRealtime()
            if (++framesShown == 1L) logLimited("primeiro quadro exibido", force = true)
        }
    }

    private fun upright(f: Frame): Bitmap {
        val total = PreviewTransform.totalRotation(f.rotation, userRotation)
        if (total == 0) return f.bitmap
        val m = Matrix().apply { postRotate(total.toFloat()) }
        return Bitmap.createBitmap(f.bitmap, 0, 0, f.bitmap.width, f.bitmap.height, m, false)
    }

    private companion object {
        const val TAG = "PreviewOverlay"
        const val BACKGROUND = 0xFF0B0F14.toInt()
        const val RADIUS_DP = 12f
    }
}
