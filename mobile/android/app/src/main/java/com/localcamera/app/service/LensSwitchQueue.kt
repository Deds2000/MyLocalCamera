package com.localcamera.app.service

import com.localcamera.app.camera.LensKind
import com.localcamera.app.camera.LensPlanner
import com.localcamera.app.protocol.CameraControlsCaps
import com.localcamera.app.state.ControlsEffect

/**
 * Coalescência durante o rebind de lente (F10-T07): enquanto a câmera religa, os `SET` de
 * zoom/EV/`aeLock` não vão ao backend; só o **último** de cada tipo fica guardado e sai quando a
 * troca termina. Sem I/O, sem relógio (JVM).
 */
class LensSwitchQueue {
    var active = false
        private set
    private var zoom: ControlsEffect.Zoom? = null
    private var ev: ControlsEffect.Ev? = null
    private var ae: ControlsEffect.AeLock? = null

    fun begin() {
        active = true
        zoom = null; ev = null; ae = null
    }

    /** Guarda o último zoom/EV/aeLock de [effects]; ignora os demais efeitos. */
    fun offer(effects: List<ControlsEffect>) {
        for (e in effects) when (e) {
            is ControlsEffect.Zoom -> zoom = e
            is ControlsEffect.Ev -> ev = e
            is ControlsEffect.AeLock -> ae = e
            else -> {}
        }
    }

    /** Encerra a coalescência e devolve o que ficou pendente (ordem fixa: zoom, EV, aeLock). */
    fun end(): List<ControlsEffect> {
        val out = listOfNotNull(zoom, ev, ae)
        active = false
        zoom = null; ev = null; ae = null
        return out
    }
}

/** Escolha da lente-alvo para o zoom pedido (F10 D2), colada ao [LensPlanner] e às lentes anunciadas. */
object LensTarget {
    /** Lente que o zoom [z] pede estando em [bound], já com o debounce cumprido. */
    fun of(z: Double, bound: LensKind, caps: CameraControlsCaps?): LensKind {
        val lenses = ControlsPlan.lenses(caps)
        if (lenses.isEmpty()) return bound
        return LensPlanner.plan(z, bound, lenses, LensPlanner.STABLE_MS, false).lens.kind
    }

    /** Zoom do protocolo realmente aplicável em [bound] (limitado à faixa da lente). */
    fun applicable(z: Double, bound: LensKind, caps: CameraControlsCaps?): Double {
        val ratio = ControlsPlan.zoomRatio(z, bound, caps) ?: return z
        val base = ControlsPlan.lenses(caps).firstOrNull { it.kind == bound }?.base ?: 1.0
        return (ratio * base * 10_000.0).let { Math.round(it) / 10_000.0 }
    }
}
