package com.secgo.supervisor.install

import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.RecoverySystem
import android.os.StatFs
import android.util.Log
import com.secgo.supervisor.config.SupervisorConfig
import com.secgo.supervisor.network.OtaDownloader
import com.secgo.supervisor.protocol.OtaPolicy
import com.secgo.supervisor.protocol.SystemArtifact
import com.secgo.supervisor.protocol.SystemOtaState
import com.secgo.supervisor.receiver.SecgoDeviceAdminReceiver
import com.secgo.supervisor.security.PackageVerifier
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.Executors

class SystemOtaManager(private val context: Context) {
    private val storageContext: Context = SupervisorConfig.deviceProtectedContext(context)
    private val prefs: SharedPreferences =
        SupervisorConfig.openDeviceProtectedPrefs(context, PREFS_NAME)

    @Volatile
    var state: SystemOtaState = SystemOtaState.fromWire(prefs.getString(KEY_STATE, null))
        private set

    @Volatile
    var downloadProgressPercent: Int = 0
        private set

    @Volatile
    var lastError: String? = prefs.getString(KEY_LAST_ERROR, null)
        private set

    init {
        reconcileStartupState()
    }

    private fun reconcileStartupState() {
        if (state != SystemOtaState.INSTALLING && state != SystemOtaState.DOWNLOADING && state != SystemOtaState.VERIFYING) {
            return
        }
        val stagedVer = prefs.getString(KEY_STAGED_VERSION, "").orEmpty()
        val stagedInc = prefs.getString(KEY_STAGED_INCREMENTAL, "").orEmpty()
        val currentRom = getCurrentRomVersion()
        val currentInc = getCurrentIncremental()
        val alreadyApplied = (stagedVer.isNotBlank() && stagedVer == currentRom) ||
            (stagedInc.isNotBlank() && stagedInc == currentInc)

        if (alreadyApplied || getStagedPackageFile() == null) {
            getStagedPackageFile()?.delete()
            prefs.edit()
                .remove(KEY_STAGED_PATH)
                .remove(KEY_STAGED_SHA256)
                .remove(KEY_STAGED_VERSION)
                .remove(KEY_STAGED_INCREMENTAL)
                .remove(KEY_RELEASE_NOTES)
                .apply()
            downloadProgressPercent = 0
            updateState(SystemOtaState.IDLE, null)
            Log.i(TAG, "Reconciled startup SystemOtaState to IDLE (applied=$alreadyApplied)")
        } else if (state == SystemOtaState.INSTALLING) {
            downloadProgressPercent = 100
            updateState(
                SystemOtaState.READY_FOR_INSTALL,
                "Previous system OTA install did not complete; package remains staged",
            )
        } else {
            downloadProgressPercent = 0
            updateState(SystemOtaState.IDLE, null)
        }
    }

    private fun hasDirectRecoveryPermission(): Boolean {
        return context.checkSelfPermission("android.permission.RECOVERY") ==
            PackageManager.PERMISSION_GRANTED &&
            context.checkSelfPermission("android.permission.REBOOT") ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun isDeviceOwner(): Boolean {
        return try {
            val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager
            dpm?.isDeviceOwnerApp(context.packageName) == true
        } catch (_: Exception) {
            false
        }
    }

    fun hasRecoveryPrivilege(): Boolean {
        return hasDirectRecoveryPermission() ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && isDeviceOwner())
    }

    fun getCurrentIncremental(): String = Build.VERSION.INCREMENTAL ?: ""

    fun getCurrentRomVersion(): String {
        return readSystemProperty("ro.secgo.rom.version")
            .ifBlank { Build.DISPLAY ?: Build.VERSION.INCREMENTAL ?: "unknown" }
    }

    fun getCurrentDevice(): String {
        return readSystemProperty("ro.product.name")
            .ifBlank { Build.PRODUCT ?: Build.DEVICE ?: "" }
    }

    fun getStagedPackageFile(): File? {
        val path = prefs.getString(KEY_STAGED_PATH, null) ?: return null
        val file = File(path)
        return if (file.exists() && file.length() > 0L) file else null
    }

