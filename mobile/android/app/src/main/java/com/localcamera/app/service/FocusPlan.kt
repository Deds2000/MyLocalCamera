package com.localcamera.app.service

import com.localcamera.app.camera.FocusRequest
import com.localcamera.app.camera.LensKind
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.state.ControlsEffect

/** Decisão de foco para os efeitos de um resultado do reducer (F10-T08). */
sealed interface FocusDecision {
    data class Run(val request: FocusRequest) : FocusDecision
    /** Lente/câmera sem foco ajustável (defesa do backend; o reducer já rejeita): [key] vira `failed`. */
    data class Blocked(val key: String) : FocusDecision
}

object FocusPlan {
    /** O último efeito de foco vence; `null` se não há. `auto` nunca é bloqueado (é o estado seguro). */
    fun decide(effects: List<ControlsEffect>, bound: LensKind, caps: CameraControlsCaps?): FocusDecision? {
        val e = effects.lastOrNull { it is ControlsEffect.FocusTap || it is ControlsEffect.FocusMode } ?: return null
        val f = caps?.focus
        val usable = f != null && bound.code !in f.noFocusLenses
        return when {
            e is ControlsEffect.FocusTap ->
                if (usable && f.tap) FocusDecision.Run(FocusRequest.Tap(e.x, e.y)) else FocusDecision.Blocked("controls.focus.tap")
            e is ControlsEffect.FocusMode && e.mode == "locked" ->
                if (usable && f.lock) FocusDecision.Run(FocusRequest.Lock) else FocusDecision.Blocked("controls.focus.mode")
            e is ControlsEffect.FocusMode && e.mode == "auto" -> FocusDecision.Run(FocusRequest.Auto)
            else -> null
        }
    }
}
