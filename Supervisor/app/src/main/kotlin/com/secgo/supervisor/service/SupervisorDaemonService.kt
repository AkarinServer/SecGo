package com.secgo.supervisor.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.StatFs
import android.util.Log
import com.secgo.supervisor.R
import com.secgo.supervisor.cloud.CloudAgentClient
import com.secgo.supervisor.cloud.CloudCommand
import com.secgo.supervisor.config.SupervisorConfig
import com.secgo.supervisor.install.SilentApkInstaller
import com.secgo.supervisor.install.SystemOtaManager
import com.secgo.supervisor.network.OtaDownloader
import com.secgo.supervisor.protocol.AppArtifact
import com.secgo.supervisor.protocol.AppOtaState
import com.secgo.supervisor.protocol.KioskHeartbeat
import com.secgo.supervisor.protocol.OtaPolicy
import com.secgo.supervisor.protocol.OtaProtocol
import com.secgo.supervisor.security.PackageVerifier
import com.secgo.supervisor.system.SystemIntegrationHelper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.Calendar
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class SupervisorDaemonService : Service() {
    private lateinit var storageContext: Context
    private lateinit var config: SupervisorConfig
    private lateinit var apkInstaller: SilentApkInstaller
    private lateinit var systemOtaManager: SystemOtaManager
    private lateinit var executor: ScheduledExecutorService
    private lateinit var otaExecutor: ExecutorService
    private lateinit var cloudExecutor: ScheduledExecutorService
    private val cloudClient = CloudAgentClient()
    private val cloudHeartbeatInFlight = AtomicBoolean(false)

    private val checkInProgress = AtomicBoolean(false)

    @Volatile
    private var appOtaState: AppOtaState = AppOtaState.IDLE

    @Volatile
    private var appOtaDetail: String = ""

    @Volatile
    private var lastKioskHeartbeat: KioskHeartbeat? = null

    @Volatile
    private var lastRelaunchAttemptMs: Long = 0L

    @Volatile
    private var lastPeriodicCheckMs: Long = 0L

    @Volatile
    private var nightlyBackupInFlightDay: Int = 0

    @Volatile
    private var lastNightlyBackupTriggeredAtMs: Long = 0L

    @Volatile
    private var consecutiveHealthyHeartbeats: Int = 0

    @Volatile
    private var pendingDeferredKioskArtifact: PendingLocalKioskInstall? = null

    @Volatile
    private var pendingSafeReboot: PendingSafeReboot? = null

    private data class PendingSafeReboot(
        val commandId: String?,
        val requestedAtMs: Long,
    )

    private data class PendingLocalKioskInstall(
        val apkFile: File,
        val versionCode: Long,
        val versionName: String,
        val immediate: Boolean,
    )

    override fun onCreate() {
        super.onCreate()
        storageContext = SupervisorConfig.deviceProtectedContext(this)
        config = SupervisorConfig(this)
        apkInstaller = SilentApkInstaller(this)
        systemOtaManager = SystemOtaManager(this)
        executor = Executors.newSingleThreadScheduledExecutor()
        otaExecutor = Executors.newSingleThreadExecutor()
        cloudExecutor = Executors.newSingleThreadScheduledExecutor()
        // Prevent the 5s first watchdog tick from duplicating the 20s startup OTA check
        lastPeriodicCheckMs = System.currentTimeMillis()

        startForegroundNotification()
        SystemIntegrationHelper.ensureKioskNotificationListenerEnabled(this)
        SystemIntegrationHelper.ensureKioskSystemDefaults(this)
        reclaimOtaStorage(allowDropRollbackSnapshot = true)
        snapshotCurrentKioskIfNeeded()

        // Watchdog + heartbeat tick every 15 seconds
        executor.scheduleWithFixedDelay(
            { runWatchdogTick() },
            5L,
            15L,
            TimeUnit.SECONDS,
        )

        // CloudServer resilience heartbeat every 30 seconds (works even if Kiosk crashes!)
        cloudExecutor.scheduleWithFixedDelay(
            { runCloudHeartbeatTick() },
            10L,
            30L,
            TimeUnit.SECONDS,
        )

        // Single initial OTA check 20 seconds after daemon startup on dedicated otaExecutor
        executor.schedule(
            { scheduleOtaCheck(force = false) },
            20L,
            TimeUnit.SECONDS,
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        if (action != null) {
            executor.execute { handleIntentAction(action, intent) }
        } else {
            executor.execute { broadcastStatusToKiosk() }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        executor.shutdownNow()
        otaExecutor.shutdownNow()
        cloudExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun startForegroundNotification() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.notif_channel_name),
                NotificationManager.IMPORTANCE_LOW,
            )
            nm.createNotificationChannel(channel)
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle(getString(R.string.notif_title))
            .setContentText(getString(R.string.notif_text))
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setOngoing(true)
            .build()
        startForeground(NOTIF_ID, notification)
    }

    private fun handleIntentAction(action: String, intent: Intent) {
        when (action) {
            OtaProtocol.ACTION_KIOSK_HEARTBEAT -> {
                val payload = intent.getStringExtra(OtaProtocol.EXTRA_PAYLOAD_JSON) ?: return
                val hb = KioskHeartbeat.fromJson(payload) ?: return
                handleKioskHeartbeat(hb)
            }
            OtaProtocol.ACTION_REQUEST_STATUS -> {
                broadcastStatusToKiosk()
            }
            OtaProtocol.ACTION_CHECK_NOW -> {
                scheduleOtaCheck(force = true)
            }
            OtaProtocol.ACTION_UPDATE_CONFIG -> {
                val payload = intent.getStringExtra(OtaProtocol.EXTRA_PAYLOAD_JSON)
                if (!payload.isNullOrBlank()) {
                    try {
                        config.applyConfigJson(payload)
                        broadcastStatusToKiosk()
                    } catch (e: Exception) {
                        Log.w(TAG, "Invalid config JSON: ${e.message}")
                    }
                }
            }
            OtaProtocol.ACTION_PAUSE_WATCHDOG -> {
                val durationMs = intent.getLongExtra(OtaProtocol.EXTRA_PAUSE_DURATION_MS, 10 * 60_000L)
                    .coerceIn(10_000L, 6 * 3600_000L)
                config.maintenancePauseUntilMs = System.currentTimeMillis() + durationMs
                Log.i(TAG, "Watchdog paused for ${durationMs}ms reason=${intent.getStringExtra(OtaProtocol.EXTRA_REASON)}")
                broadcastStatusToKiosk()
            }
            OtaProtocol.ACTION_RESUME_WATCHDOG -> {
                config.maintenancePauseUntilMs = 0L
                Log.i(TAG, "Watchdog resumed")
                broadcastStatusToKiosk()
            }
            OtaProtocol.ACTION_INSTALL_LOCAL_PACKAGE -> {
                handleLocalPackagePush(intent)
            }
            OtaProtocol.ACTION_CONFIRM_SYSTEM_OTA -> {
                val hb = lastKioskHeartbeat
                val hasPending = hb?.hasPendingPayment == true
                val bypassPower = intent.getBooleanExtra("bypass_power_check", false)
                val (ok, msg) = systemOtaManager.confirmAndInstall(
                    kioskHasPendingPayment = hasPending,
                    bypassPowerCheck = bypassPower,
                ) { broadcastStatusToKiosk() }
                if (!ok) {
                    config.lastError = msg
                    broadcastStatusToKiosk()
                }
            }
            OtaProtocol.ACTION_CANCEL_SYSTEM_OTA -> {
                systemOtaManager.cancelStagedPackage { broadcastStatusToKiosk() }
            }
            OtaProtocol.ACTION_DB_BACKUP_RESULT -> {
                val success = intent.getBooleanExtra(OtaProtocol.EXTRA_SUCCESS, false)
                handleDbBackupResult(success)
            }
            OtaProtocol.ACTION_REBOOT_DEVICE -> {
                val forceImmediate = intent.getBooleanExtra(OtaProtocol.EXTRA_IMMEDIATE, false)
                val hb = lastKioskHeartbeat
                val isBusy = hb != null && (hb.hasPendingPayment || !hb.cartEmpty)
                if (!forceImmediate && isBusy) {
                    Log.i(TAG, "Queued deferred safe reboot: customer transaction active")
                    pendingSafeReboot = PendingSafeReboot(
                        commandId = null,
                        requestedAtMs = System.currentTimeMillis(),
                    )
                    broadcastStatusToKiosk()
                } else {
                    pendingSafeReboot = null
                    SystemIntegrationHelper.performIdleReboot(this)
                }
            }
            INTERNAL_ACTION_INSTALL_RESULT -> {
                handleInstallResult(intent)
            }
            INTERNAL_ACTION_KIOSK_REPLACED -> {
                Log.i(TAG, "Detected Kiosk package replaced; ensuring launch & health check")
                SystemIntegrationHelper.ensureKioskNotificationListenerEnabled(this)
                launchKiosk("post_package_replaced")
                broadcastStatusToKiosk()
            }
            INTERNAL_ACTION_ENSURE_KIOSK -> {
                SystemIntegrationHelper.ensureKioskNotificationListenerEnabled(this)
                SystemIntegrationHelper.ensureKioskSystemDefaults(this)
                launchKiosk("boot_or_self_replaced")
                broadcastStatusToKiosk()
            }
        }
    }

    private fun handleKioskHeartbeat(hb: KioskHeartbeat) {
        lastKioskHeartbeat = hb
        val now = System.currentTimeMillis()
        val pendingTarget = config.pendingHealthCheckTargetVersion
        if (pendingTarget > 0L &&
            hb.versionCode == pendingTarget &&
            hb.isForeground &&
            (now - hb.timestampMs) <= 30_000L
        ) {
            consecutiveHealthyHeartbeats++
            if (consecutiveHealthyHeartbeats >= REQUIRED_HEALTHY_HEARTBEATS) {
                Log.i(TAG, "Kiosk v$pendingTarget passed health check ($consecutiveHealthyHeartbeats heartbeats)!")
                config.pendingHealthCheckTargetVersion = -1L
                config.pendingHealthCheckStartedAtMs = 0L
                config.pendingHealthCheckCrashCount = 0
                consecutiveHealthyHeartbeats = 0
                appOtaState = AppOtaState.IDLE
                appOtaDetail = "Kiosk updated & verified: v${hb.versionName} (${hb.versionCode})"
                snapshotCurrentKioskApk(hb.versionCode)
            }
        } else if (pendingTarget > 0L) {
            consecutiveHealthyHeartbeats = 0
        } else if (config.lastGoodKioskVersionCode <= 0L && hb.versionCode > 0L) {
            snapshotCurrentKioskApk(hb.versionCode)
        }

        // If a safe reboot was queued while customer checkout was active, execute once idle
        val queuedReboot = pendingSafeReboot
        if (queuedReboot != null && hb.cartEmpty && !hb.hasPendingPayment) {
            pendingSafeReboot = null
            executeQueuedSafeReboot(queuedReboot)
            return
        }

        // If a Kiosk APK was downloaded and waiting for an idle window, try installing now
        val deferred = pendingDeferredKioskArtifact
        if (deferred != null && canInstallKioskNow(immediate = deferred.immediate)) {
            pendingDeferredKioskArtifact = null
            installVerifiedKioskApk(
                apkFile = deferred.apkFile,
                versionCode = deferred.versionCode,
                versionName = deferred.versionName,
            )
        }

        broadcastStatusToKiosk()
    }

    private fun runWatchdogTick() {
        try {
            val now = System.currentTimeMillis()

            // 0. Keep Kiosk privileged system integration healthy (auto-grants notification listener
            // when Supervisor runs in /system/priv-app with WRITE_SECURE_SETTINGS)
            SystemIntegrationHelper.ensureKioskNotificationListenerEnabled(this)

            // 0.5. Nightly idle maintenance (rolling DB backup + optional clean reboot)
            runNightlyMaintenanceIfDue(now)

            // 0.6. Queued deferred safe reboot (executes once Kiosk is idle or times out after 30 min)
            val queuedReboot = pendingSafeReboot
            if (queuedReboot != null) {
                val hb = lastKioskHeartbeat
                val hbFresh = hb != null && (now - hb.timestampMs) <= HEARTBEAT_FRESHNESS_MS
                if (hbFresh && hb!!.cartEmpty && !hb.hasPendingPayment) {
                    pendingSafeReboot = null
                    executeQueuedSafeReboot(queuedReboot)
                    return
                } else if (now - queuedReboot.requestedAtMs > DEFERRED_REBOOT_TIMEOUT_MS) {
                    pendingSafeReboot = null
                    val cmdId = queuedReboot.commandId
                    if (cmdId != null && config.isCloudConfigured()) {
                        cloudExecutor.execute {
                            cloudClient.ackCommand(
                                config.cloudBaseUrl,
                                config.cloudStoreId,
                                config.cloudDeviceToken,
                                cmdId,
                                "failed",
                                JSONObject().put("error", "Timed out waiting for kiosk checkout idle"),
                            )
                        }
                    }
                }
            }

            // 1. Periodic remote manifest check (runs asynchronously on otaExecutor)
            val intervalMs = config.checkIntervalMinutes * 60_000L
            if (now - lastPeriodicCheckMs >= intervalMs) {
                lastPeriodicCheckMs = now
                scheduleOtaCheck(force = false)
            }

            // 2. Post-upgrade health verification & auto-rollback check
            val pendingTarget = config.pendingHealthCheckTargetVersion
            if (pendingTarget > 0L) {
                val startedAt = config.pendingHealthCheckStartedAtMs
                val hb = lastKioskHeartbeat
                val healthy = hb != null && hb.versionCode == pendingTarget && (now - hb.timestampMs) <= 30_000L
                if (!healthy && now - startedAt > HEALTH_CHECK_TIMEOUT_MS) {
                    Log.e(TAG, "Kiosk v$pendingTarget failed post-upgrade health check! Triggering rollback.")
                    triggerKioskRollback(pendingTarget)
                    return
                }
            }

            // 3. Deferred Kiosk update check (when Kiosk went idle / entered quiet window)
            val deferred = pendingDeferredKioskArtifact
            if (deferred != null && canInstallKioskNow(immediate = deferred.immediate)) {
                pendingDeferredKioskArtifact = null
                installVerifiedKioskApk(
                    apkFile = deferred.apkFile,
                    versionCode = deferred.versionCode,
                    versionName = deferred.versionName,
                )
                return
            }

            // 4. Watchdog: keep Kiosk alive unless paused for maintenance or actively upgrading
            val isPaused = now < config.maintenancePauseUntilMs
            val isInstallingKiosk = appOtaState == AppOtaState.INSTALLING || appOtaState == AppOtaState.ROLLING_BACK
            if (config.watchdogEnabled && !isPaused && !isInstallingKiosk) {
                val graceMs = config.watchdogGraceSeconds * 1000L
                val hb = lastKioskHeartbeat
                val stale = hb == null || (now - hb.timestampMs) > graceMs
                if (stale && now - lastRelaunchAttemptMs >= 15_000L) {
                    if (pendingTarget > 0L) {
                        val crashes = config.pendingHealthCheckCrashCount + 1
                        config.pendingHealthCheckCrashCount = crashes
                        if (crashes >= 2) {
                            Log.e(TAG, "Kiosk v$pendingTarget crashed/unresponsive $crashes times; rolling back")
                            triggerKioskRollback(pendingTarget)
                            return
                        }
                    }
                    launchKiosk("watchdog_heartbeat_timeout")
                }
            }

            // 5. Broadcast status heartbeat back to Kiosk (so Kiosk knows Supervisor is alive)
            broadcastStatusToKiosk()
        } catch (e: Exception) {
            Log.e(TAG, "Watchdog tick error: ${e.message}", e)
        }
    }

    private fun scheduleOtaCheck(force: Boolean) {
        if (checkInProgress.get()) return
        otaExecutor.execute { runOtaCheck(force = force) }
    }

    private fun runOtaCheck(force: Boolean) {
        if (!checkInProgress.compareAndSet(false, true)) return
        try {
            if (!force && !config.autoAppUpdateEnabled && !config.autoSystemDownloadEnabled) {
                return
            }
            appOtaState = AppOtaState.CHECKING
            appOtaDetail = "Checking manifest..."
            broadcastStatusToKiosk()

            val manifest = OtaDownloader.fetchManifest(config.manifestUrl, config.mirrorPrefix)
            config.lastCheckMs = System.currentTimeMillis()
            config.lastError = null

            // Step A: Check Supervisor self-update first (mutual upgrade coordinated with Kiosk)
            val supArtifact = manifest.supervisor
            if (supArtifact != null && evaluateAndRunSupervisorUpdate(supArtifact)) {
                return
            }

            // Step B: Check Kiosk automatic app update
            val kioskArtifact = manifest.kiosk
            if (kioskArtifact != null) {
                evaluateAndRunKioskUpdate(kioskArtifact)
            } else if (appOtaState == AppOtaState.CHECKING) {
                appOtaState = AppOtaState.IDLE
                appOtaDetail = "Up to date"
            }

            // Step C: Check System semi-automatic OTA (background download + verify ONLY; never auto-reboot)
            val sysArtifact = manifest.system
            if (sysArtifact != null) {
                systemOtaManager.prepareFromManifest(
                    artifact = sysArtifact,
                    mirrorPrefix = config.mirrorPrefix,
                    autoDownload = config.autoSystemDownloadEnabled,
                ) { broadcastStatusToKiosk() }
            }
        } catch (e: Exception) {
            Log.w(TAG, "OTA check failed: ${e.message}")
            config.lastError = "Check failed: ${e.message}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
        } finally {
            if (appOtaState == AppOtaState.CHECKING) {
                appOtaState = AppOtaState.IDLE
            }
            checkInProgress.set(false)
            broadcastStatusToKiosk()
        }
    }

    private fun evaluateAndRunSupervisorUpdate(artifact: AppArtifact): Boolean {
        val installed = PackageVerifier.getInstalledVersionCode(this, OtaProtocol.SUPERVISOR_PACKAGE)
        if (!OtaPolicy.shouldAutoInstallApp(
                artifact = artifact,
                installedVersionCode = installed,
                badVersions = config.getBadSupervisorVersions(),
                autoUpdateEnabled = config.autoAppUpdateEnabled,
            )
        ) {
            return false
        }
        if (!apkInstaller.hasSilentInstallPrivilege()) {
            Log.w(TAG, "Cannot silent-upgrade Supervisor: missing INSTALL_PACKAGES")
            return false
        }
        // Only self-upgrade when Kiosk is not in active checkout
        val hb = lastKioskHeartbeat
        if (hb != null && hb.hasPendingPayment && !artifact.forceImmediate) {
            return false
        }

        val apkFile = File(getOtaDir(), "supervisor_${artifact.versionCode}.apk")
        appOtaState = AppOtaState.DOWNLOADING
        appOtaDetail = "Downloading Supervisor v${artifact.versionName}..."
        broadcastStatusToKiosk()

        OtaDownloader.downloadFile(artifact.urls, config.mirrorPrefix, apkFile)

        appOtaState = AppOtaState.VERIFYING
        appOtaDetail = "Verifying Supervisor v${artifact.versionName}..."
        broadcastStatusToKiosk()

        val verify = PackageVerifier.verifyApk(
            context = this,
            apkFile = apkFile,
            expectedPackageName = OtaProtocol.SUPERVISOR_PACKAGE,
            expectedSha256 = artifact.sha256,
            requireMatchingSignature = true,
        )
        if (!verify.ok) {
            apkFile.delete()
            config.lastError = "Supervisor APK verify failed: ${verify.error}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            return false
        }

        // Notify Kiosk BEFORE self-upgrade so Kiosk watches PACKAGE_REPLACED and relaunches Supervisor
        notifyKioskSupervisorUpgrading(artifact.versionCode, artifact.versionName)

        appOtaState = AppOtaState.INSTALLING
        appOtaDetail = "Installing Supervisor v${artifact.versionName}..."
        broadcastStatusToKiosk()

        apkInstaller.installApk(
            apkFile = apkFile,
            targetPackage = OtaProtocol.SUPERVISOR_PACKAGE,
            targetVersionCode = verify.versionCode,
            installRole = ROLE_SUPERVISOR,
            allowDowngrade = false,
            deleteSourceAfterWrite = true,
        )
        return true
    }

    private fun evaluateAndRunKioskUpdate(artifact: AppArtifact) {
        val installed = PackageVerifier.getInstalledVersionCode(this, OtaProtocol.KIOSK_PACKAGE)
        if (!OtaPolicy.shouldAutoInstallApp(
                artifact = artifact,
                installedVersionCode = installed,
                badVersions = config.getBadKioskVersions(),
                autoUpdateEnabled = config.autoAppUpdateEnabled,
            )
        ) {
            appOtaState = AppOtaState.IDLE
            appOtaDetail = "Kiosk is up to date (v$installed)"
            return
        }

        if (!apkInstaller.hasSilentInstallPrivilege()) {
            appOtaState = AppOtaState.ERROR
            appOtaDetail = "Missing INSTALL_PACKAGES privilege for silent Kiosk OTA"
            config.lastError = appOtaDetail
            return
        }

        val apkFile = File(getOtaDir(), "kiosk_${artifact.versionCode}.apk")
        reclaimOtaStorage(keepFile = apkFile, allowDropRollbackSnapshot = true)
        val alreadyDownloaded = apkFile.exists() && PackageVerifier.verifySha256(apkFile, artifact.sha256)
        if (!alreadyDownloaded) {
            appOtaState = AppOtaState.DOWNLOADING
            appOtaDetail = "Downloading Kiosk v${artifact.versionName}..."
            broadcastStatusToKiosk()
            OtaDownloader.downloadFile(artifact.urls, config.mirrorPrefix, apkFile)
        }

        appOtaState = AppOtaState.VERIFYING
        appOtaDetail = "Verifying Kiosk v${artifact.versionName}..."
        broadcastStatusToKiosk()

        val verify = PackageVerifier.verifyApk(
            context = this,
            apkFile = apkFile,
            expectedPackageName = OtaProtocol.KIOSK_PACKAGE,
            expectedSha256 = artifact.sha256,
            requireMatchingSignature = true,
        )
        if (!verify.ok) {
            apkFile.delete()
            config.lastError = "Kiosk APK verify failed: ${verify.error}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            return
        }

        if (!canInstallKioskNow(immediate = artifact.forceImmediate)) {
            pendingDeferredKioskArtifact = PendingLocalKioskInstall(
                apkFile = apkFile,
                versionCode = verify.versionCode,
                versionName = verify.versionName ?: artifact.versionName,
                immediate = artifact.forceImmediate,
            )
            appOtaState = AppOtaState.WAITING_IDLE_WINDOW
            appOtaDetail = "Kiosk v${artifact.versionName} ready; waiting for idle window"
            return
        }

        installVerifiedKioskApk(
            apkFile = apkFile,
            versionCode = verify.versionCode,
            versionName = verify.versionName ?: artifact.versionName,
        )
    }

    private fun handleLocalPackagePush(intent: Intent) {
        val target = intent.getStringExtra(OtaProtocol.EXTRA_TARGET)?.trim()?.lowercase() ?: return
        val expectedSha256 = intent.getStringExtra(OtaProtocol.EXTRA_EXPECTED_SHA256)
        val immediate = intent.getBooleanExtra(OtaProtocol.EXTRA_IMMEDIATE, true)
        val uri: Uri? = intent.data
        if (uri == null) {
            config.lastError = "Local OTA push missing content URI"
            broadcastStatusToKiosk()
            return
        }

        // Stream system OTA directly into SystemOtaManager staging file to avoid double-copying on /data
        if (target == "system") {
            val romVersion = intent.getStringExtra("rom_version") ?: "lan-system-ota"
            val notes = intent.getStringExtra("release_notes") ?: "Pushed via Manager LAN OTA"
            val expectedSize = try {
                contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
            } catch (_: Exception) {
                -1L
            }
            try {
                contentResolver.openInputStream(uri)?.use { input ->
                    systemOtaManager.stageLocalStream(
                        input = input,
                        expectedSizeBytes = expectedSize,
                        expectedSha256 = expectedSha256,
                        romVersion = romVersion,
                        releaseNotes = notes,
                    ) { broadcastStatusToKiosk() }
                } ?: throw IllegalStateException("Unable to open pushed system OTA URI")
            } catch (e: Exception) {
                config.lastError = "Failed to stage local system OTA: ${e.message}"
                broadcastStatusToKiosk()
            }
            return
        }

        reclaimOtaStorage(allowDropRollbackSnapshot = true)
        val stagedFile = File(getOtaDir(), "lan_${target}_${System.currentTimeMillis()}.bin")
        try {
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(stagedFile).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                    output.fd.sync()
                }
            } ?: throw IllegalStateException("Unable to open pushed URI")
        } catch (e: Exception) {
            stagedFile.delete()
            config.lastError = "Failed to copy pushed package: ${e.message}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            broadcastStatusToKiosk()
            return
        }

        when (target) {
            "kiosk" -> {
                val verify = PackageVerifier.verifyApk(
                    context = this,
                    apkFile = stagedFile,
                    expectedPackageName = OtaProtocol.KIOSK_PACKAGE,
                    expectedSha256 = expectedSha256,
                    requireMatchingSignature = true,
                )
                if (!verify.ok) {
                    stagedFile.delete()
                    config.lastError = "LAN Kiosk APK invalid: ${verify.error}"
                    appOtaState = AppOtaState.ERROR
                    appOtaDetail = config.lastError ?: ""
                    broadcastStatusToKiosk()
                    return
                }
                if (!canInstallKioskNow(immediate = immediate)) {
                    pendingDeferredKioskArtifact = PendingLocalKioskInstall(
                        apkFile = stagedFile,
                        versionCode = verify.versionCode,
                        versionName = verify.versionName ?: verify.versionCode.toString(),
                        immediate = immediate,
                    )
                    appOtaState = AppOtaState.WAITING_IDLE_WINDOW
                    appOtaDetail = "LAN Kiosk APK verified; waiting for payment/cart idle"
                    broadcastStatusToKiosk()
                    return
                }
                installVerifiedKioskApk(
                    apkFile = stagedFile,
                    versionCode = verify.versionCode,
                    versionName = verify.versionName ?: verify.versionCode.toString(),
                )
            }
            "supervisor" -> {
                val verify = PackageVerifier.verifyApk(
                    context = this,
                    apkFile = stagedFile,
                    expectedPackageName = OtaProtocol.SUPERVISOR_PACKAGE,
                    expectedSha256 = expectedSha256,
                    requireMatchingSignature = true,
                )
                if (!verify.ok) {
                    stagedFile.delete()
                    config.lastError = "LAN Supervisor APK invalid: ${verify.error}"
                    appOtaState = AppOtaState.ERROR
                    appOtaDetail = config.lastError ?: ""
                    broadcastStatusToKiosk()
                    return
                }
                notifyKioskSupervisorUpgrading(verify.versionCode, verify.versionName ?: "")
                appOtaState = AppOtaState.INSTALLING
                appOtaDetail = "Installing LAN Supervisor v${verify.versionName}..."
                broadcastStatusToKiosk()
                try {
                    apkInstaller.installApk(
                        apkFile = stagedFile,
                        targetPackage = OtaProtocol.SUPERVISOR_PACKAGE,
                        targetVersionCode = verify.versionCode,
                        installRole = ROLE_SUPERVISOR,
                        allowDowngrade = false,
                        deleteSourceAfterWrite = true,
                    )
                } catch (e: Exception) {
                    try {
                        stagedFile.delete()
                    } catch (_: Exception) {
                    }
                    config.lastError = "Failed to commit Supervisor install: ${e.message}"
                    appOtaState = AppOtaState.ERROR
                    appOtaDetail = config.lastError ?: ""
                    broadcastStatusToKiosk()
                }
            }
            "system" -> {
                val romVersion = intent.getStringExtra("rom_version") ?: "lan-system-ota"
                val notes = intent.getStringExtra("release_notes") ?: "Pushed via Manager LAN OTA"
                systemOtaManager.stageLocalPackage(
                    sourceFile = stagedFile,
                    expectedSha256 = expectedSha256,
                    romVersion = romVersion,
                    releaseNotes = notes,
                ) { broadcastStatusToKiosk() }
                stagedFile.delete()
            }
            else -> {
                stagedFile.delete()
            }
        }
    }

    private fun installVerifiedKioskApk(apkFile: File, versionCode: Long, versionName: String) {
        reclaimOtaStorage(keepFile = apkFile, allowDropRollbackSnapshot = true)
        snapshotCurrentKioskIfNeeded()
        requestKioskDbBackup()
        appOtaState = AppOtaState.INSTALLING
        appOtaDetail = "Installing Kiosk v$versionName ($versionCode)..."
        broadcastStatusToKiosk()

        try {
            apkInstaller.installApk(
                apkFile = apkFile,
                targetPackage = OtaProtocol.KIOSK_PACKAGE,
                targetVersionCode = versionCode,
                installRole = ROLE_KIOSK,
                allowDowngrade = false,
                deleteSourceAfterWrite = true,
            )
        } catch (e: Exception) {
            try {
                apkFile.delete()
            } catch (_: Exception) {
            }
            config.lastError = "Failed to commit Kiosk install: ${e.message}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            broadcastStatusToKiosk()
        }
    }

    private fun handleInstallResult(intent: Intent) {
        val status = intent.getIntExtra("status", -1)
        val message = intent.getStringExtra("status_message") ?: ""
        val role = intent.getStringExtra("install_role") ?: ""
        val targetVersion = intent.getLongExtra("target_version_code", -1L)

        if (status == android.content.pm.PackageInstaller.STATUS_SUCCESS) {
            Log.i(TAG, "Silent install succeeded role=$role version=$targetVersion")
            when (role) {
                ROLE_KIOSK -> {
                    config.pendingHealthCheckTargetVersion = targetVersion
                    config.pendingHealthCheckStartedAtMs = System.currentTimeMillis()
                    config.pendingHealthCheckCrashCount = 0
                    consecutiveHealthyHeartbeats = 0
                    appOtaState = AppOtaState.VERIFYING_HEALTH
                    appOtaDetail = "Kiosk v$targetVersion installed; verifying health..."
                    launchKiosk("post_kiosk_upgrade")
                }
                ROLE_KIOSK_ROLLBACK -> {
                    config.pendingHealthCheckTargetVersion = -1L
                    config.pendingHealthCheckStartedAtMs = 0L
                    config.pendingHealthCheckCrashCount = 0
                    appOtaState = AppOtaState.IDLE
                    appOtaDetail = "Rolled back Kiosk to v$targetVersion"
                    launchKiosk("post_kiosk_rollback")
                }
                ROLE_SUPERVISOR -> {
                    appOtaState = AppOtaState.IDLE
                    appOtaDetail = "Supervisor upgraded to v$targetVersion"
                }
            }
        } else {
            Log.e(TAG, "Silent install failed role=$role status=$status msg=$message")
            config.lastError = "Install failed ($role): status=$status $message"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            if (role == ROLE_KIOSK && targetVersion > 0L) {
                // Ensure Kiosk stays running even if upgrade failed
                launchKiosk("install_failed_recovery")
            }
        }
        broadcastStatusToKiosk()
    }

    private fun triggerKioskRollback(badVersionCode: Long) {
        config.markBadKioskVersion(badVersionCode)
        config.pendingHealthCheckTargetVersion = -1L
        config.pendingHealthCheckStartedAtMs = 0L
        config.pendingHealthCheckCrashCount = 0

        val backupApk = getLastGoodKioskFile()
        if (!backupApk.exists() || backupApk.length() == 0L) {
            config.lastError = "Kiosk v$badVersionCode unhealthy; no rollback APK cached"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            broadcastStatusToKiosk()
            return
        }

        val verify = PackageVerifier.verifyApk(
            context = this,
            apkFile = backupApk,
            expectedPackageName = OtaProtocol.KIOSK_PACKAGE,
            requireMatchingSignature = true,
        )
        if (!verify.ok) {
            config.lastError = "Cached rollback APK invalid: ${verify.error}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            broadcastStatusToKiosk()
            return
        }

        appOtaState = AppOtaState.ROLLING_BACK
        appOtaDetail = "Rolling back Kiosk from bad v$badVersionCode to v${verify.versionCode}..."
        broadcastStatusToKiosk()

        try {
            apkInstaller.installApk(
                apkFile = backupApk,
                targetPackage = OtaProtocol.KIOSK_PACKAGE,
                targetVersionCode = verify.versionCode,
                installRole = ROLE_KIOSK_ROLLBACK,
                allowDowngrade = true,
            )
        } catch (e: Exception) {
            config.lastError = "Rollback commit failed: ${e.message}"
            appOtaState = AppOtaState.ERROR
            appOtaDetail = config.lastError ?: ""
            broadcastStatusToKiosk()
        }
    }

    private fun handleDbBackupResult(success: Boolean) {
        val cal = Calendar.getInstance()
        val todayYmd = cal.get(Calendar.YEAR) * 10000 +
            (cal.get(Calendar.MONTH) + 1) * 100 +
            cal.get(Calendar.DAY_OF_MONTH)
        val targetDay = if (nightlyBackupInFlightDay > 0) nightlyBackupInFlightDay else todayYmd
        nightlyBackupInFlightDay = 0
        if (success) {
            config.lastNightlyBackupDay = targetDay
            Log.i(TAG, "Nightly DB backup acknowledged by Kiosk for $targetDay")
        } else {
            Log.w(TAG, "Nightly DB backup reported failure by Kiosk for $targetDay")
            config.lastError = "Nightly DB backup failed on Kiosk"
        }
        broadcastStatusToKiosk()
    }

    private fun runNightlyMaintenanceIfDue(nowMs: Long) {
        if (!config.nightlyBackupEnabled && !config.nightlyRebootEnabled) return
        if (nowMs < config.maintenancePauseUntilMs) return

        val cal = Calendar.getInstance().apply { timeInMillis = nowMs }
        if (cal.get(Calendar.HOUR_OF_DAY) != config.nightlyMaintenanceHour) return

        val hb = lastKioskHeartbeat ?: return
        val hbFresh = (nowMs - hb.timestampMs) <= HEARTBEAT_FRESHNESS_MS
        val kioskIdle = hbFresh && hb.cartEmpty && !hb.hasPendingPayment
        if (!kioskIdle) return

        val todayYmd = cal.get(Calendar.YEAR) * 10000 +
            (cal.get(Calendar.MONTH) + 1) * 100 +
            cal.get(Calendar.DAY_OF_MONTH)

        if (config.nightlyBackupEnabled && config.lastNightlyBackupDay != todayYmd) {
            val inFlightAndRecent = nightlyBackupInFlightDay == todayYmd &&
                (nowMs - lastNightlyBackupTriggeredAtMs) < NIGHTLY_BACKUP_ACK_TIMEOUT_MS
            if (!inFlightAndRecent) {
                nightlyBackupInFlightDay = todayYmd
                lastNightlyBackupTriggeredAtMs = nowMs
                Log.i(TAG, "Triggering nightly rolling DB backup for $todayYmd (awaiting Kiosk ack)")
                requestKioskDbBackup()
                broadcastStatusToKiosk()
            }
            return
        }

        if (config.nightlyRebootEnabled && config.lastNightlyRebootDay != todayYmd) {
            if (config.nightlyBackupEnabled && config.lastNightlyBackupDay != todayYmd) {
                return
            }
            config.lastNightlyRebootDay = todayYmd
            Log.i(TAG, "Triggering nightly idle reboot for $todayYmd")
            SystemIntegrationHelper.performIdleReboot(this)
        }
    }

    private fun canInstallKioskNow(immediate: Boolean): Boolean {
        val hb = lastKioskHeartbeat ?: return false
        val now = System.currentTimeMillis()
        // Require a fresh heartbeat in both normal and immediate modes
        if (now - hb.timestampMs > HEARTBEAT_FRESHNESS_MS) return false
        // Never interrupt an active pending payment
        if (hb.hasPendingPayment) return false
        if (immediate) {
            return hb.cartEmpty
        }
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        if (!OtaPolicy.isWithinWindow(hour, config.updateWindowStartHour, config.updateWindowEndHour)) {
            return false
        }
        if (!hb.isSafeForAutomaticUpgrade(now)) {
            return false
        }
        return true
    }

    private fun launchKiosk(reason: String) {
        val launchIntent = packageManager.getLaunchIntentForPackage(OtaProtocol.KIOSK_PACKAGE)
        if (launchIntent == null) {
            Log.w(TAG, "Cannot launch Kiosk ($reason): package not installed")
            return
        }
        lastRelaunchAttemptMs = System.currentTimeMillis()
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
        try {
            startActivity(launchIntent)
            Log.i(TAG, "Launched Kiosk ($reason)")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to launch Kiosk ($reason): ${e.message}")
        }
    }

    private fun getAvailableDataBytes(): Long {
        return try {
            StatFs(storageContext.filesDir.absolutePath).availableBytes
        } catch (_: Exception) {
            Long.MAX_VALUE
        }
    }

    private fun reclaimOtaStorage(
        keepFile: File? = null,
        allowDropRollbackSnapshot: Boolean = false,
    ) {
        apkInstaller.abandonStaleSessions()
        val otaDir = getOtaDir()
        val rollbackFile = getLastGoodKioskFile()
        val keepPath = keepFile?.absolutePath
        otaDir.listFiles()?.forEach { f ->
            if (!f.isFile) return@forEach
            if (f.absolutePath == keepPath) return@forEach
            if (f.absolutePath == rollbackFile.absolutePath) return@forEach
            val n = f.name.lowercase()
            if (n.endsWith(".apk") || n.endsWith(".bin") || n.endsWith(".part")) {
                try {
                    f.delete()
                } catch (_: Exception) {
                }
            }
        }
        listOfNotNull(cacheDir, storageContext.cacheDir).distinct().forEach { dir ->
            dir.listFiles()?.forEach { child ->
                try {
                    child.deleteRecursively()
                } catch (_: Exception) {
                }
            }
        }
        if (allowDropRollbackSnapshot && rollbackFile.exists() && getAvailableDataBytes() < MIN_FREE_BYTES_FOR_ROLLBACK_SNAPSHOT) {
            try {
                if (rollbackFile.delete()) {
                    Log.i(TAG, "Reclaimed rollback APK snapshot due to low /data space")
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun snapshotCurrentKioskIfNeeded() {
        // Never overwrite the last-known-good rollback APK while an upgrade is still unverified
        if (config.pendingHealthCheckTargetVersion > 0L) return
        if (getAvailableDataBytes() < MIN_FREE_BYTES_FOR_ROLLBACK_SNAPSHOT) return
        val installedCode = PackageVerifier.getInstalledVersionCode(this, OtaProtocol.KIOSK_PACKAGE)
        if (installedCode > 0L &&
            (config.lastGoodKioskVersionCode != installedCode || !getLastGoodKioskFile().exists())
        ) {
            snapshotCurrentKioskApk(installedCode)
        }
    }

    private fun snapshotCurrentKioskApk(versionCode: Long) {
        val srcPath = PackageVerifier.getInstalledApkPath(this, OtaProtocol.KIOSK_PACKAGE) ?: return
        val src = File(srcPath)
        if (!src.exists() || !src.canRead()) return
        try {
            val dst = getLastGoodKioskFile()
            dst.parentFile?.mkdirs()
            src.copyTo(dst, overwrite = true)
            config.lastGoodKioskVersionCode = versionCode
            Log.i(TAG, "Snapshotted last-known-good Kiosk APK v$versionCode (${dst.length()} bytes)")
        } catch (e: Exception) {
            Log.w(TAG, "Failed to snapshot Kiosk APK: ${e.message}")
        }
    }

    private fun notifyKioskSupervisorUpgrading(targetVersionCode: Long, targetVersionName: String) {
        val payload = JSONObject()
            .put("targetVersionCode", targetVersionCode)
            .put("targetVersionName", targetVersionName)
            .put("timestampMs", System.currentTimeMillis())
            .toString()
        val intent = Intent(OtaProtocol.ACTION_SUPERVISOR_UPGRADE_PREPARE).apply {
            setPackage(OtaProtocol.KIOSK_PACKAGE)
            putExtra(OtaProtocol.EXTRA_PAYLOAD_JSON, payload)
        }
        sendBroadcast(intent, OtaProtocol.PERMISSION_OTA_CONTROL)
    }

    private fun requestKioskDbBackup() {
        val intent = Intent(OtaProtocol.ACTION_REQUEST_DB_BACKUP).apply {
            setPackage(OtaProtocol.KIOSK_PACKAGE)
        }
        sendBroadcast(intent, OtaProtocol.PERMISSION_OTA_CONTROL)
    }

    private fun broadcastStatusToKiosk() {
        val statusJson = buildStatusJson().toString()
        val intent = Intent(OtaProtocol.ACTION_SUPERVISOR_STATUS).apply {
            setPackage(OtaProtocol.KIOSK_PACKAGE)
            putExtra(OtaProtocol.EXTRA_PAYLOAD_JSON, statusJson)
        }
        sendBroadcast(intent, OtaProtocol.PERMISSION_OTA_CONTROL)
        // Also broadcast locally for StatusActivity
        sendBroadcast(
            Intent(LOCAL_ACTION_STATUS_UPDATED).apply {
                setPackage(packageName)
                putExtra(OtaProtocol.EXTRA_PAYLOAD_JSON, statusJson)
            },
        )
    }

    private fun buildStatusJson(): JSONObject {
        val now = System.currentTimeMillis()
        val kioskInstalledCode = PackageVerifier.getInstalledVersionCode(this, OtaProtocol.KIOSK_PACKAGE)
        val kioskInstalledName = PackageVerifier.getInstalledVersionName(this, OtaProtocol.KIOSK_PACKAGE)
        val supInstalledCode = PackageVerifier.getInstalledVersionCode(this, OtaProtocol.SUPERVISOR_PACKAGE)
        val supInstalledName = PackageVerifier.getInstalledVersionName(this, OtaProtocol.SUPERVISOR_PACKAGE)
        val hb = lastKioskHeartbeat

        return JSONObject()
            .put("timestampMs", now)
            .put("supervisorVersionCode", supInstalledCode)
            .put("supervisorVersionName", supInstalledName)
            .put("kioskVersionCode", kioskInstalledCode)
            .put("kioskVersionName", kioskInstalledName)
            .put("isDeviceOwner", apkInstaller.isDeviceOwner())
            .put("hasSilentInstallPrivilege", apkInstaller.hasSilentInstallPrivilege())
            .put("hasRecoveryPrivilege", systemOtaManager.hasRecoveryPrivilege())
            .put("hasSecureSettingsPrivilege", SystemIntegrationHelper.hasWriteSecureSettings(this))
            .put(
                "kioskNotificationListenerEnabled",
                SystemIntegrationHelper.isKioskNotificationListenerEnabled(this),
            )
            .put("lastNightlyBackupDay", config.lastNightlyBackupDay)
            .put("appOtaState", appOtaState.wireValue)
            .put("appOtaDetail", appOtaDetail)
            .put("lastCheckMs", config.lastCheckMs)
            .put("lastError", config.lastError ?: JSONObject.NULL)
            .put("watchdogPaused", now < config.maintenancePauseUntilMs)
            .put("watchdogPauseUntilMs", config.maintenancePauseUntilMs)
            .put("lastKioskHeartbeatMs", hb?.timestampMs ?: 0L)
            .put("kioskCartEmpty", hb?.cartEmpty ?: true)
            .put("kioskHasPendingPayment", hb?.hasPendingPayment ?: false)
            .put("lastGoodKioskVersionCode", config.lastGoodKioskVersionCode)
            .put("config", config.toJson())
            .put("systemOta", systemOtaManager.toStatusJson())
    }

    private fun executeQueuedSafeReboot(req: PendingSafeReboot) {
        Log.i(TAG, "Kiosk is now idle; executing queued safe reboot (cmdId=${req.commandId})")
        val cmdId = req.commandId
        if (cmdId != null && config.isCloudConfigured()) {
            cloudExecutor.execute {
                cloudClient.ackCommand(
                    config.cloudBaseUrl,
                    config.cloudStoreId,
                    config.cloudDeviceToken,
                    cmdId,
                    "succeeded",
                    JSONObject().put("agent", "supervisor").put("rebooting", true).put("wasDeferred", true),
                )
            }
        }
        SystemIntegrationHelper.performIdleReboot(this)
    }

    private fun runCloudHeartbeatTick() {
        if (!config.isCloudConfigured()) {
            if (config.canAutoEnrollCloud()) {
                val enrolled = cloudClient.enrollDevice(
                    baseUrl = config.cloudBaseUrl,
                    storeId = config.cloudStoreId,
                    enrollKey = config.cloudEnrollKey,
                    deviceId = config.cloudDeviceId,
                    label = "SecGo Supervisor (${config.cloudDeviceId.take(8)})",
                )
                if (!enrolled.isNullOrBlank()) {
                    config.cloudDeviceToken = enrolled
                } else {
                    return
                }
            } else {
                return
            }
        }
        if (!cloudHeartbeatInFlight.compareAndSet(false, true)) return
        try {
            val baseUrl = config.cloudBaseUrl
            val storeId = config.cloudStoreId
            val token = config.cloudDeviceToken
            val hb = lastKioskHeartbeat
            val dataFreeBytes = try {
                val stat = StatFs(storageContext.filesDir.absolutePath)
                stat.availableBytes
            } catch (_: Exception) {
                -1L
            }
            val payload = JSONObject()
                .put("agent", "supervisor")
                .put("kioskVersionCode", PackageVerifier.getInstalledVersionCode(this, OtaProtocol.KIOSK_PACKAGE))
                .put("kioskVersionName", PackageVerifier.getInstalledVersionName(this, OtaProtocol.KIOSK_PACKAGE))
                .put("supervisorVersionCode", PackageVerifier.getInstalledVersionCode(this, OtaProtocol.SUPERVISOR_PACKAGE))
                .put("supervisorVersionName", PackageVerifier.getInstalledVersionName(this, OtaProtocol.SUPERVISOR_PACKAGE))
                .put("romVersion", Build.DISPLAY ?: "")
                .put("dataFreeBytes", dataFreeBytes)
                .put("cartEmpty", hb?.cartEmpty ?: true)
                .put("hasPendingPayment", hb?.hasPendingPayment ?: false)
                .put("isForeground", hb?.isForeground ?: false)
                .put("notificationListenerBound", SystemIntegrationHelper.isKioskNotificationListenerEnabled(this))
                .put(
                    "extra",
                    JSONObject()
                        .put("appOtaState", appOtaState.wireValue)
                        .put("appOtaDetail", appOtaDetail)
                        .put("lastError", config.lastError ?: "")
                        .put("mirrorPrefix", config.mirrorPrefix)
                        .put("watchdogPaused", System.currentTimeMillis() < config.maintenancePauseUntilMs)
                        .put("isDeviceOwner", apkInstaller.isDeviceOwner())
                        .put("storageDiagnostics", buildStorageDiagnosticsJson()),
                )

            val response = cloudClient.sendHeartbeat(baseUrl, storeId, token, payload) ?: return
            for (cmd in response.pendingCommands) {
                if (!CloudAgentClient.isSupervisorOwnedCommand(cmd.type)) continue
                executeSupervisorCloudCommand(baseUrl, storeId, token, cmd)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Cloud heartbeat tick error: ${e.message}")
        } finally {
            cloudHeartbeatInFlight.set(false)
        }
    }

    private fun executeSupervisorCloudCommand(
        baseUrl: String,
        storeId: String,
        token: String,
        cmd: CloudCommand,
    ) {
        val hb = lastKioskHeartbeat
        val hasPendingPayment = hb?.hasPendingPayment == true
        val cartEmpty = hb?.cartEmpty ?: true

        when (cmd.type) {
            "reboot" -> {
                if (cmd.safeOnly && (hasPendingPayment || !cartEmpty)) {
                    Log.i(TAG, "Cloud reboot ${cmd.id} deferred & queued: active cart/payment")
                    pendingSafeReboot = PendingSafeReboot(
                        commandId = cmd.id,
                        requestedAtMs = System.currentTimeMillis(),
                    )
                    cloudClient.ackCommand(
                        baseUrl, storeId, token, cmd.id, "deferred",
                        JSONObject()
                            .put("agent", "supervisor")
                            .put("reason", "Customer checkout active; queued for reboot when idle"),
                    )
                    return
                }
                pendingSafeReboot = null
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id, "succeeded",
                    JSONObject().put("agent", "supervisor").put("rebooting", true),
                )
                val ok = SystemIntegrationHelper.performIdleReboot(this)
                if (!ok) {
                    cloudClient.ackCommand(
                        baseUrl, storeId, token, cmd.id, "failed",
                        JSONObject().put("error", "REBOOT privilege unavailable"),
                    )
                }
            }
            "ota_check" -> {
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id, "succeeded",
                    JSONObject().put("agent", "supervisor").put("scheduled", true),
                )
                scheduleOtaCheck(force = true)
            }
            "ota_system_confirm" -> {
                val bypassPower = cmd.payload.optBoolean("bypassPowerCheck", false)
                val (ok, msg) = systemOtaManager.confirmAndInstall(
                    kioskHasPendingPayment = hasPendingPayment,
                    bypassPowerCheck = bypassPower,
                ) { broadcastStatusToKiosk() }
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id,
                    if (ok) "succeeded" else "failed",
                    JSONObject().put("agent", "supervisor").put("message", msg),
                )
            }
            "ota_system_cancel" -> {
                systemOtaManager.cancelStagedPackage { broadcastStatusToKiosk() }
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id, "succeeded",
                    JSONObject().put("agent", "supervisor"),
                )
            }
            "relaunch_kiosk" -> {
                launchKiosk("cloud_command")
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id, "succeeded",
                    JSONObject().put("agent", "supervisor"),
                )
            }
            "pause_watchdog" -> {
                val durationMs = cmd.payload.optLong("durationMs", 15 * 60_000L)
                    .coerceIn(10_000L, 6 * 3600_000L)
                config.maintenancePauseUntilMs = System.currentTimeMillis() + durationMs
                broadcastStatusToKiosk()
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id, "succeeded",
                    JSONObject().put("pauseUntilMs", config.maintenancePauseUntilMs),
                )
            }
            "resume_watchdog" -> {
                config.maintenancePauseUntilMs = 0L
                broadcastStatusToKiosk()
                cloudClient.ackCommand(
                    baseUrl, storeId, token, cmd.id, "succeeded",
                    JSONObject().put("watchdogPaused", false),
                )
            }
            "update_ota_config" -> {
                try {
                    config.applyConfigJson(cmd.payload.toString())
                    broadcastStatusToKiosk()
                    cloudClient.ackCommand(
                        baseUrl, storeId, token, cmd.id, "succeeded",
                        JSONObject().put("config", config.toJson()),
                    )
                } catch (e: Exception) {
                    cloudClient.ackCommand(
                        baseUrl, storeId, token, cmd.id, "failed",
                        JSONObject().put("error", e.message ?: "invalid config"),
                    )
                }
            }
        }
    }

    private fun directorySizeBytes(dir: File?): Long {
        if (dir == null || !dir.exists()) return 0L
        if (dir.isFile) return dir.length()
        var total = 0L
        val children = dir.listFiles() ?: return 0L
        for (child in children) {
            total += if (child.isDirectory) directorySizeBytes(child) else child.length()
        }
        return total
    }

    private fun buildStorageDiagnosticsJson(): JSONObject {
        val filesBytes = try {
            directorySizeBytes(storageContext.filesDir)
        } catch (_: Exception) {
            -1L
        }
        val cacheBytes = try {
            listOfNotNull(cacheDir, storageContext.cacheDir)
                .distinctBy { it.absolutePath }
                .sumOf { directorySizeBytes(it) }
        } catch (_: Exception) {
            -1L
        }
        val otaFilesArr = JSONArray()
        val scanDirs = listOf(
            "ota" to getOtaDir(),
            "data_ota" to File("/data/ota_package"),
        )
        for ((prefix, dir) in scanDirs) {
            val entries = try {
                dir.listFiles()?.filter { it.isFile }?.sortedByDescending { it.length() }.orEmpty()
            } catch (_: Exception) {
                emptyList()
            }
            for (f in entries.take(10)) {
                otaFilesArr.put(
                    JSONObject()
                        .put("dir", prefix)
                        .put("name", f.name)
                        .put("bytes", f.length()),
                )
            }
        }
        return JSONObject()
            .put("supervisorFilesBytes", filesBytes)
            .put("supervisorCacheBytes", cacheBytes)
            .put("otaFiles", otaFilesArr)
            .put("systemOtaState", systemOtaManager.state.wireValue)
            .put("systemOtaError", systemOtaManager.lastError ?: "")
    }

    private fun getOtaDir(): File = File(storageContext.filesDir, "ota").apply { mkdirs() }

    private fun getLastGoodKioskFile(): File = File(getOtaDir(), "last_known_good_kiosk.apk")

    companion object {
        private const val TAG = "SecGoSupervisorDaemon"
        private const val CHANNEL_ID = "secgo_supervisor_daemon"
        private const val NOTIF_ID = 1001
        private const val HEALTH_CHECK_TIMEOUT_MS = 60_000L
        private const val HEARTBEAT_FRESHNESS_MS = 120_000L
        private const val REQUIRED_HEALTHY_HEARTBEATS = 2
        private const val NIGHTLY_BACKUP_ACK_TIMEOUT_MS = 10 * 60_000L
        private const val DEFERRED_REBOOT_TIMEOUT_MS = 30 * 60_000L
        private const val MIN_FREE_BYTES_FOR_ROLLBACK_SNAPSHOT = 512L * 1024L * 1024L

        const val ROLE_KIOSK = "kiosk"
        const val ROLE_SUPERVISOR = "supervisor"
        const val ROLE_KIOSK_ROLLBACK = "kiosk_rollback"

        const val INTERNAL_ACTION_INSTALL_RESULT = "com.secgo.supervisor.INTERNAL_INSTALL_RESULT"
        const val INTERNAL_ACTION_KIOSK_REPLACED = "com.secgo.supervisor.INTERNAL_KIOSK_REPLACED"
        const val INTERNAL_ACTION_ENSURE_KIOSK = "com.secgo.supervisor.INTERNAL_ENSURE_KIOSK"
        const val LOCAL_ACTION_STATUS_UPDATED = "com.secgo.supervisor.LOCAL_STATUS_UPDATED"

        fun startServiceCompat(context: Context, intent: Intent) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }
    }
}