    fun prepareFromManifest(
        artifact: SystemArtifact,
        mirrorPrefix: String?,
        autoDownload: Boolean,
        onStateChanged: () -> Unit,
    ) {
        if (!OtaPolicy.isSystemUpdateApplicable(
                artifact = artifact,
                currentIncremental = getCurrentIncremental(),
                currentRomVersion = getCurrentRomVersion(),
                currentDevice = getCurrentDevice(),
            )
        ) {
            return
        }

        // Already staged and verified for this exact SHA-256?
        val existingPath = prefs.getString(KEY_STAGED_PATH, null)
        val existingSha = prefs.getString(KEY_STAGED_SHA256, null)
        if (state == SystemOtaState.READY_FOR_INSTALL &&
            existingPath != null &&
            existingSha.equals(artifact.sha256, ignoreCase = true) &&
            File(existingPath).exists()
        ) {
            return
        }

        saveArtifactMeta(artifact)
        if (!autoDownload || !artifact.autoDownload) {
            updateState(SystemOtaState.AVAILABLE, null)
            onStateChanged()
            return
        }

        try {
            val targetFile = resolveStagingFile()
            val spaceError = checkAvailableSpace(targetFile.parentFile ?: targetFile, artifact.sizeBytes)
            if (spaceError != null) {
                updateState(SystemOtaState.ERROR, spaceError)
                onStateChanged()
                return
            }

            updateState(SystemOtaState.DOWNLOADING, null)
            downloadProgressPercent = 0
            onStateChanged()

            OtaDownloader.downloadFile(
                urls = artifact.urls,
                mirrorPrefix = mirrorPrefix,
                destination = targetFile,
            ) { downloaded, total ->
                val pct = if (total > 0L) ((downloaded * 100) / total).toInt().coerceIn(0, 100) else 0
                if (pct != downloadProgressPercent && (pct - downloadProgressPercent >= 5 || pct == 100)) {
                    downloadProgressPercent = pct
                    onStateChanged()
                }
            }

            if (artifact.sizeBytes > 0L && targetFile.length() != artifact.sizeBytes) {
                targetFile.delete()
                updateState(
                    SystemOtaState.ERROR,
                    "System OTA size mismatch: expected=${artifact.sizeBytes}, actual=${targetFile.length()}",
                )
                onStateChanged()
                return
            }

            verifyAndStageFile(
                file = targetFile,
                expectedSha256 = artifact.sha256,
                romVersion = artifact.romVersion,
                incremental = artifact.incremental,
                releaseNotes = artifact.releaseNotes,
                minBatteryPercent = artifact.minBatteryPercent,
                requireCharging = artifact.requireCharging,
                onStateChanged = onStateChanged,
            )
        } catch (e: Exception) {
            Log.e(TAG, "System OTA download/verify failed: ${e.message}", e)
            updateState(SystemOtaState.ERROR, "System OTA download failed: ${e.message}")
            onStateChanged()
        }
    }

    fun stageLocalStream(
        input: InputStream,
        expectedSizeBytes: Long,
        expectedSha256: String?,
        romVersion: String,
        releaseNotes: String,
        onStateChanged: () -> Unit,
    ): Boolean {
        val destFile = resolveStagingFile()
        val partFile = File(destFile.parentFile, "${destFile.name}.part")
        return try {
            val spaceError = checkAvailableSpace(destFile.parentFile ?: destFile, expectedSizeBytes)
            if (spaceError != null) {
                updateState(SystemOtaState.ERROR, spaceError)
                onStateChanged()
                return false
            }
            updateState(SystemOtaState.VERIFYING, null)
            onStateChanged()
            if (partFile.exists()) partFile.delete()
            FileOutputStream(partFile).use { output ->
                input.copyTo(output, bufferSize = 64 * 1024)
                output.fd.sync()
            }
            if (destFile.exists()) destFile.delete()
            if (!partFile.renameTo(destFile)) {
                partFile.copyTo(destFile, overwrite = true)
                partFile.delete()
            }
            val actualSha = PackageVerifier.computeSha256(destFile)
            val shaToCheck = expectedSha256?.takeIf { it.isNotBlank() } ?: actualSha
            verifyAndStageFile(
                file = destFile,
                expectedSha256 = shaToCheck,
                romVersion = romVersion.ifBlank { "manual-local-ota" },
                incremental = romVersion.ifBlank { "manual-local-ota" },
                releaseNotes = releaseNotes,
                minBatteryPercent = 40,
                requireCharging = true,
                onStateChanged = onStateChanged,
            )
        } catch (e: Exception) {
            partFile.delete()
            Log.e(TAG, "stageLocalStream failed: ${e.message}", e)
            updateState(SystemOtaState.ERROR, "Local system OTA staging failed: ${e.message}")
            onStateChanged()
            false
        }
    }

