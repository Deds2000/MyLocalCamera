package com.localcamera.app.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.localcamera.app.protocol.SetItem
import com.localcamera.app.protocol.SetValue
import com.localcamera.app.service.ControlsDebugHook

/**
 * F10-T06: injeta `controls.zoom`/`controls.ev`/`controls.aeLock` na sessão ativa (mesmo reducer
 * do SET do PC). Extras opcionais: `--ef zoom 1.5 --ef ev 1.0 --ez aeLock true`. Só debug; protegido por DUMP.
 */
class ControlsSetReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val items = mutableListOf<SetItem>()
        if (intent.hasExtra("zoom")) items += SetItem("controls.zoom", SetValue.FloatNum(intent.getFloatExtra("zoom", 1f).toDouble()))
        if (intent.hasExtra("ev")) items += SetItem("controls.ev", SetValue.FloatNum(intent.getFloatExtra("ev", 0f).toDouble()))
        if (intent.hasExtra("aeLock")) items += SetItem("controls.aeLock", SetValue.Bool(intent.getBooleanExtra("aeLock", false)))
        // F10-T08: `--es focusTap 0.5,0.5` (acao), `--es focusMode locked|auto`.
        intent.getStringExtra("focusTap")?.let { items += SetItem("controls.focus.tap", SetValue.Str(it)) }
        intent.getStringExtra("focusMode")?.let { items += SetItem("controls.focus.mode", SetValue.Str(it)) }
        val hook = ControlsDebugHook.apply
        Log.i("LcControls", "CONTROLS_SET items=${items.size} sessao=${hook != null}")
        if (hook != null && items.isNotEmpty()) hook(items)
    }
}
