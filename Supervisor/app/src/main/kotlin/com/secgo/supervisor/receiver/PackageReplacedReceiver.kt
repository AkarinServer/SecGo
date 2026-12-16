package com.secgo.supervisor.receiver

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.secgo.supervisor.protocol.OtaProtocol
import com.secgo.supervisor.service.SupervisorDaemonService

class PackageReplacedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        when (action) {
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                Log.i("SecGoPkgReplaced", "Supervisor self-replaced; restarting daemon immediately")
                val svcIntent = Intent(context, SupervisorDaemonService::class.java).apply {
                    this.action = SupervisorDaemonService.INTERNAL_ACTION_ENSURE_KIOSK
                }
                SupervisorDaemonService.startServiceCompat(context, svcIntent)
            }
            Intent.ACTION_PACKAGE_REPLACED -> {
                val pkg = intent.data?.schemeSpecificPart
                if (pkg == OtaProtocol.KIOSK_PACKAGE) {
                    Log.i("SecGoPkgReplaced", "Kiosk package replaced; notifying daemon")
                    val svcIntent = Intent(context, SupervisorDaemonService::class.java).apply {
                        this.action = SupervisorDaemonService.INTERNAL_ACTION_KIOSK_REPLACED
                    }
                    SupervisorDaemonService.startServiceCompat(context, svcIntent)
                }
            }
        }
    }
}