    fun stageLocalPackage(
        sourceFile: File,
        expectedSha256: String?,
        romVersion: String,
        releaseNotes: String,
        onStateChanged: () -> Unit,
    ): Boolean {
        return try {
            val destFile = resolveStagingFile()
            if (sourceFile.canonicalPath != destFile.canonicalPath) {
                val spaceError = checkAvailableSpace(destFile.parentFile ?: destFile, sourceFile.length())
                if (spaceError != null) {
                    updateState(SystemOtaState.ERROR, spaceError)
                    onStateChanged()
                    return false
                }
            }
            updateState(SystemOtaState.VERIFYING, null)
            onStateChanged()
            if (sourceFile.canonicalPath != destFile.canonicalPath) {
                if (destFile.exists()) destFile.delete()
                if (!sourceFile.renameTo(destFile)) {
                    sourceFile.copyTo(destFile, overwrite = true)
                }
            }
            val actualSha = PackageVerifier.computeSha256(destFile)
            val shaToCheck = expectedSha256?.takeIf { it.isNotBlank() } ?: actualSha
            verifyAndStageFile(
                file = destFile,
                expectedSha256 = shaToCheck,
                romVersion = romVersion.ifBlank { "manual-local-ota" },
                incremental = romVersion.ifBlank { "manual-local-ota" },
                releaseNotes = releaseNotes,
                minBatteryPercent = 40,
                requireCharging = true,
                onStateChanged = onStateChanged,
            )
        } catch (e: Exception) {
            Log.e(TAG, "stageLocalPackage failed: ${e.message}", e)
            updateState(SystemOtaState.ERROR, "Local system OTA staging failed: ${e.message}")
            onStateChanged()
            false
        }
    }

    /**
     * Semi-automatic execution entry point: ONLY called when an admin explicitly confirms installation.
     */
    fun confirmAndInstall(
        kioskHasPendingPayment: Boolean,
        bypassPowerCheck: Boolean = false,
        onStateChanged: () -> Unit,
    ): Pair<Boolean, String> {
        if (kioskHasPendingPayment) {
            return false to "Kiosk has a pending payment; cannot reboot for system OTA"
        }
        if (!hasRecoveryPrivilege()) {
            val msg = "Missing RECOVERY/REBOOT priv-app permissions"
            updateState(SystemOtaState.ERROR, msg)
            onStateChanged()
            return false to msg
        }
        val stagedFile = getStagedPackageFile()
            ?: return false to "No staged system OTA package available"
        val expectedSha = prefs.getString(KEY_STAGED_SHA256, null)
        if (expectedSha.isNullOrBlank() || !PackageVerifier.verifySha256(stagedFile, expectedSha)) {
            val msg = "Staged system OTA package failed SHA-256 verification"
            updateState(SystemOtaState.ERROR, msg)
            onStateChanged()
            return false to msg
        }

        if (!bypassPowerCheck) {
            val minBattery = prefs.getInt(KEY_MIN_BATTERY, 40)
            val requireCharging = prefs.getBoolean(KEY_REQUIRE_CHARGING, true)
            val powerCheck = checkPowerSafety(minBattery, requireCharging)
            if (!powerCheck.first) {
                return powerCheck
            }
        }

        return try {
            updateState(SystemOtaState.INSTALLING, null)
            onStateChanged()
            if (hasDirectRecoveryPermission()) {
                Log.i(TAG, "Triggering RecoverySystem.installPackage(${stagedFile.absolutePath})")
                RecoverySystem.installPackage(context, stagedFile)
                true to "Rebooting into Recovery to install system OTA"
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && isDeviceOwner()) {
                val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
                val admin = SecgoDeviceAdminReceiver.componentName(context)
                Log.i(TAG, "Triggering DevicePolicyManager.installSystemUpdate(${stagedFile.absolutePath})")
                dpm.installSystemUpdate(
                    admin,
                    Uri.fromFile(stagedFile),
                    Executors.newSingleThreadExecutor(),
                    object : DevicePolicyManager.InstallSystemUpdateCallback() {
                        override fun onInstallUpdateError(errorCode: Int, errorMessage: String) {
                            val msg = "DeviceOwner installSystemUpdate failed ($errorCode): $errorMessage"
                            Log.e(TAG, msg)
                            updateState(SystemOtaState.ERROR, msg)
                            onStateChanged()
                        }
                    },
                )
                true to "Submitted system OTA via Device Owner API"
            } else {
                val msg = "Missing RECOVERY/REBOOT priv-app permissions or Device Owner role"
                updateState(SystemOtaState.ERROR, msg)
                onStateChanged()
                false to msg
            }
        } catch (e: Exception) {
            val msg = "System OTA trigger failed: ${e.message}"
            Log.e(TAG, msg, e)
            updateState(SystemOtaState.ERROR, msg)
            onStateChanged()
            false to msg
        }
    }

