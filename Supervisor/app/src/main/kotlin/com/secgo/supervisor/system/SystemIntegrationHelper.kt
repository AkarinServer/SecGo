package com.secgo.supervisor.system

import android.Manifest
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import com.secgo.supervisor.protocol.OtaProtocol
import com.secgo.supervisor.receiver.SecgoDeviceAdminReceiver

/**
 * Privileged Android 10 / RK3399 HST-D1 system fusion helpers.
 *
 * When SecGoSupervisor is prebuilt into /system/priv-app/SecGoSupervisor with
 * privapp-permissions-com.secgo.supervisor.xml (granting WRITE_SECURE_SETTINGS and REBOOT)
 * or granted Device Owner privileges, this helper keeps Kiosk's notification listener active
 * across fresh installs/data clears, preserves USB-scanner + always-on display settings, and
 * supports scheduled idle reboots.
 */
object SystemIntegrationHelper {
    private const val TAG = "SecGoSystemFusion"
    private const val KIOSK_LISTENER_COMPONENT =
        "${OtaProtocol.KIOSK_PACKAGE}/${OtaProtocol.KIOSK_PACKAGE}.SecgoNotificationListenerService"
    private const val KIOSK_LISTENER_SHORT =
        "${OtaProtocol.KIOSK_PACKAGE}/.SecgoNotificationListenerService"

    fun hasWriteSecureSettings(context: Context): Boolean {
        return context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) ==
            PackageManager.PERMISSION_GRANTED
    }

    fun isKioskNotificationListenerEnabled(context: Context): Boolean {
        return try {
            val current = Settings.Secure.getString(
                context.contentResolver,
                "enabled_notification_listeners",
            ) ?: return false
            current.split(':').any { entry ->
                val trimmed = entry.trim()
                trimmed == KIOSK_LISTENER_COMPONENT || trimmed == KIOSK_LISTENER_SHORT
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read enabled_notification_listeners: ${e.message}")
            false
        }
    }

    /**
     * Ensures Kiosk's NotificationListenerService is enabled in Settings.Secure.
     * Succeeds silently when Supervisor holds WRITE_SECURE_SETTINGS (priv-app or pm grant).
     */
    fun ensureKioskNotificationListenerEnabled(context: Context): Boolean {
        if (isKioskNotificationListenerEnabled(context)) return true
        if (!hasWriteSecureSettings(context)) {
            Log.d(TAG, "Skipping auto notification listener grant: WRITE_SECURE_SETTINGS not held")
            return false
        }
        return try {
            val cr = context.contentResolver
            val existing = Settings.Secure.getString(cr, "enabled_notification_listeners")
                ?.trim()
                .orEmpty()
            val updated = if (existing.isEmpty()) {
                KIOSK_LISTENER_COMPONENT
            } else {
                "$existing:$KIOSK_LISTENER_COMPONENT"
            }
            val ok = Settings.Secure.putString(cr, "enabled_notification_listeners", updated)
            Log.i(TAG, "Auto-granted Kiosk NotificationListenerService: ok=$ok")
            ok
        } catch (e: Exception) {
            Log.w(TAG, "Failed to auto-grant Kiosk NotificationListenerService: ${e.message}")
            false
        }
    }

    /**
     * Keeps HST-D1 kiosk runtime defaults active:
     * - show_ime_with_hard_keyboard=1 so USB HID barcode scanner never suppresses touch keyboard
     * - stay_on_while_plugged_in=3 (AC + USB) so kiosk stays awake on power
     */
    fun ensureKioskSystemDefaults(context: Context) {
        if (!hasWriteSecureSettings(context)) return
        val cr = context.contentResolver
        try {
            if (Settings.Secure.getInt(cr, "show_ime_with_hard_keyboard", 0) != 1) {
                Settings.Secure.putInt(cr, "show_ime_with_hard_keyboard", 1)
                Log.i(TAG, "Applied show_ime_with_hard_keyboard=1")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to apply show_ime_with_hard_keyboard: ${e.message}")
        }
        try {
            if (Settings.Global.getInt(cr, Settings.Global.STAY_ON_WHILE_PLUGGED_IN, 0) != 3) {
                Settings.Global.putInt(cr, Settings.Global.STAY_ON_WHILE_PLUGGED_IN, 3)
                Log.i(TAG, "Applied stay_on_while_plugged_in=3")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to apply stay_on_while_plugged_in: ${e.message}")
        }
        try {
            @Suppress("DEPRECATION")
            val key = Settings.Global.WIFI_SLEEP_POLICY
            if (Settings.Global.getInt(cr, key, -1) != 2) {
                Settings.Global.putInt(cr, key, 2)
                Log.i(TAG, "Applied wifi_sleep_policy=2 (NEVER)")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to apply wifi_sleep_policy: ${e.message}")
        }
    }

    fun performIdleReboot(context: Context): Boolean {
        val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager
        if (dpm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            dpm.isDeviceOwnerApp(context.packageName)
        ) {
            try {
                val admin = ComponentName(context, SecgoDeviceAdminReceiver::class.java)
                Log.i(TAG, "Triggering scheduled nightly reboot via DevicePolicyManager")
                dpm.reboot(admin)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "DevicePolicyManager.reboot failed: ${e.message}")
            }
        }

        if (context.checkSelfPermission(Manifest.permission.REBOOT) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            try {
                val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                Log.i(TAG, "Triggering scheduled nightly reboot via PowerManager")
                pm?.reboot("secgo_nightly_maintenance")
                return true
            } catch (e: Exception) {
                Log.w(TAG, "PowerManager.reboot failed: ${e.message}")
            }
        }
        Log.w(TAG, "Nightly reboot skipped: neither Device Owner nor REBOOT permission available")
        return false
    }
}
