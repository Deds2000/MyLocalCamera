package com.localcamera.app.service

import android.util.Log
import com.localcamera.app.camera.CameraBackend
import com.localcamera.app.camera.LensKind
import com.localcamera.app.camera.LensPlanner
import com.localcamera.app.camera.LensResult
import com.localcamera.app.protocol.FocusState
import com.localcamera.app.state.ControlsEffect
import com.localcamera.app.state.ReducerResult
import com.localcamera.app.state.StateReducer
import com.localcamera.app.state.StateThrottle

/**
 * Liga os `ControlsEffect` do reducer ao backend de câmera e devolve o resultado real ao STATE
 * (F10-T06). `STATE` de arraste (zoom/EV) sai pelo [StateThrottle] (≤ 10/s, último valor nunca
 * se perde). Sem I/O próprio: backend, relógio e agendador são injetados (testável em JVM).
 */
class ControlsDriver(
    private val reducer: StateReducer,
    private val backend: CameraBackend,
    private val nowMs: () -> Long,
    private val schedule: (delayMs: Long, block: () -> Unit) -> Cancellable,
    /** Envia o `STATE` atual (só se a sessão está estabelecida). */
    private val sendState: () -> Unit,
    /** Resultado do backend que mudou o estado/rejeitou: a sessão persiste e envia. */
    private val onReported: (ReducerResult) -> Unit,
    private val log: (String) -> Unit = { Log.i(TAG, it) },
    /** F10-T07: linha `LcLens` (lente, z, ms) que o T13 mede; a sessão liga ao tag `LcLens`. */
    private val lensLog: (String) -> Unit = log,
) {
    private val throttle = StateThrottle()
    private var timer: Cancellable? = null

    /** Lente vinculada ao backend: principal ao (re)abrir; muda quando a troca de lente conclui (T07). */
    @Volatile var boundLens: LensKind = LensKind.MAIN

    // F10-T07 — estado da troca de lente, sempre sob [lensLock]; nunca chama a sessão com ele preso.
    private val lensLock = Any()
    private val queue = LensSwitchQueue()
    private var lensTimer: Cancellable? = null
    private var watchdog: Cancellable? = null
    private var desiredZoom: Double? = null
    private var lensResultSeen = false
    private var lastLensOk = true
    private var switchStartZoom = 0.0

    private fun caps() = reducer.controlsCaps(reducer.state.camera.active)

    /** Efeitos de um resultado do reducer → backend (zoom, EV, AE lock). */
    fun onEffects(effects: List<ControlsEffect>) {
        if (effects.isEmpty()) return
        val zoom = effects.filterIsInstance<ControlsEffect.Zoom>().lastOrNull()
        val queued = synchronized(lensLock) {
            if (zoom != null) desiredZoom = zoom.value
            if (queue.active) { queue.offer(effects); true } else false
        }
        if (queued) return // rebind em curso: o último de cada tipo sai ao fim (coalescência)
        sendFocus(effects)
        send(ControlsPlan.call(effects, boundLens, caps()))
        if (zoom != null) armLensCheck()
    }

    /** Debounce (D2): a troca só dispara com o zoom estável por [LensPlanner.STABLE_MS]. */
    private fun armLensCheck() {
        synchronized(lensLock) {
            lensTimer?.cancel(); lensTimer = null
            val z = desiredZoom ?: return
            if (LensTarget.of(z, boundLens, caps()) == boundLens) return
            lensTimer = schedule(LensPlanner.STABLE_MS) { fireLensSwitch() }
        }
    }

    private fun fireLensSwitch() {
        val target: LensKind
        synchronized(lensLock) {
            lensTimer = null
            val z = desiredZoom ?: return
            target = LensTarget.of(z, boundLens, caps())
            if (target == boundLens || queue.active) return
            switchStartZoom = LensTarget.applicable(z, boundLens, caps())
            queue.begin()
            lensResultSeen = false
            lastLensOk = true
            watchdog?.cancel()
            watchdog = schedule(SWITCH_WATCHDOG_MS) { abortSwitch() }
        }
        lensLog("LcLens troca ${boundLens.code} -> ${target.code} z=$desiredZoom")
        backend.switchLens(target)
    }

    /** Trava de segurança: a troca nunca terminou (câmera reiniciada por fora) → libera a fila. */
    private fun abortSwitch() {
        val pending = synchronized(lensLock) {
            watchdog = null
            if (!queue.active) return
            boundLens = LensKind.MAIN
            queue.end()
        }
        lensLog("LcLens troca abandonada (sem resultado)")
        if (pending.isNotEmpty()) onEffects(pending)
    }

    /** Resultado da troca de lente (antes do `Started` da câmera religada). */
    fun onLensResult(r: LensResult) {
        var report: ReducerResult? = null
        val resetFocus = if (r.reopens) FocusState("auto") else null // rebind: foco volta a auto (D8)
        synchronized(lensLock) {
            if (!queue.active) return
            lensResultSeen = true
            lastLensOk = r.ok
            boundLens = r.kind
        }
        lensLog("LcLens lens=${r.kind.code} z=${reducer.state.controls.zoom} ms=${r.ms} ok=${r.ok}")
        if (!r.ok) {
            // Degrada sem cair: zoom anterior (o que a lente anterior aplicou) + rejected failed.
            val z = synchronized(lensLock) { switchStartZoom.also { desiredZoom = it } }
            report = reducer.reportBackend(lens = r.kind.code, zoom = z, failed = listOf("controls.zoom"), focus = resetFocus)
        } else {
            report = reducer.reportBackend(lens = r.kind.code, focus = resetFocus)
        }
        if (report.changed || report.rejected.isNotEmpty()) onReported(report)
        if (!r.reopens) finishSwitch(reapply = false) // nada religou: nenhum Started virá
    }

    /** Câmera (re)aberta: reaplica zoom/EV salvos da câmera ativa e destrava o AE (D8). */
    fun onStarted() {
        val active = synchronized(lensLock) {
            queue.active.also { if (!it) boundLens = LensKind.MAIN } // start()/switchTo() abrem na principal
        }
        if (active) {
            synchronized(lensLock) { if (!lensResultSeen) boundLens = LensKind.MAIN } // religou por outro motivo
            finishSwitch(reapply = true)
        } else {
            send(ControlsPlan.startCall(reducer.state.controls, boundLens, caps()))
            armLensCheck()
        }
    }

    /** Fim da troca: reaplica o estado na lente vinculada, solta os SETs coalescidos e reavalia. */
    private fun finishSwitch(reapply: Boolean) {
        val (pending, okLens) = synchronized(lensLock) {
            watchdog?.cancel(); watchdog = null
            queue.end() to lastLensOk
        }
        if (reapply) send(ControlsPlan.startCall(reducer.state.controls, boundLens, caps()))
        // Falha de abertura: o zoom coalescido não é repetido (evita laço de tentativas).
        val effects = if (okLens) pending else pending.filter { it !is ControlsEffect.Zoom }
        if (effects.isNotEmpty()) send(ControlsPlan.call(effects, boundLens, caps()))
        armLensCheck()
    }

    /** F10-T08: foco (tap/travar/automático) → backend; lente sem foco → `failed` com foco `auto`. */
    private fun sendFocus(effects: List<ControlsEffect>) {
        when (val d = FocusPlan.decide(effects, boundLens, caps())) {
            null -> {}
            is FocusDecision.Run -> {
                log("LcFocus pedido ${d.request}")
                backend.applyFocus(d.request)
            }
            is FocusDecision.Blocked -> {
                log("LcFocus bloqueado ${d.key} lente=${boundLens.code}")
                val res = reducer.reportBackend(focus = FocusState("auto"), failed = listOf(d.key))
                if (res.changed || res.rejected.isNotEmpty()) onReported(res)
            }
        }
    }

    private fun send(call: ControlsCall) {
        if (call.isEmpty) return
        log("LcControls pedido zoomRatio=${call.zoomRatio} evIndex=${call.evIndex} aeLock=${call.aeLock}")
        backend.applyControls(call.zoomRatio, call.evIndex, call.aeLock)
    }

    /** Resultado real do backend → reducer (`reportBackend`); a sessão recebe via [onReported]. */
    fun onResult(r: com.localcamera.app.camera.ControlsResult) {
        // Zoom de uma lente que vai ser trocada (ou em troca) é transitório: não vira STATE.
        val transient = synchronized(lensLock) {
            queue.active || desiredZoom?.let { LensTarget.of(it, boundLens, caps()) != boundLens } == true
        }
        val r2 = if (transient && "controls.zoom" !in r.failed) r.copy(zoomRatio = null) else r
        val rep = ControlsPlan.report(r2, boundLens, caps(), reducer.state.controls)
        if (rep.isEmpty) return
        val res = reducer.reportBackend(
            lens = rep.lens, focus = rep.focus, zoom = rep.zoom, ev = rep.ev, aeLock = rep.aeLock, failed = rep.failed,
        )
        if (res.changed || res.rejected.isNotEmpty()) onReported(res)
    }

    /** `STATE` de arraste: no máximo um por 100 ms; o pendente sai no prazo com o valor mais recente. */
    fun requestState() {
        val now = synchronized(this) {
            if (throttle.onChange(nowMs())) {
                timer?.cancel(); timer = null
                true
            } else {
                arm()
                false
            }
        }
        if (now) emit() // fora do lock: a sessão chama este driver com o próprio lock
    }

    private fun arm() {
        if (timer != null) return
        val due = throttle.nextDeadline() ?: return
        timer = schedule((due - nowMs()).coerceAtLeast(1L)) { fire() }
    }

    private fun fire() {
        val send = synchronized(this) {
            timer = null
            if (throttle.onTimer(nowMs())) true else { arm(); false }
        }
        if (send) emit()
    }

    private fun emit() {
        val c = reducer.state.controls
        log("LcControls STATE zoom=${c.zoom} lens=${c.lens} ev=${c.ev} aeLock=${c.aeLock}")
        sendState()
    }

    @Synchronized
    fun close() {
        timer?.cancel(); timer = null
        synchronized(lensLock) {
            lensTimer?.cancel(); lensTimer = null
            watchdog?.cancel(); watchdog = null
        }
    }

    companion object {
        private const val TAG = "LcControls"
        private const val SWITCH_WATCHDOG_MS = 8_000L

        /** Só zoom/EV (arraste) sem rejeição nem captura podem ser agregados. */
        fun isDrag(res: ReducerResult): Boolean =
            res.rejected.isEmpty() && res.captureChange == null &&
                res.controlsEffects.isNotEmpty() &&
                res.controlsEffects.all { it is ControlsEffect.Zoom || it is ControlsEffect.Ev }
    }
}
