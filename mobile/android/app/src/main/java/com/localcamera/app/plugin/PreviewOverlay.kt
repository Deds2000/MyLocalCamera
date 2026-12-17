package com.localcamera.app.plugin

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.Outline
import android.graphics.drawable.GradientDrawable
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.widget.FrameLayout
import android.widget.ImageView
import com.localcamera.app.camera.FramePoint
import com.localcamera.app.camera.PointMapper
import com.localcamera.app.camera.PreviewFit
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
 * Só captura toque quando [setTapEnabled] liga o foco por toque (F10-T09); o toque vira ponto
 * normalizado no quadro codificado (`PointMapper`, mesma tabela dourada do T04) e sai por [onTap].
 * Todos os métodos públicos,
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
        setOnTouchListener { _, ev -> onTouch(ev) }
    }
    private val pending = AtomicReference<Frame?>(null)
    private val posted = AtomicBoolean(false)
    private var attached = false
    private var userRotation = 0
    private var lastShown: Frame? = null
    private var mirrored = false
    private var tapEnabled = false
    private var downX = 0f
    private var downY = 0f
    private val touchSlop = ViewConfiguration.get(activity).scaledTouchSlop

    /** F10-T09: ponto (0..1) no quadro codificado tocado pelo usuário; a main thread chama. */
    var onTap: ((x: Double, y: Double) -> Unit)? = null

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
        this.mirrored = mirrored
        view.scaleX = if (mirrored) -1f else 1f
    }

    /** Liga/desliga o toque para focar (desligado: a view não consome toque). */
    fun setTapEnabled(enabled: Boolean) {
        tapEnabled = enabled
    }

    private fun onTouch(ev: MotionEvent): Boolean {
        if (!tapEnabled || lastShown == null) return false
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> { downX = ev.x; downY = ev.y }
            MotionEvent.ACTION_UP -> if (Math.hypot((ev.x - downX).toDouble(), (ev.y - downY).toDouble()) <= touchSlop) tapAt(ev.x, ev.y)
        }
        return true
    }

    private fun tapAt(localX: Float, localY: Float) {
        val f = lastShown ?: return
        // O toque chega em coordenadas locais (antes do espelho do scaleX); a tabela do PointMapper
        // parte do ponto como o usuário o vê, então reverte o espelho aqui e informa `mirror`.
        val tx = if (mirrored) view.width - localX.toDouble() else localX.toDouble()
        val swap = f.rotation % 180 != 0
        val fw = (if (swap) f.bitmap.height else f.bitmap.width).toDouble()
        val fh = (if (swap) f.bitmap.width else f.bitmap.height).toDouble()
        val p: FramePoint = PointMapper.toFrame(
            tx, localY.toDouble(), view.width.toDouble(), view.height.toDouble(), fw, fh,
            userRotation, mirrored, PreviewFit.CONTAIN,
        ) ?: return // toque nas barras escuras
        showFocusRing(tx.toFloat(), localY)
        onTap?.invoke(p.x, p.y)
    }

    /** Anel de foco curto (sem texto) sobre o ponto tocado. */
    private fun showFocusRing(x: Float, y: Float) {
        val content = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        val lp = view.layoutParams as? FrameLayout.LayoutParams ?: return
        val d = activity.resources.displayMetrics.density
        val size = (RING_DP * d).toInt()
        val ring = View(activity).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setStroke((2 * d).toInt(), RING_COLOR)
            }
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        content.addView(ring, FrameLayout.LayoutParams(size, size).apply {
            leftMargin = (lp.leftMargin + x - size / 2f).toInt()
            topMargin = (lp.topMargin + y - size / 2f).toInt()
        })
        ring.scaleX = 1.5f
        ring.scaleY = 1.5f
        ring.animate().scaleX(1f).scaleY(1f).alpha(0f).setDuration(RING_MS)
            .withEndAction { content.removeView(ring) }.start()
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
        const val RING_DP = 64
        const val RING_MS = 700L
        const val RING_COLOR = 0xFFFFFFFF.toInt()
    }
}
