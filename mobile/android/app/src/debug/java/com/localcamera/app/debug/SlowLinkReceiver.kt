package com.localcamera.app.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import com.localcamera.app.net.AbrDebugHook

class SlowLinkReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val delay = intent.getIntExtra("delayMs", 300).toLong()
        val seconds = intent.getIntExtra("seconds", 20).coerceIn(1, 120)
        AbrDebugHook.arm(delay, SystemClock.elapsedRealtime() + seconds * 1_000L)
        Log.i("SlowLinkReceiver", "SLOW_LINK delay=$delay seconds=$seconds")
    }
}