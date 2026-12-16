package com.localcamera.app.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.localcamera.app.service.CameraBusyHook

class CameraBusyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        CameraBusyHook.busyOnce = true
        Log.i("CameraBusyReceiver", "CAMERA_BUSY_ONCE armed")
    }
}
