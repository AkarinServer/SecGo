package com.secgo.supervisor.receiver

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.secgo.supervisor.service.SupervisorDaemonService

class OtaCommandReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val svcIntent = Intent(context, SupervisorDaemonService::class.java).apply {
            this.action = action
            data = intent.data
            if (intent.extras != null) {
                putExtras(intent.extras!!)
            }
            if ((intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION) != 0) {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        SupervisorDaemonService.startServiceCompat(context, svcIntent)
    }
}
