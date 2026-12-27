package com.secgo.supervisor.protocol

import org.json.JSONArray
import org.json.JSONObject

object OtaProtocol {
    const val KIOSK_PACKAGE = "com.secgo.kiosk"
    const val SUPERVISOR_PACKAGE = "com.secgo.supervisor"
    const val PERMISSION_OTA_CONTROL = "com.secgo.permission.OTA_CONTROL"

    // Kiosk -> Supervisor actions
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

    // Supervisor -> Kiosk actions
    const val ACTION_SUPERVISOR_STATUS = "com.secgo.kiosk.ACTION_SUPERVISOR_STATUS"
    const val ACTION_SUPERVISOR_UPGRADE_PREPARE = "com.secgo.kiosk.ACTION_SUPERVISOR_UPGRADE_PREPARE"
    const val ACTION_REQUEST_DB_BACKUP = "com.secgo.kiosk.ACTION_REQUEST_DB_BACKUP"

    // Extras
    const val EXTRA_PAYLOAD_JSON = "payload_json"
    const val EXTRA_TARGET = "target" // "kiosk" | "supervisor" | "system"
    const val EXTRA_EXPECTED_SHA256 = "expected_sha256"
    const val EXTRA_EXPECTED_VERSION_CODE = "expected_version_code"
    const val EXTRA_IMMEDIATE = "immediate"
    const val EXTRA_PAUSE_DURATION_MS = "pause_duration_ms"
    const val EXTRA_REASON = "reason"
    const val EXTRA_SUCCESS = "success"

    // Default public manifest URL (GitHub Releases latest asset; can be overridden/mirrored)
    const val DEFAULT_MANIFEST_URL =
        "https://github.com/AkarinServer/SecGo/releases/latest/download/ota-manifest.json"
}

enum class SystemOtaState(val wireValue: String) {
    IDLE("idle"),
    CHECKING("checking"),
    AVAILABLE("available"),
    DOWNLOADING("downloading"),
    VERIFYING("verifying"),
    READY_FOR_INSTALL("ready_for_install"),
    INSTALLING("installing"),
    ERROR("error");

    companion object {
        fun fromWire(value: String?): SystemOtaState {
            return entries.firstOrNull { it.wireValue == value } ?: IDLE
        }
    }
}

enum class AppOtaState(val wireValue: String) {
    IDLE("idle"),
    CHECKING("checking"),
    DOWNLOADING("downloading"),
    VERIFYING("verifying"),
    WAITING_IDLE_WINDOW("waiting_idle_window"),
    INSTALLING("installing"),
    VERIFYING_HEALTH("verifying_health"),
    ROLLING_BACK("rolling_back"),
    ERROR("error");

    companion object {
        fun fromWire(value: String?): AppOtaState {
            return entries.firstOrNull { it.wireValue == value } ?: IDLE
        }
    }
}

data class AppArtifact(
    val packageName: String,
    val versionName: String,
    val versionCode: Long,
    val sha256: String,
    val sizeBytes: Long,
    val urls: List<String>,
    val releaseNotes: String = "",
    val autoUpdate: Boolean = true,
    val forceImmediate: Boolean = false,
) {
    companion object {
        fun fromJson(obj: JSONObject?): AppArtifact? {
            if (obj == null) return null
            val packageName = obj.optString("packageName", "").trim()
            val versionName = obj.optString("versionName", "").trim()
            val versionCode = obj.optLong("versionCode", -1L)
            val sha256 = obj.optString("sha256", "").trim().lowercase()
            val sizeBytes = obj.optLong("sizeBytes", 0L)
            val urls = parseStringList(obj.optJSONArray("urls"))
            if (packageName.isEmpty() || versionCode <= 0L || sha256.length != 64 || urls.isEmpty()) {
                return null
            }
            return AppArtifact(
                packageName = packageName,
                versionName = versionName,
                versionCode = versionCode,
                sha256 = sha256,
                sizeBytes = sizeBytes,
                urls = urls,
                releaseNotes = obj.optString("releaseNotes", ""),
                autoUpdate = obj.optBoolean("autoUpdate", true),
                forceImmediate = obj.optBoolean("forceImmediate", false),
            )
        }
    }
}

