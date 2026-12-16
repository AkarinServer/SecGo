package com.secgo.supervisor.config

import android.content.Context
import android.content.SharedPreferences
import com.secgo.supervisor.protocol.OtaProtocol
import org.json.JSONObject

class SupervisorConfig(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    var manifestUrl: String
        get() = prefs.getString(KEY_MANIFEST_URL, OtaProtocol.DEFAULT_MANIFEST_URL)
            ?.takeIf { it.isNotBlank() } ?: OtaProtocol.DEFAULT_MANIFEST_URL
        set(value) = prefs.edit().putString(KEY_MANIFEST_URL, value.trim()).apply()

    var mirrorPrefix: String
        get() = prefs.getString(KEY_MIRROR_PREFIX, "") ?: ""
        set(value) = prefs.edit().putString(KEY_MIRROR_PREFIX, value.trim()).apply()

    var autoAppUpdateEnabled: Boolean
        get() = prefs.getBoolean(KEY_AUTO_APP_UPDATE, true)
        set(value) = prefs.edit().putBoolean(KEY_AUTO_APP_UPDATE, value).apply()

    var autoSystemDownloadEnabled: Boolean
        get() = prefs.getBoolean(KEY_AUTO_SYSTEM_DOWNLOAD, true)
        set(value) = prefs.edit().putBoolean(KEY_AUTO_SYSTEM_DOWNLOAD, value).apply()

    var checkIntervalMinutes: Int
        get() = prefs.getInt(KEY_CHECK_INTERVAL_MIN, 30).coerceIn(5, 1440)
        set(value) = prefs.edit().putInt(KEY_CHECK_INTERVAL_MIN, value.coerceIn(5, 1440)).apply()

    // 0..23; start == end means any idle time is allowed
    var updateWindowStartHour: Int
        get() = prefs.getInt(KEY_WINDOW_START_HOUR, 0).coerceIn(0, 23)
        set(value) = prefs.edit().putInt(KEY_WINDOW_START_HOUR, value.coerceIn(0, 23)).apply()

    var updateWindowEndHour: Int
        get() = prefs.getInt(KEY_WINDOW_END_HOUR, 0).coerceIn(0, 23)
        set(value) = prefs.edit().putInt(KEY_WINDOW_END_HOUR, value.coerceIn(0, 23)).apply()

    var watchdogEnabled: Boolean
        get() = prefs.getBoolean(KEY_WATCHDOG_ENABLED, true)
        set(value) = prefs.edit().putBoolean(KEY_WATCHDOG_ENABLED, value).apply()

    var watchdogGraceSeconds: Int
        get() = prefs.getInt(KEY_WATCHDOG_GRACE_SEC, 45).coerceIn(15, 300)
        set(value) = prefs.edit().putInt(KEY_WATCHDOG_GRACE_SEC, value.coerceIn(15, 300)).apply()

    var maintenancePauseUntilMs: Long
        get() = prefs.getLong(KEY_MAINTENANCE_PAUSE_UNTIL, 0L)
        set(value) = prefs.edit().putLong(KEY_MAINTENANCE_PAUSE_UNTIL, value).apply()

    var lastCheckMs: Long
        get() = prefs.getLong(KEY_LAST_CHECK_MS, 0L)
        set(value) = prefs.edit().putLong(KEY_LAST_CHECK_MS, value).apply()

    var lastError: String?
        get() = prefs.getString(KEY_LAST_ERROR, null)
        set(value) = prefs.edit().putString(KEY_LAST_ERROR, value).apply()

    var pendingHealthCheckTargetVersion: Long
        get() = prefs.getLong(KEY_PENDING_HEALTH_VERSION, -1L)
        set(value) = prefs.edit().putLong(KEY_PENDING_HEALTH_VERSION, value).apply()

    var pendingHealthCheckStartedAtMs: Long
        get() = prefs.getLong(KEY_PENDING_HEALTH_STARTED_AT, 0L)
        set(value) = prefs.edit().putLong(KEY_PENDING_HEALTH_STARTED_AT, value).apply()

    var pendingHealthCheckCrashCount: Int
        get() = prefs.getInt(KEY_PENDING_HEALTH_CRASHES, 0)
        set(value) = prefs.edit().putInt(KEY_PENDING_HEALTH_CRASHES, value).apply()

    var lastGoodKioskVersionCode: Long
        get() = prefs.getLong(KEY_LAST_GOOD_KIOSK_VERSION, -1L)
        set(value) = prefs.edit().putLong(KEY_LAST_GOOD_KIOSK_VERSION, value).apply()

    fun getBadKioskVersions(): Set<Long> = readLongSet(KEY_BAD_KIOSK_VERSIONS)

    fun markBadKioskVersion(versionCode: Long) {
        val next = getBadKioskVersions().toMutableSet()
        next.add(versionCode)
        writeLongSet(KEY_BAD_KIOSK_VERSIONS, next)
    }

    fun getBadSupervisorVersions(): Set<Long> = readLongSet(KEY_BAD_SUPERVISOR_VERSIONS)

    fun markBadSupervisorVersion(versionCode: Long) {
        val next = getBadSupervisorVersions().toMutableSet()
        next.add(versionCode)
        writeLongSet(KEY_BAD_SUPERVISOR_VERSIONS, next)
    }

    fun clearBadVersions() {
        prefs.edit()
            .remove(KEY_BAD_KIOSK_VERSIONS)
            .remove(KEY_BAD_SUPERVISOR_VERSIONS)
            .apply()
    }

    fun applyConfigJson(rawJson: String) {
        val obj = JSONObject(rawJson)
        if (obj.has("manifestUrl")) manifestUrl = obj.optString("manifestUrl", manifestUrl)
        if (obj.has("mirrorPrefix")) mirrorPrefix = obj.optString("mirrorPrefix", mirrorPrefix)
        if (obj.has("autoAppUpdateEnabled")) {
            autoAppUpdateEnabled = obj.optBoolean("autoAppUpdateEnabled", autoAppUpdateEnabled)
        }
        if (obj.has("autoSystemDownloadEnabled")) {
            autoSystemDownloadEnabled =
                obj.optBoolean("autoSystemDownloadEnabled", autoSystemDownloadEnabled)
        }
        if (obj.has("checkIntervalMinutes")) {
            checkIntervalMinutes = obj.optInt("checkIntervalMinutes", checkIntervalMinutes)
        }
        if (obj.has("updateWindowStartHour")) {
            updateWindowStartHour = obj.optInt("updateWindowStartHour", updateWindowStartHour)
        }
        if (obj.has("updateWindowEndHour")) {
            updateWindowEndHour = obj.optInt("updateWindowEndHour", updateWindowEndHour)
        }
        if (obj.has("watchdogEnabled")) {
            watchdogEnabled = obj.optBoolean("watchdogEnabled", watchdogEnabled)
        }
    }

    fun toJson(): JSONObject {
        return JSONObject()
            .put("manifestUrl", manifestUrl)
            .put("mirrorPrefix", mirrorPrefix)
            .put("autoAppUpdateEnabled", autoAppUpdateEnabled)
            .put("autoSystemDownloadEnabled", autoSystemDownloadEnabled)
            .put("checkIntervalMinutes", checkIntervalMinutes)
            .put("updateWindowStartHour", updateWindowStartHour)
            .put("updateWindowEndHour", updateWindowEndHour)
            .put("watchdogEnabled", watchdogEnabled)
            .put("watchdogGraceSeconds", watchdogGraceSeconds)
    }

    private fun readLongSet(key: String): Set<Long> {
        val raw = prefs.getStringSet(key, emptySet()) ?: emptySet()
        return raw.mapNotNull { it.toLongOrNull() }.toSet()
    }

    private fun writeLongSet(key: String, values: Set<Long>) {
        prefs.edit().putStringSet(key, values.map { it.toString() }.toSet()).apply()
    }

    companion object {
        private const val PREFS_NAME = "secgo_supervisor_config"
        private const val KEY_MANIFEST_URL = "manifest_url"
        private const val KEY_MIRROR_PREFIX = "mirror_prefix"
        private const val KEY_AUTO_APP_UPDATE = "auto_app_update"
        private const val KEY_AUTO_SYSTEM_DOWNLOAD = "auto_system_download"
        private const val KEY_CHECK_INTERVAL_MIN = "check_interval_min"
        private const val KEY_WINDOW_START_HOUR = "window_start_hour"
        private const val KEY_WINDOW_END_HOUR = "window_end_hour"
        private const val KEY_WATCHDOG_ENABLED = "watchdog_enabled"
        private const val KEY_WATCHDOG_GRACE_SEC = "watchdog_grace_sec"
        private const val KEY_MAINTENANCE_PAUSE_UNTIL = "maintenance_pause_until"
        private const val KEY_LAST_CHECK_MS = "last_check_ms"
        private const val KEY_LAST_ERROR = "last_error"
        private const val KEY_PENDING_HEALTH_VERSION = "pending_health_version"
        private const val KEY_PENDING_HEALTH_STARTED_AT = "pending_health_started_at"
        private const val KEY_PENDING_HEALTH_CRASHES = "pending_health_crashes"
        private const val KEY_LAST_GOOD_KIOSK_VERSION = "last_good_kiosk_version"
        private const val KEY_BAD_KIOSK_VERSIONS = "bad_kiosk_versions"
        private const val KEY_BAD_SUPERVISOR_VERSIONS = "bad_supervisor_versions"
    }
}