    fun cancelStagedPackage(onStateChanged: () -> Unit) {
        getStagedPackageFile()?.delete()
        prefs.edit()
            .remove(KEY_STAGED_PATH)
            .remove(KEY_STAGED_SHA256)
            .remove(KEY_STAGED_VERSION)
            .remove(KEY_STAGED_INCREMENTAL)
            .remove(KEY_RELEASE_NOTES)
            .apply()
        downloadProgressPercent = 0
        updateState(SystemOtaState.IDLE, null)
        onStateChanged()
    }

    fun toStatusJson(): JSONObject {
        val battery = readBatterySnapshot()
        return JSONObject()
            .put("state", state.wireValue)
            .put("currentRomVersion", getCurrentRomVersion())
            .put("currentIncremental", getCurrentIncremental())
            .put("currentDevice", getCurrentDevice())
            .put("hasRecoveryPrivilege", hasRecoveryPrivilege())
            .put("downloadProgressPercent", downloadProgressPercent)
            .put("stagedRomVersion", prefs.getString(KEY_STAGED_VERSION, ""))
            .put("stagedIncremental", prefs.getString(KEY_STAGED_INCREMENTAL, ""))
            .put("stagedSha256", prefs.getString(KEY_STAGED_SHA256, ""))
            .put("releaseNotes", prefs.getString(KEY_RELEASE_NOTES, ""))
            .put("minBatteryPercent", prefs.getInt(KEY_MIN_BATTERY, 40))
            .put("requireCharging", prefs.getBoolean(KEY_REQUIRE_CHARGING, true))
            .put("batteryPercent", battery.first)
            .put("isCharging", battery.second)
            .put("lastError", lastError ?: JSONObject.NULL)
    }

    private fun verifyAndStageFile(
        file: File,
        expectedSha256: String,
        romVersion: String,
        incremental: String,
        releaseNotes: String,
        minBatteryPercent: Int,
        requireCharging: Boolean,
        onStateChanged: () -> Unit,
    ): Boolean {
        updateState(SystemOtaState.VERIFYING, null)
        onStateChanged()

        if (!PackageVerifier.verifySha256(file, expectedSha256)) {
            file.delete()
            updateState(SystemOtaState.ERROR, "System OTA SHA-256 verification failed")
            onStateChanged()
            return false
        }

        // Verify Android OTA package signature against /system/etc/security/otacerts.zip
        try {
            RecoverySystem.verifyPackage(file, null, null)
        } catch (e: Exception) {
            Log.e(TAG, "RecoverySystem.verifyPackage failed: ${e.message}", e)
            file.delete()
            updateState(
                SystemOtaState.ERROR,
                "System OTA signature check failed (otacerts mismatch): ${e.message}",
            )
            onStateChanged()
            return false
        }

        prefs.edit()
            .putString(KEY_STAGED_PATH, file.absolutePath)
            .putString(KEY_STAGED_SHA256, expectedSha256.lowercase())
            .putString(KEY_STAGED_VERSION, romVersion)
            .putString(KEY_STAGED_INCREMENTAL, incremental)
            .putString(KEY_RELEASE_NOTES, releaseNotes)
            .putInt(KEY_MIN_BATTERY, minBatteryPercent)
            .putBoolean(KEY_REQUIRE_CHARGING, requireCharging)
            .apply()
        downloadProgressPercent = 100
        updateState(SystemOtaState.READY_FOR_INSTALL, null)
        onStateChanged()
        return true
    }