data class SystemArtifact(
    val romVersion: String,
    val incremental: String,
    val targetDevice: String,
    val sha256: String,
    val sizeBytes: Long,
    val urls: List<String>,
    val minBatteryPercent: Int = 40,
    val requireCharging: Boolean = true,
    val releaseNotes: String = "",
    val autoDownload: Boolean = true,
    // Semi-automatic policy: system OTA NEVER auto-installs even if manifest tries to request it.
    val autoInstall: Boolean = false,
) {
    companion object {
        fun fromJson(obj: JSONObject?): SystemArtifact? {
            if (obj == null) return null
            val romVersion = obj.optString("romVersion", "").trim()
            val incremental = obj.optString("incremental", "").trim()
            val targetDevice = obj.optString("targetDevice", "").trim()
            val sha256 = obj.optString("sha256", "").trim().lowercase()
            val sizeBytes = obj.optLong("sizeBytes", 0L)
            val urls = parseStringList(obj.optJSONArray("urls"))
            if (incremental.isEmpty() || sha256.length != 64 || urls.isEmpty()) {
                return null
            }
            return SystemArtifact(
                romVersion = romVersion.ifEmpty { incremental },
                incremental = incremental,
                targetDevice = targetDevice,
                sha256 = sha256,
                sizeBytes = sizeBytes,
                urls = urls,
                minBatteryPercent = obj.optInt("minBatteryPercent", 40).coerceIn(10, 100),
                requireCharging = obj.optBoolean("requireCharging", true),
                releaseNotes = obj.optString("releaseNotes", ""),
                autoDownload = obj.optBoolean("autoDownload", true),
                autoInstall = false,
            )
        }
    }
}

data class OtaManifest(
    val schemaVersion: Int,
    val generatedAt: String,
    val channel: String,
    val kiosk: AppArtifact?,
    val supervisor: AppArtifact?,
    val system: SystemArtifact?,
) {
    companion object {
        fun parse(rawJson: String): OtaManifest {
            val root = JSONObject(rawJson)
            return OtaManifest(
                schemaVersion = root.optInt("schemaVersion", 1),
                generatedAt = root.optString("generatedAt", ""),
                channel = root.optString("channel", "stable"),
                kiosk = AppArtifact.fromJson(root.optJSONObject("kiosk")),
                supervisor = AppArtifact.fromJson(root.optJSONObject("supervisor")),
                system = SystemArtifact.fromJson(root.optJSONObject("system")),
            )
        }
    }
}

data class KioskHeartbeat(
    val timestampMs: Long,
    val versionCode: Long,
    val versionName: String,
    val cartEmpty: Boolean,
    val hasPendingPayment: Boolean,
    val isForeground: Boolean,
) {
    fun isSafeForAutomaticUpgrade(nowMs: Long, maxStalenessMs: Long = 120_000L): Boolean {
        if (hasPendingPayment) return false
        if (!cartEmpty) return false
        return (nowMs - timestampMs) <= maxStalenessMs
    }

    companion object {
        fun fromJson(raw: String): KioskHeartbeat? {
            return try {
                val obj = JSONObject(raw)
                KioskHeartbeat(
                    timestampMs = obj.optLong("timestampMs", System.currentTimeMillis()),
                    versionCode = obj.optLong("versionCode", 0L),
                    versionName = obj.optString("versionName", ""),
                    cartEmpty = obj.optBoolean("cartEmpty", true),
                    hasPendingPayment = obj.optBoolean("hasPendingPayment", false),
                    isForeground = obj.optBoolean("isForeground", true),
                )
            } catch (_: Exception) {
                null
            }
        }
    }
}

object OtaPolicy {
    /**
     * Built-in GitHub release accelerator mirrors tried in order when downloading from GitHub,
     * with automatic failover to the next mirror and finally direct GitHub.
     * All downloaded packages are verified against expected SHA-256 + matching APK signing cert.
     */
    val DEFAULT_GITHUB_MIRRORS: List<String> = listOf(
        "https://cdn.gh-proxy.org",
        "https://edgeone.gh-proxy.org",
        "https://hk.gh-proxy.org",
        "https://gh-proxy.com",
    )

