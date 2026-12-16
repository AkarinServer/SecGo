package com.secgo.kiosk

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class SupervisorWatchReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        when (action) {
            Intent.ACTION_PACKAGE_REPLACED -> {
                val pkg = intent.data?.schemeSpecificPart
                if (pkg == SupervisorBridge.SUPERVISOR_PACKAGE) {
                    Log.i(TAG, "Supervisor package replaced; waking SupervisorDaemonService")
                    SupervisorBridge.wakeSupervisor(context)
                    MainActivity.emitOtaEvent(
                        mapOf(
                            "type" to "supervisor_replaced",
                            "timestampMs" to System.currentTimeMillis(),
                        ),
                    )
                }
            }
            SupervisorBridge.ACTION_SUPERVISOR_STATUS -> {
                val payload = intent.getStringExtra(SupervisorBridge.EXTRA_PAYLOAD_JSON) ?: return
                SupervisorBridge.saveLastStatus(context, payload)
                MainActivity.emitOtaEvent(
                    mapOf(
                        "type" to "status",
                        "payload" to payload,
                    ),
                )
            }
            SupervisorBridge.ACTION_SUPERVISOR_UPGRADE_PREPARE -> {
                val payload = intent.getStringExtra(SupervisorBridge.EXTRA_PAYLOAD_JSON) ?: "{}"
                Log.i(TAG, "Supervisor preparing self-upgrade: $payload")
                MainActivity.emitOtaEvent(
                    mapOf(
                        "type" to "supervisor_upgrade_prepare",
                        "payload" to payload,
                    ),
                )
            }
            SupervisorBridge.ACTION_REQUEST_DB_BACKUP -> {
                Log.i(TAG, "Supervisor requested pre-OTA DB backup")
                MainActivity.emitOtaEvent(
                    mapOf(
                        "type" to "request_db_backup",
                        "timestampMs" to System.currentTimeMillis(),
                    ),
                )
            }
        }
    }

    companion object {
        private const val TAG = "SecGoSupervisorWatch"
    }
}
