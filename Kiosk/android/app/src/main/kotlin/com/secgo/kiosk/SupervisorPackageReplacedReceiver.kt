package com.secgo.kiosk

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class SupervisorPackageReplacedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_PACKAGE_REPLACED) return
        val pkg = intent.data?.schemeSpecificPart
        if (pkg == SupervisorBridge.SUPERVISOR_PACKAGE) {
            Log.i("SecGoPkgWatch", "Supervisor replaced; immediately waking SupervisorDaemonService")
            SupervisorBridge.wakeSupervisor(context)
            MainActivity.emitOtaEvent(
                mapOf(
                    "type" to "supervisor_replaced",
                    "timestampMs" to System.currentTimeMillis(),
                ),
            )
        }
    }
}
