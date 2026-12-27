package com.secgo.supervisor.install

import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import com.secgo.supervisor.receiver.InstallResultReceiver
import java.io.File
import java.io.FileInputStream

class SilentApkInstaller(private val context: Context) {
    fun isDeviceOwner(): Boolean {
        return try {
            val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager
            dpm?.isDeviceOwnerApp(context.packageName) == true
        } catch (_: Exception) {
            false
        }
    }

    fun hasSilentInstallPrivilege(): Boolean {
        return context.checkSelfPermission("android.permission.INSTALL_PACKAGES") ==
            PackageManager.PERMISSION_GRANTED || isDeviceOwner()
    }

    fun abandonStaleSessions() {
        try {
            val pi = context.packageManager.packageInstaller
            for (info in pi.mySessions) {
                try {
                    pi.abandonSession(info.sessionId)
                } catch (_: Exception) {
                }
            }
        } catch (_: Exception) {
        }
    }

    fun installApk(
        apkFile: File,
        targetPackage: String,
        targetVersionCode: Long,
        installRole: String, // "kiosk" | "supervisor" | "kiosk_rollback"
        allowDowngrade: Boolean = false,
        deleteSourceAfterWrite: Boolean = false,
    ): Int {
        abandonStaleSessions()
        val packageInstaller = context.packageManager.packageInstaller
        val apkLength = apkFile.length()
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL,
        ).apply {
            setAppPackageName(targetPackage)
            setSize(apkLength)
            if (allowDowngrade) {
                enableDowngradeReflect(this)
            }
        }

        val sessionId = packageInstaller.createSession(params)
        var session: PackageInstaller.Session? = null
        try {
            session = packageInstaller.openSession(sessionId)
            FileInputStream(apkFile).use { input ->
                session.openWrite("base.apk", 0, apkLength).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        output.write(buffer, 0, read)
                    }
                    session.fsync(output)
                }
            }
            if (deleteSourceAfterWrite) {
                try {
                    apkFile.delete()
                } catch (_: Exception) {
                }
            }

            val callbackIntent = Intent(context, InstallResultReceiver::class.java).apply {
                action = InstallResultReceiver.ACTION_INSTALL_RESULT
                putExtra(InstallResultReceiver.EXTRA_TARGET_PACKAGE, targetPackage)
                putExtra(InstallResultReceiver.EXTRA_TARGET_VERSION_CODE, targetVersionCode)
                putExtra(InstallResultReceiver.EXTRA_INSTALL_ROLE, installRole)
                putExtra(InstallResultReceiver.EXTRA_APK_PATH, apkFile.absolutePath)
            }

            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                sessionId,
                callbackIntent,
                flags,
            )

            session.commit(pendingIntent.intentSender)
            Log.i(
                TAG,
                "Committed PackageInstaller sessionId=$sessionId role=$installRole pkg=$targetPackage ver=$targetVersionCode downgrade=$allowDowngrade",
            )
            return sessionId
        } catch (e: Exception) {
            try {
                session?.abandon()
            } catch (_: Exception) {
            }
            throw e
        } finally {
            try {
                session?.close()
            } catch (_: Exception) {
            }
        }
    }

    private fun enableDowngradeReflect(params: PackageInstaller.SessionParams) {
        try {
            val method = params.javaClass.getMethod("setRequestDowngrade", Boolean::class.javaPrimitiveType)
            method.invoke(params, true)
        } catch (e: Exception) {
            Log.w(TAG, "setRequestDowngrade reflection unavailable: ${e.message}")
            try {
                val field = params.javaClass.getField("installFlags")
                val current = field.getInt(params)
                // PackageManager.INSTALL_ALLOW_DOWNGRADE = 0x00000080
                // PackageManager.INSTALL_REQUEST_DOWNGRADE = 0x00000080
                field.setInt(params, current or 0x00000080)
            } catch (e2: Exception) {
                Log.w(TAG, "installFlags downgrade fallback failed: ${e2.message}")
            }
        }
    }

    companion object {
        private const val TAG = "SecGoApkInstaller"
    }
}
