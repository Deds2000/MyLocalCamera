package com.localcamera.app.service

import android.util.Log
import com.localcamera.app.camera.CameraBackend
import com.localcamera.app.camera.LensKind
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
) {
    private val throttle = StateThrottle()
    private var timer: Cancellable? = null

    /** Lente vinculada ao backend. T06: sempre a principal; o T07 atualiza ao trocar de lente. */
    @Volatile var boundLens: LensKind = LensKind.MAIN

    private fun caps() = reducer.controlsCaps(reducer.state.camera.active)

    /** Efeitos de um resultado do reducer → backend (zoom, EV, AE lock). */
    fun onEffects(effects: List<ControlsEffect>) {
        if (effects.isEmpty()) return
        val call = ControlsPlan.call(effects, boundLens, caps())
        send(call)
    }

    /** Câmera (re)aberta: reaplica zoom/EV salvos da câmera ativa e destrava o AE (D8). */
    fun onStarted() {
        send(ControlsPlan.startCall(reducer.state.controls, boundLens, caps()))
    }

    private fun send(call: ControlsCall) {
        if (call.isEmpty) return
        log("LcControls pedido zoomRatio=${call.zoomRatio} evIndex=${call.evIndex} aeLock=${call.aeLock}")
        backend.applyControls(call.zoomRatio, call.evIndex, call.aeLock)
    }

    /** Resultado real do backend → reducer (`reportBackend`); a sessão recebe via [onReported]. */
    fun onResult(r: com.localcamera.app.camera.ControlsResult) {
        val rep = ControlsPlan.report(r, boundLens, caps(), reducer.state.controls)
        if (rep.isEmpty) return
        val res = reducer.reportBackend(
            lens = rep.lens, zoom = rep.zoom, ev = rep.ev, aeLock = rep.aeLock, failed = rep.failed,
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
    }

    companion object {
        private const val TAG = "LcControls"

        /** Só zoom/EV (arraste) sem rejeição nem captura podem ser agregados. */
        fun isDrag(res: ReducerResult): Boolean =
            res.rejected.isEmpty() && res.captureChange == null &&
                res.controlsEffects.isNotEmpty() &&
                res.controlsEffects.all { it is ControlsEffect.Zoom || it is ControlsEffect.Ev }
    }
}
