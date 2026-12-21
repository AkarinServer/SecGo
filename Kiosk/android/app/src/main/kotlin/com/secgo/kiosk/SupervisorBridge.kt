package com.secgo.kiosk

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File

object SupervisorBridge {
    private const val TAG = "SecGoSupervisorBridge"

    const val SUPERVISOR_PACKAGE = "com.secgo.supervisor"
    const val SUPERVISOR_SERVICE_CLASS = "com.secgo.supervisor.service.SupervisorDaemonService"
    const val SUPERVISOR_RECEIVER_CLASS = "com.secgo.supervisor.receiver.OtaCommandReceiver"
    const val PERMISSION_OTA_CONTROL = "com.secgo.permission.OTA_CONTROL"

    // Kiosk -> Supervisor
    const val ACTION_KIOSK_HEARTBEAT = "com.secgo.supervisor.ACTION_KIOSK_HEARTBEAT"
    const val ACTION_REQUEST_STATUS = "com.secgo.supervisor.ACTION_REQUEST_STATUS"
    const val ACTION_CHECK_NOW = "com.secgo.supervisor.ACTION_CHECK_NOW"
    const val ACTION_UPDATE_CONFIG = "com.secgo.supervisor.ACTION_UPDATE_CONFIG"
    const val ACTION_PAUSE_WATCHDOG = "com.secgo.supervisor.ACTION_PAUSE_WATCHDOG"
    const val ACTION_RESUME_WATCHDOG = "com.secgo.supervisor.ACTION_RESUME_WATCHDOG"
    const val ACTION_INSTALL_LOCAL_PACKAGE = "com.secgo.supervisor.ACTION_INSTALL_LOCAL_PACKAGE"
    const val ACTION_CONFIRM_SYSTEM_OTA = "com.secgo.supervisor.ACTION_CONFIRM_SYSTEM_OTA"
    const val ACTION_CANCEL_SYSTEM_OTA = "com.secgo.supervisor.ACTION_CANCEL_SYSTEM_OTA"
    const val ACTION_DB_BACKUP_RESULT = "com.secgo.supervisor.ACTION_DB_BACKUP_RESULT"
    const val ACTION_REBOOT_DEVICE = "com.secgo.supervisor.ACTION_REBOOT_DEVICE"

    // Supervisor -> Kiosk
    const val ACTION_SUPERVISOR_STATUS = "com.secgo.kiosk.ACTION_SUPERVISOR_STATUS"
    const val ACTION_SUPERVISOR_UPGRADE_PREPARE = "com.secgo.kiosk.ACTION_SUPERVISOR_UPGRADE_PREPARE"
    const val ACTION_REQUEST_DB_BACKUP = "com.secgo.kiosk.ACTION_REQUEST_DB_BACKUP"

    const val EXTRA_PAYLOAD_JSON = "payload_json"
    const val EXTRA_TARGET = "target"
    const val EXTRA_EXPECTED_SHA256 = "expected_sha256"
    const val EXTRA_IMMEDIATE = "immediate"
    const val EXTRA_PAUSE_DURATION_MS = "pause_duration_ms"
    const val EXTRA_REASON = "reason"
    const val EXTRA_SUCCESS = "success"

    private const val PREFS_NAME = "secgo_supervisor_bridge"
    private const val KEY_LAST_STATUS_JSON = "last_status_json"
    private const val KEY_LAST_STATUS_TIME_MS = "last_status_time_ms"

