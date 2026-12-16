package com.secgo.supervisor.receiver

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.secgo.supervisor.service.SupervisorDaemonService

class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED || action == Intent.ACTION_LOCKED_BOOT_COMPLETED) {
            Log.i("SecGoBootReceiver", "Received $action; starting SupervisorDaemonService")
            val svcIntent = Intent(context, SupervisorDaemonService::class.java).apply {
                this.action = SupervisorDaemonService.INTERNAL_ACTION_ENSURE_KIOSK
            }
            SupervisorDaemonService.startServiceCompat(context, svcIntent)
        }
    }
}