    /**
     * Parses one or more mirror prefixes separated by commas, semicolons, or whitespace.
     */
    fun parseMirrorPrefixes(mirrorPrefix: String?): List<String> {
        val raw = mirrorPrefix?.trim().orEmpty()
        if (raw.isEmpty()) return emptyList()
        return raw.split(Regex("[,;\\s]+"))
            .map { it.trim().trimEnd('/') }
            .filter { it.startsWith("http://", ignoreCase = true) || it.startsWith("https://", ignoreCase = true) }
            .distinct()
    }

    /**
     * Builds ordered candidate download URLs:
     * 1. Custom mirror prefix(es) from [mirrorPrefix] (comma/newline separated)
     * 2. Built-in [DEFAULT_GITHUB_MIRRORS] (unless [mirrorPrefix] is "direct"/"none" or [includeDefaultMirrors] is false)
     * 3. Original direct URL as final fallback
     */
    fun resolveCandidateUrls(
        urls: List<String>,
        mirrorPrefix: String?,
        includeDefaultMirrors: Boolean = true,
    ): List<String> {
        val rawTrim = mirrorPrefix?.trim()?.lowercase().orEmpty()
        val disableDefaults = rawTrim == "direct" || rawTrim == "none" || rawTrim == "off"
        val customMirrors = parseMirrorPrefixes(mirrorPrefix)
        val effectiveMirrors = LinkedHashSet<String>().apply {
            addAll(customMirrors)
            if (includeDefaultMirrors && !disableDefaults) {
                addAll(DEFAULT_GITHUB_MIRRORS)
            }
        }

        val result = LinkedHashSet<String>()
        for (raw in urls) {
            val u = raw.trim()
            if (u.isEmpty()) continue
            if (isGithubUrl(u)) {
                for (prefix in effectiveMirrors) {
                    if (!u.startsWith(prefix)) {
                        result.add("$prefix/$u")
                    }
                }
            }
            result.add(u)
        }
        return result.toList()
    }

    fun isGithubUrl(url: String): Boolean {
        val lower = url.lowercase()
        return lower.startsWith("https://github.com/") ||
            lower.startsWith("https://raw.githubusercontent.com/") ||
            lower.startsWith("https://objects.githubusercontent.com/")
    }

    fun shouldAutoInstallApp(
        artifact: AppArtifact,
        installedVersionCode: Long,
        badVersions: Set<Long>,
        autoUpdateEnabled: Boolean,
    ): Boolean {
        if (!autoUpdateEnabled && !artifact.forceImmediate) return false
        if (!artifact.autoUpdate && !artifact.forceImmediate) return false
        if (artifact.versionCode <= installedVersionCode) return false
        if (badVersions.contains(artifact.versionCode)) return false
        return true
    }

    fun isWithinWindow(currentHour: Int, startHour: Int, endHour: Int): Boolean {
        if (startHour == endHour) return true // 24h allowed
        return if (startHour < endHour) {
            currentHour in startHour until endHour
        } else {
            currentHour >= startHour || currentHour < endHour
        }
    }

    fun isSystemUpdateApplicable(
        artifact: SystemArtifact,
        currentIncremental: String,
        currentRomVersion: String,
        currentDevice: String,
    ): Boolean {
        if (artifact.targetDevice.isNotBlank() &&
            currentDevice.isNotBlank() &&
            !artifact.targetDevice.equals(currentDevice, ignoreCase = true)
        ) {
            return false
        }
        if (artifact.incremental == currentIncremental) return false
        if (artifact.romVersion.isNotBlank() && artifact.romVersion == currentRomVersion) return false
        return true
    }
}

private fun parseStringList(arr: JSONArray?): List<String> {
    if (arr == null) return emptyList()
    val list = ArrayList<String>(arr.length())
    for (i in 0 until arr.length()) {
        val item = arr.optString(i, "").trim()
        if (item.isNotEmpty()) list.add(item)
    }
    return list
}
