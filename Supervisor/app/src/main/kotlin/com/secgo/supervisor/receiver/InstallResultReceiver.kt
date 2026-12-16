package com.secgo.supervisor.receiver

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.util.Log
import androidx.core.content.IntentCompat
import com.secgo.supervisor.service.SupervisorDaemonService

class InstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val statusMessage = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""
        val targetPackage = intent.getStringExtra(EXTRA_TARGET_PACKAGE) ?: ""
        val targetVersion = intent.getLongExtra(EXTRA_TARGET_VERSION_CODE, -1L)
        val role = intent.getStringExtra(EXTRA_INSTALL_ROLE) ?: ""

        Log.i(
            "SecGoInstallResult",
            "status=$status role=$role pkg=$targetPackage ver=$targetVersion msg=$statusMessage",
        )

        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            // Only happens when running WITHOUT INSTALL_PACKAGES privilege (non-priv-app dev test)
            val confirmIntent = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
            if (confirmIntent != null) {
                confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                try {
                    context.startActivity(confirmIntent)
                } catch (e: Exception) {
                    Log.e("SecGoInstallResult", "Failed to launch user confirmation UI: ${e.message}")
                }
            }
            return
        }

        val svcIntent = Intent(context, SupervisorDaemonService::class.java).apply {
            action = SupervisorDaemonService.INTERNAL_ACTION_INSTALL_RESULT
            putExtra("status", status)
            putExtra("status_message", statusMessage)
            putExtra("target_package", targetPackage)
            putExtra("target_version_code", targetVersion)
            putExtra("install_role", role)
        }
        SupervisorDaemonService.startServiceCompat(context, svcIntent)
    }

    companion object {
        const val ACTION_INSTALL_RESULT = "com.secgo.supervisor.ACTION_INSTALL_RESULT"
        const val EXTRA_TARGET_PACKAGE = "target_package"
        const val EXTRA_TARGET_VERSION_CODE = "target_version_code"
        const val EXTRA_INSTALL_ROLE = "install_role"
        const val EXTRA_APK_PATH = "apk_path"
    }
}