    fun isSupervisorInstalled(context: Context): Boolean {
        return try {
            context.packageManager.getPackageInfo(SUPERVISOR_PACKAGE, 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    fun wakeSupervisor(context: Context): Boolean {
        if (!isSupervisorInstalled(context)) return false
        return try {
            val svcIntent = Intent(ACTION_REQUEST_STATUS).apply {
                component = ComponentName(SUPERVISOR_PACKAGE, SUPERVISOR_SERVICE_CLASS)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(svcIntent)
            } else {
                context.startService(svcIntent)
            }
            Log.i(TAG, "Woke SupervisorDaemonService")
            true
        } catch (e: Exception) {
            Log.w(TAG, "Direct wakeSupervisor failed, falling back to broadcast: ${e.message}")
            sendExplicitCommand(context, ACTION_REQUEST_STATUS)
        }
    }

    fun sendHeartbeat(
        context: Context,
        cartEmpty: Boolean,
        hasPendingPayment: Boolean,
        isForeground: Boolean,
    ): Boolean {
        if (!isSupervisorInstalled(context)) return false
        val (versionCode, versionName) = getOwnVersionInfo(context)
        val payload = JSONObject()
            .put("timestampMs", System.currentTimeMillis())
            .put("versionCode", versionCode)
            .put("versionName", versionName)
            .put("cartEmpty", cartEmpty)
            .put("hasPendingPayment", hasPendingPayment)
            .put("isForeground", isForeground)
            .toString()

        return sendExplicitCommand(context, ACTION_KIOSK_HEARTBEAT) {
            putExtra(EXTRA_PAYLOAD_JSON, payload)
        }
    }

    fun sendExplicitCommand(
        context: Context,
        action: String,
        configure: (Intent.() -> Unit)? = null,
    ): Boolean {
        if (!isSupervisorInstalled(context)) return false
        return try {
            val intent = Intent(action).apply {
                component = ComponentName(SUPERVISOR_PACKAGE, SUPERVISOR_RECEIVER_CLASS)
                configure?.invoke(this)
            }
            context.sendBroadcast(intent, PERMISSION_OTA_CONTROL)
            true
        } catch (e: Exception) {
            Log.w(TAG, "sendExplicitCommand($action) failed: ${e.message}")
            false
        }
    }

    fun pushLocalPackage(
        context: Context,
        filePath: String,
        target: String,
        expectedSha256: String?,
        immediate: Boolean,
        romVersion: String?,
        releaseNotes: String?,
    ): Boolean {
        if (!isSupervisorInstalled(context)) return false
        val file = File(filePath)
        if (!file.exists() || file.length() == 0L) {
            Log.w(TAG, "pushLocalPackage file missing or empty: $filePath")
            return false
        }
        return try {
            val authority = "${context.packageName}.ota_fileprovider"
            val contentUri = FileProvider.getUriForFile(context, authority, file)
            context.grantUriPermission(
                SUPERVISOR_PACKAGE,
                contentUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
            val intent = Intent(ACTION_INSTALL_LOCAL_PACKAGE).apply {
                component = ComponentName(SUPERVISOR_PACKAGE, SUPERVISOR_RECEIVER_CLASS)
                setDataAndType(contentUri, "application/octet-stream")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                putExtra(EXTRA_TARGET, target)
                if (!expectedSha256.isNullOrBlank()) {
                    putExtra(EXTRA_EXPECTED_SHA256, expectedSha256)
                }
                putExtra(EXTRA_IMMEDIATE, immediate)
                if (!romVersion.isNullOrBlank()) {
                    putExtra("rom_version", romVersion)
                }
                if (!releaseNotes.isNullOrBlank()) {
                    putExtra("release_notes", releaseNotes)
                }
            }
            context.sendBroadcast(intent, PERMISSION_OTA_CONTROL)
            Log.i(TAG, "Pushed local OTA package to Supervisor: target=$target uri=$contentUri")
            true
        } catch (e: Exception) {
            Log.e(TAG, "pushLocalPackage failed: ${e.message}", e)
            false
        }
    }

    fun saveLastStatus(context: Context, json: String) {
        context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LAST_STATUS_JSON, json)
            .putLong(KEY_LAST_STATUS_TIME_MS, System.currentTimeMillis())
            .apply()
    }

    fun getLastStatus(context: Context): String? {
        return context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_LAST_STATUS_JSON, null)
    }

    fun getOwnVersionInfo(context: Context): Pair<Long, String> {
        return try {
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            code to (info.versionName ?: "")
        } catch (_: Exception) {
            0L to ""
        }
    }

    fun getStagingDirPath(context: Context): String {
        val dir = File(context.cacheDir, "ota_staging")
        if (!dir.exists()) dir.mkdirs()
        return dir.absolutePath
    }
}
