package com.localcamera.app.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.localcamera.app.service.CaptureReconfigurator

/**
 * Gancho de debug P6 (F6-T02/FT-6.02 — simulação aceita, decisão do
 * usuário 2026-12-11): **só** no source set `debug` (receiver declarado em
 * `src/debug/AndroidManifest.xml`, protegido por `android.permission.DUMP`
 * — só o `adb shell` tem a permissão; convenção "Ganchos de debug" do
 * F6-CARDS). **Nunca no release** (o source set `debug` não entra na
 * variante release).
 *
 * `adb shell am broadcast -a com.localcamera.app.debug.FAIL_NEXT_RECONFIG`
 * arma a falha: a próxima reconfiguração de captura simula `apply=false` →
 * rollback com `STATE` corrigido e `rejected: [{key, failed}]` (vídeo
 * continua).
 */
class ReconfigFaultHook : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        CaptureReconfigurator.failNextApply = true
        Log.i(TAG, "FAIL_NEXT_RECONFIG armed")
    }

    private companion object {
        const val TAG = "ReconfigFaultHook"
    }
}