    private fun checkAvailableSpace(targetDir: File, expectedBytes: Long): String? {
        return try {
            if (!targetDir.exists()) targetDir.mkdirs()
            val stat = StatFs(targetDir.absolutePath)
            val available = stat.availableBytes
            val minNeeded = if (expectedBytes > 0L) {
                expectedBytes + MIN_SPACE_HEADROOM_BYTES
            } else {
                MIN_UNKNOWN_SIZE_SPACE_BYTES
            }
            if (available < minNeeded) {
                val availMb = available / (1024 * 1024)
                val needMb = minNeeded / (1024 * 1024)
                "Insufficient storage for system OTA: available=${availMb}MB, required>=${needMb}MB"
            } else {
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "StatFs check skipped: ${e.message}")
            null
        }
    }

    private fun resolveStagingFile(): File {
        val systemOtaDir = File("/data/ota_package")
        if (systemOtaDir.exists() && systemOtaDir.isDirectory && systemOtaDir.canWrite()) {
            return File(systemOtaDir, "secgo_system_update.zip")
        }
        val fallbackDir = File(storageContext.filesDir, "ota")
        fallbackDir.mkdirs()
        return File(fallbackDir, "secgo_system_update.zip")
    }

    private fun saveArtifactMeta(artifact: SystemArtifact) {
        prefs.edit()
            .putString(KEY_STAGED_VERSION, artifact.romVersion)
            .putString(KEY_STAGED_INCREMENTAL, artifact.incremental)
            .putString(KEY_RELEASE_NOTES, artifact.releaseNotes)
            .putInt(KEY_MIN_BATTERY, artifact.minBatteryPercent)
            .putBoolean(KEY_REQUIRE_CHARGING, artifact.requireCharging)
            .apply()
    }

    private fun checkPowerSafety(minBatteryPercent: Int, requireCharging: Boolean): Pair<Boolean, String> {
        val (pct, charging) = readBatterySnapshot()
        if (requireCharging && !charging) {
            return false to "External power / charging is required before installing system OTA"
        }
        if (pct in 0 until minBatteryPercent && !charging) {
            return false to "Battery too low ($pct% < $minBatteryPercent%) for system OTA"
        }
        return true to "ok"
    }

    private fun readBatterySnapshot(): Pair<Int, Boolean> {
        return try {
            val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
            val plugged = intent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
            val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val pct = if (level >= 0 && scale > 0) (level * 100) / scale else -1
            val charging = plugged != 0 ||
                status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            pct to charging
        } catch (_: Exception) {
            -1 to false
        }
    }

    private fun updateState(next: SystemOtaState, error: String?) {
        state = next
        lastError = error
        prefs.edit()
            .putString(KEY_STATE, next.wireValue)
            .putString(KEY_LAST_ERROR, error)
            .apply()
    }

    private fun readSystemProperty(key: String): String {
        return try {
            val clazz = Class.forName("android.os.SystemProperties")
            val get = clazz.getMethod("get", String::class.java, String::class.java)
            (get.invoke(null, key, "") as? String) ?: ""
        } catch (_: Exception) {
            ""
        }
    }

    companion object {
        private const val TAG = "SecGoSystemOta"
        private const val PREFS_NAME = "secgo_system_ota"
        private const val MIN_SPACE_HEADROOM_BYTES = 64L * 1024 * 1024
        private const val MIN_UNKNOWN_SIZE_SPACE_BYTES = 128L * 1024 * 1024
        private const val KEY_STATE = "state"
        private const val KEY_LAST_ERROR = "last_error"
        private const val KEY_STAGED_PATH = "staged_path"
        private const val KEY_STAGED_SHA256 = "staged_sha256"
        private const val KEY_STAGED_VERSION = "staged_version"
        private const val KEY_STAGED_INCREMENTAL = "staged_incremental"
        private const val KEY_RELEASE_NOTES = "release_notes"
        private const val KEY_MIN_BATTERY = "min_battery"
        private const val KEY_REQUIRE_CHARGING = "require_charging"
    }
}
