package com.secgo.kiosk

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Color
import android.location.LocationManager
import android.net.wifi.WifiConfiguration
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import android.util.Log
import android.view.InputDevice
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

class MainActivity : FlutterActivity() {
  private var receiver: BroadcastReceiver? = null
  private var audioFeedback: KioskAudioFeedback? = null
  private var wifiMulticastLock: WifiManager.MulticastLock? = null
  private var localHotspotReservation: WifiManager.LocalOnlyHotspotReservation? = null
  private var localHotspotSsid: String? = null
  private var localHotspotPassword: String? = null
  private var lastHotspotErrorCode: Int? = null
  private var lastHotspotErrorMessage: String? = null

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)

    EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENTS_CHANNEL).setStreamHandler(
      object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
          eventSink = events
        }

        override fun onCancel(arguments: Any?) {
          eventSink = null
        }
      },
    )

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "isNotificationListenerEnabled" -> result.success(isNotificationListenerEnabled())
        "getAlipayNotificationState" -> result.success(getAlipayNotificationState())
        "getLatestAlipayNotification" -> result.success(getLatestAlipayNotification())
        "getLatestAlipayPaymentNotification" -> result.success(getLatestAlipayPaymentNotification())
        "getActiveAlipayNotificationsSnapshot" -> result.success(getActiveAlipayNotificationsSnapshot())
        "getWechatNotificationState" -> result.success(getWechatNotificationState())
        "getLatestWechatNotification" -> result.success(getLatestWechatNotification())
        "getLatestWechatPaymentNotification" -> result.success(getLatestWechatPaymentNotification())
        "getActiveWechatNotificationsSnapshot" -> result.success(getActiveWechatNotificationsSnapshot())
        "openLauncherHome" -> {
          val homeIntent =
            Intent(Intent.ACTION_MAIN).apply {
              addCategory(Intent.CATEGORY_HOME)
            }
          val candidates =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
              packageManager.queryIntentActivities(homeIntent, PackageManager.ResolveInfoFlags.of(0))
            } else {
              @Suppress("DEPRECATION")
              packageManager.queryIntentActivities(homeIntent, 0)
            }
          val nonSelfLaunchers =
            candidates
              .mapNotNull { it.activityInfo }
              .filter { it.packageName != packageName }
          val target =
            nonSelfLaunchers.firstOrNull { it.packageName == "com.android.launcher3" }
              ?: nonSelfLaunchers.firstOrNull()
          if (target != null) {
            val launch =
              Intent(Intent.ACTION_MAIN).apply {
                addCategory(Intent.CATEGORY_HOME)
                setClassName(target.packageName, target.name)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
              }
            startActivity(launch)
          } else {
            startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
          }
          result.success(true)
        }
        "openApp" -> {
          val pkg = call.argument<String>("packageName")?.trim()
          if (pkg.isNullOrBlank()) {
            result.success(false)
            return@setMethodCallHandler
          }
          val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
          if (launchIntent == null) {
            result.success(false)
            return@setMethodCallHandler
          }
          launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
          startActivity(launchIntent)
          result.success(true)
        }
        "listLaunchableApps" -> {
          val intent =
            Intent(Intent.ACTION_MAIN).apply {
              addCategory(Intent.CATEGORY_LAUNCHER)
            }

          val activities =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
              packageManager.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0))
            } else {
              @Suppress("DEPRECATION")
              packageManager.queryIntentActivities(intent, 0)
            }

          val resultList =
            activities.map { ri ->
              val label = ri.loadLabel(packageManager)?.toString() ?: ""
              val pkg = ri.activityInfo?.packageName ?: ""
              mapOf(
                "packageName" to pkg,
                "label" to label,
              )
            }.filter { it["packageName"]?.isNotBlank() == true }
          result.success(resultList)
        }
        "openNotificationListenerSettings" -> {
          startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
          result.success(true)
        }
        else -> result.notImplemented()
      }
    }

    EventChannel(flutterEngine.dartExecutor.binaryMessenger, OTA_EVENTS_CHANNEL).setStreamHandler(
      object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
          otaEventSink = events
        }

        override fun onCancel(arguments: Any?) {
          otaEventSink = null
        }
      },
    )

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DISPLAY_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "setScreenBrightness" -> {
          val raw = call.argument<Double>("brightness")
          runOnUiThread {
            applyWindowBrightness(raw?.toFloat())
          }
          result.success(true)
        }
        else -> result.notImplemented()
      }
    }

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL).setMethodCallHandler { call, result ->
      val audio = audioFeedback ?: KioskAudioFeedback(this).also { audioFeedback = it }
      when (call.method) {
        "playScanSuccess" -> {
          audio.playScanSuccess()
          result.success(true)
        }
        "playScanError" -> {
          audio.playScanError()
          result.success(true)
        }
        "playPaymentSuccess" -> {
          audio.playPaymentSuccess()
          result.success(true)
        }
        "speak" -> {
          val text = call.argument<String>("text") ?: ""
          result.success(audio.speak(text))
        }
        "isTtsReady" -> {
          result.success(audio.isTtsReady())
        }
        "hasExternalHidKeyboard" -> {
          val hasExternal = InputDevice.getDeviceIds().any { id ->
            val dev = InputDevice.getDevice(id)
            dev != null &&
              dev.isExternal &&
              (dev.sources and InputDevice.SOURCE_KEYBOARD) == InputDevice.SOURCE_KEYBOARD
          }
          result.success(hasExternal)
        }
        else -> result.notImplemented()
      }
    }

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, OTA_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "isSupervisorInstalled" -> result.success(SupervisorBridge.isSupervisorInstalled(this))
        "wakeSupervisor" -> result.success(SupervisorBridge.wakeSupervisor(this))
        "getLastSupervisorStatus" -> result.success(SupervisorBridge.getLastStatus(this))
        "getStagingDirPath" -> result.success(SupervisorBridge.getStagingDirPath(this))
        "getOwnVersionInfo" -> {
          val (code, name) = SupervisorBridge.getOwnVersionInfo(this)
          result.success(mapOf("versionCode" to code, "versionName" to name))
        }
        "sendHeartbeat" -> {
          val cartEmpty = call.argument<Boolean>("cartEmpty") ?: true
          val hasPendingPayment = call.argument<Boolean>("hasPendingPayment") ?: false
          val isForeground = call.argument<Boolean>("isForeground") ?: true
          result.success(
            SupervisorBridge.sendHeartbeat(this, cartEmpty, hasPendingPayment, isForeground),
          )
        }
        "requestStatus" -> {
          result.success(SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_REQUEST_STATUS))
        }
        "checkNow" -> {
          result.success(SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_CHECK_NOW))
        }
        "updateConfig" -> {
          val payload = call.argument<String>("payloadJson") ?: "{}"
          result.success(
            SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_UPDATE_CONFIG) {
              putExtra(SupervisorBridge.EXTRA_PAYLOAD_JSON, payload)
            },
          )
        }
        "pauseWatchdog" -> {
          val durationMs = (call.argument<Number>("durationMs")?.toLong()) ?: (15 * 60_000L)
          val reason = call.argument<String>("reason") ?: "admin"
          result.success(
            SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_PAUSE_WATCHDOG) {
              putExtra(SupervisorBridge.EXTRA_PAUSE_DURATION_MS, durationMs)
              putExtra(SupervisorBridge.EXTRA_REASON, reason)
            },
          )
        }
        "resumeWatchdog" -> {
          result.success(SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_RESUME_WATCHDOG))
        }
        "rebootDevice" -> {
          val forceImmediate = call.argument<Boolean>("forceImmediate") ?: false
          result.success(
            SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_REBOOT_DEVICE) {
              putExtra(SupervisorBridge.EXTRA_IMMEDIATE, forceImmediate)
            },
          )
        }
        "confirmSystemOta" -> {
          val bypassPowerCheck = call.argument<Boolean>("bypassPowerCheck") ?: false
          result.success(
            SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_CONFIRM_SYSTEM_OTA) {
              putExtra("bypass_power_check", bypassPowerCheck)
            },
          )
        }
        "cancelSystemOta" -> {
          result.success(SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_CANCEL_SYSTEM_OTA))
        }
        "reportDbBackupResult" -> {
          val success = call.argument<Boolean>("success") ?: false
          result.success(
            SupervisorBridge.sendExplicitCommand(this, SupervisorBridge.ACTION_DB_BACKUP_RESULT) {
              putExtra(SupervisorBridge.EXTRA_SUCCESS, success)
            },
          )
        }
        "pushLocalPackage" -> {
          val filePath = call.argument<String>("filePath") ?: ""
          val target = call.argument<String>("target") ?: ""
          val expectedSha256 = call.argument<String>("expectedSha256")
          val immediate = call.argument<Boolean>("immediate") ?: true
          val romVersion = call.argument<String>("romVersion")
          val releaseNotes = call.argument<String>("releaseNotes")
          result.success(
            SupervisorBridge.pushLocalPackage(
              context = this,
              filePath = filePath,
              target = target,
              expectedSha256 = expectedSha256,
              immediate = immediate,
              romVersion = romVersion,
              releaseNotes = releaseNotes,
            ),
          )
        }
        else -> result.notImplemented()
      }
    }

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NETWORK_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "getHotspotEnabled" -> result.success(localHotspotReservation != null || isSystemHotspotEnabled())
        "getHotspotInfo" -> {
          val systemEnabled = isSystemHotspotEnabled()
          Log.d("SecgoNetwork", "getHotspotInfo: systemEnabled=$systemEnabled localReservation=${localHotspotReservation != null}")
          val systemConfig = if (systemEnabled && localHotspotReservation == null) {
            val cfg = getSystemHotspotConfig()
            Log.d("SecgoNetwork", "getHotspotInfo: systemConfig ssid=${cfg?.first} password=${cfg?.second?.let { "***." + it.takeLast(2) }}")
            cfg
          } else {
            null
          }
          result.success(
            mapOf(
              "enabled" to (localHotspotReservation != null || systemEnabled),
              "mode" to (if (localHotspotReservation != null) "local" else if (systemEnabled) "system" else null),
              "ssid" to
                (if (localHotspotReservation != null) {
                  localHotspotSsid
                } else {
                  systemConfig?.first
                }),
              "password" to
                (if (localHotspotReservation != null) {
                  localHotspotPassword
                } else {
                  systemConfig?.second
                }),
            ),
          )
        }
        "getHotspotLastError" -> {
          result.success(
            mapOf(
              "code" to lastHotspotErrorCode,
              "message" to lastHotspotErrorMessage,
            ),
          )
        }
        "setHotspotEnabled" -> {
          val enabled = call.argument<Boolean>("enabled") == true
          lastHotspotErrorCode = null
          lastHotspotErrorMessage = null
          if (!enabled) {
            localHotspotReservation?.close()
            localHotspotReservation = null
            localHotspotSsid = null
            localHotspotPassword = null
            if (isSystemHotspotEnabled()) {
              val ok = disableSystemHotspot()
              result.success(ok)
              return@setMethodCallHandler
            } else {
              result.success(true)
              return@setMethodCallHandler
            }
          }

          if (isSystemHotspotEnabled()) {
            result.success(true)
            return@setMethodCallHandler
          }

          if (localHotspotReservation != null) {
            result.success(true)
            return@setMethodCallHandler
          }

          if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            lastHotspotErrorMessage = "unsupported_sdk"
            result.success(false)
            return@setMethodCallHandler
          }

          try {
            val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            if (!wifiManager.isWifiEnabled) {
              try {
                @Suppress("DEPRECATION")
                wifiManager.isWifiEnabled = true
              } catch (_: Exception) {
              }
            }

            val locationManager = applicationContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val locationEnabled =
              try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                  // On embedded Android 9/10 kiosks without GPS or GMS (like HST-D1 RK3399),
                  // GPS_PROVIDER and NETWORK_PROVIDER are absent even when Location is ON.
                  locationManager.isLocationEnabled
                } else {
                  locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                    locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
                }
              } catch (_: Exception) {
                false
              }
            if (!locationEnabled) {
              lastHotspotErrorMessage = "location_disabled"
              result.success(false)
              return@setMethodCallHandler
            }

            wifiManager.startLocalOnlyHotspot(
              object : WifiManager.LocalOnlyHotspotCallback() {
                override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation) {
                  localHotspotReservation = reservation
                  val config = reservation.wifiConfiguration
                  localHotspotSsid = config?.SSID
                  localHotspotPassword = config?.preSharedKey
                  result.success(true)
                }

                override fun onStopped() {
                  localHotspotReservation?.close()
                  localHotspotReservation = null
                  localHotspotSsid = null
                  localHotspotPassword = null
                }

                override fun onFailed(reason: Int) {
                  localHotspotReservation?.close()
                  localHotspotReservation = null
                  localHotspotSsid = null
                  localHotspotPassword = null
                  lastHotspotErrorCode = reason
                  lastHotspotErrorMessage =
                    when (reason) {
                      WifiManager.LocalOnlyHotspotCallback.ERROR_NO_CHANNEL -> "no_channel"
                      WifiManager.LocalOnlyHotspotCallback.ERROR_TETHERING_DISALLOWED -> "tethering_disallowed"
                      WifiManager.LocalOnlyHotspotCallback.ERROR_INCOMPATIBLE_MODE -> "incompatible_mode"
                      else -> "failed_$reason"
                    }
                  result.success(false)
                }
              },
              Handler(Looper.getMainLooper()),
            )
          } catch (e: Exception) {
            Log.w("SecgoNetwork", "startLocalOnlyHotspot exception: ${e.message}", e)
            lastHotspotErrorMessage = e.message?.takeIf { it.isNotBlank() } ?: "exception"
            result.success(false)
          }
        }
        "openHotspotSettings" -> {
          try {
            startActivity(Intent("android.settings.TETHER_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
          } catch (_: Exception) {
            startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
          }
          result.success(true)
        }
        "openLocationSettings" -> {
          try {
            startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
          } catch (_: Exception) {
          }
          result.success(true)
        }
        "getMobileDataEnabled" -> {
          val enabled = try {
            val tm = getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
              tm.isDataEnabled
            } else {
              Settings.Global.getInt(contentResolver, "mobile_data", 0) == 1
            }
          } catch (_: Exception) {
            try {
              Settings.Global.getInt(contentResolver, "mobile_data", 0) == 1
            } catch (_: Exception) {
              false
            }
          }
          result.success(enabled)
        }
        "setMobileDataEnabled" -> {
          val enabled = call.argument<Boolean>("enabled") == true
          val ok = try {
            val tm = getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            setMobileDataEnabled(tm, enabled)
          } catch (e: Exception) {
            Log.w("SecgoNetwork", "setMobileDataEnabled failed: ${e.message}")
            false
          }
          result.success(ok)
        }
        "openInternetSettings" -> {
          try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
              startActivity(Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } else {
              startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
          } catch (_: Exception) {
          }
          result.success(true)
        }
        else -> result.notImplemented()
      }
    }
  }

  override fun onCreate(savedInstanceState: android.os.Bundle?) {
    super.onCreate(savedInstanceState)
    applyImmersiveKioskMode()
    acquireWifiMulticastLock()

    receiver =
      object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
          when (intent.action) {
            SecgoNotificationListenerService.ACTION_NOTIFICATION_STATE -> {
              val hasAlipay = intent.getBooleanExtra(SecgoNotificationListenerService.KEY_HAS_ALIPAY, false)
              val hasWechat = intent.getBooleanExtra(SecgoNotificationListenerService.KEY_HAS_WECHAT, false)
              val updatedAt = intent.getLongExtra(SecgoNotificationListenerService.KEY_UPDATED_AT_MS, 0L)
              val latestAlipayJson = intent.getStringExtra(SecgoNotificationListenerService.KEY_LAST_ALIPAY_JSON)
              val latestAlipayPaymentJson =
                intent.getStringExtra(SecgoNotificationListenerService.KEY_LAST_ALIPAY_PAYMENT_JSON)
              val latestWechatJson = intent.getStringExtra(SecgoNotificationListenerService.KEY_LAST_WECHAT_JSON)
              val latestWechatPaymentJson =
                intent.getStringExtra(SecgoNotificationListenerService.KEY_LAST_WECHAT_PAYMENT_JSON)
              eventSink?.success(
                mapOf(
                  "type" to "state",
                  "hasAlipay" to hasAlipay,
                  "hasWechat" to hasWechat,
                  "updatedAtMs" to updatedAt,
                  "alipay" to (parseJsonToMap(latestAlipayJson) ?: emptyMap<String, Any>()),
                  "alipayPayment" to (parseJsonToMap(latestAlipayPaymentJson) ?: emptyMap<String, Any>()),
                  "wechat" to (parseJsonToMap(latestWechatJson) ?: emptyMap<String, Any>()),
                  "wechatPayment" to (parseJsonToMap(latestWechatPaymentJson) ?: emptyMap<String, Any>()),
                ),
              )
            }
            SecgoNotificationListenerService.ACTION_NOTIFICATION_POSTED -> {
              val postedJson = intent.getStringExtra(SecgoNotificationListenerService.KEY_POSTED_JSON)
              Log.i("SecgoNotif", "ACTION_NOTIFICATION_POSTED eventSink=${eventSink != null} postedJson=${postedJson != null}")
              eventSink?.success(
                mapOf(
                  "type" to "posted",
                  "notification" to (parseJsonToMap(postedJson) ?: emptyMap<String, Any>()),
                ),
              )
            }
            else -> {
            }
          }
        }
      }

    val filter =
      IntentFilter().apply {
        addAction(SecgoNotificationListenerService.ACTION_NOTIFICATION_STATE)
        addAction(SecgoNotificationListenerService.ACTION_NOTIFICATION_POSTED)
      }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      registerReceiver(
        receiver,
        filter,
        SecgoNotificationListenerService.PERMISSION_INTERNAL_BROADCAST,
        null,
        Context.RECEIVER_NOT_EXPORTED,
      )
    } else {
      @Suppress("DEPRECATION")
      registerReceiver(
        receiver,
        filter,
        SecgoNotificationListenerService.PERMISSION_INTERNAL_BROADCAST,
        null,
      )
    }
  }

  override fun onPostResume() {
    super.onPostResume()
    applyImmersiveKioskMode()
  }

  override fun onWindowFocusChanged(hasFocus: Boolean) {
    super.onWindowFocusChanged(hasFocus)
    if (hasFocus) {
      applyImmersiveKioskMode()
    }
  }

  private fun applyWindowBrightness(level: Float?) {
    val lp = window.attributes
    lp.screenBrightness = if (level == null) {
      WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
    } else {
      level.coerceIn(0.05f, 1.0f)
    }
    window.attributes = lp
  }

  private fun applyImmersiveKioskMode() {
    @Suppress("DEPRECATION")
    run {
      window.statusBarColor = Color.TRANSPARENT
      window.navigationBarColor = Color.TRANSPARENT
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      window.setDecorFitsSystemWindows(false)
      window.insetsController?.let { controller ->
        controller.systemBarsBehavior =
          WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsets.Type.systemBars())
      }
    } else {
      @Suppress("DEPRECATION")
      window.decorView.systemUiVisibility = (
        View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
          or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
          or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
          or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
          or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
          or View.SYSTEM_UI_FLAG_FULLSCREEN
        )
    }
  }

  override fun onDestroy() {
    applyWindowBrightness(null)
    receiver?.let {
      try {
        unregisterReceiver(it)
      } catch (_: Exception) {
      }
    }
    receiver = null
    audioFeedback?.release()
    audioFeedback = null
    releaseWifiMulticastLock()
    localHotspotReservation?.close()
    localHotspotReservation = null
    localHotspotSsid = null
    localHotspotPassword = null
    lastHotspotErrorCode = null
    lastHotspotErrorMessage = null
    super.onDestroy()
  }

  private fun acquireWifiMulticastLock() {
    try {
      if (wifiMulticastLock?.isHeld == true) return
      val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
      val lock = wifiManager.createMulticastLock("secgo_udp_discovery").apply {
        setReferenceCounted(false)
        acquire()
      }
      wifiMulticastLock = lock
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "Failed to acquire Wi-Fi MulticastLock: ${e.message}")
    }
  }

  private fun releaseWifiMulticastLock() {
    try {
      wifiMulticastLock?.let { if (it.isHeld) it.release() }
    } catch (_: Exception) {
    } finally {
      wifiMulticastLock = null
    }
  }

  private fun isNotificationListenerEnabled(): Boolean {
    val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
    return enabled.contains(packageName)
  }

  private fun isSystemHotspotEnabled(): Boolean {
    return try {
      val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
      try {
        val m = wifiManager.javaClass.getDeclaredMethod("isWifiApEnabled")
        m.isAccessible = true
        (m.invoke(wifiManager) as? Boolean) == true
      } catch (_: Exception) {
        val m = wifiManager.javaClass.getDeclaredMethod("getWifiApState")
        m.isAccessible = true
        val state = (m.invoke(wifiManager) as? Int) ?: return false
        state == 13 || state == 12
      }
    } catch (_: Exception) {
      false
    }
  }

  private fun getSystemHotspotConfig(): kotlin.Pair<String?, String?>? {
    val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      try {
        val m = wifiManager.javaClass.getDeclaredMethod("getSoftApConfiguration")
        m.isAccessible = true
        val softApConfig = m.invoke(wifiManager)
        if (softApConfig != null) {
          val ssidMethod = softApConfig.javaClass.getMethod("getSsid")
          val passphraseMethod = softApConfig.javaClass.getMethod("getPassphrase")
          val ssid = ssidMethod.invoke(softApConfig) as? String
          val password = passphraseMethod.invoke(softApConfig) as? String
          if (!ssid.isNullOrBlank()) {
            return kotlin.Pair(ssid, password)
          }
        }
      } catch (e: Exception) {
        Log.w("SecgoNetwork", "getSoftApConfiguration failed: ${e.message}")
      }
    }

    getWifiApConfiguration(wifiManager)?.let { config ->
      if (!config.SSID.isNullOrBlank()) {
        return kotlin.Pair(config.SSID, config.preSharedKey)
      }
    }

    return getStoredTetheringConfig()
  }

  private fun getWifiApConfiguration(wifiManager: WifiManager): WifiConfiguration? {
    return try {
      val m = wifiManager.javaClass.getDeclaredMethod("getWifiApConfiguration")
      m.isAccessible = true
      m.invoke(wifiManager) as? WifiConfiguration
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "getWifiApConfiguration failed: ${e.message}")
      null
    }
  }

  private fun getStoredTetheringConfig(): kotlin.Pair<String?, String?>? {
    val resolver = contentResolver
    val ssidKeys = listOf("tether_wifi_ssid", "wifi_tether_ssid", "tether_ssid")
    val ssid = ssidKeys
      .mapNotNull { Settings.Global.getString(resolver, it)?.takeIf { it.isNotBlank() } }
      .firstOrNull()
    if (ssid.isNullOrBlank()) return null
    val passwordKeys = listOf("tether_wifi_password", "tether_wifi_pass", "tether_wifi_psk", "wifi_tether_password")
    val password = passwordKeys
      .mapNotNull { Settings.Global.getString(resolver, it)?.takeIf { it.isNotBlank() } }
      .firstOrNull()
    return kotlin.Pair(ssid, password)
  }

  private fun disableSystemHotspot(): Boolean {
    val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    val wifiConfig = getWifiApConfiguration(wifiManager)

    // Try setWifiApEnabled first
    try {
      val m = wifiManager.javaClass.getDeclaredMethod("setWifiApEnabled", WifiConfiguration::class.java, Boolean::class.javaPrimitiveType)
      m.isAccessible = true
      m.invoke(wifiManager, wifiConfig, false)
      Log.d("SecgoNetwork", "disableSystemHotspot: setWifiApEnabled succeeded")
      return true
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "disableSystemHotspot: setWifiApEnabled failed: ${e.message}")
    }

    // Try stopSoftAp
    try {
      val m = wifiManager.javaClass.getDeclaredMethod("stopSoftAp")
      m.isAccessible = true
      val result = m.invoke(wifiManager)
      Log.d("SecgoNetwork", "disableSystemHotspot: stopSoftAp result=$result")
      return result == true
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "disableSystemHotspot: stopSoftAp failed: ${e.message}")
    }

    lastHotspotErrorMessage = "system_disable_blocked"
    return false
  }

  private fun setMobileDataEnabled(tm: TelephonyManager, enabled: Boolean): Boolean {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      try {
        tm.setDataEnabled(enabled)
        true
      } catch (e: Exception) {
        Log.w("SecgoNetwork", "setDataEnabled(boolean) failed: ${e.message}")
        trySetDataEnabledWithSubscription(tm, enabled)
      }
    } else {
      tryLegacySetDataEnabled(tm, enabled)
    }
  }

  private fun trySetDataEnabledWithSubscription(tm: TelephonyManager, enabled: Boolean): Boolean {
    val subId = getDefaultDataSubscriptionId() ?: return false
    return try {
      val method =
        tm.javaClass.getDeclaredMethod("setDataEnabled", Int::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
      method.isAccessible = true
      method.invoke(tm, subId, enabled)
      true
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "setDataEnabled(subId) failed: ${e.message}")
      false
    }
  }

  private fun tryLegacySetDataEnabled(tm: TelephonyManager, enabled: Boolean): Boolean {
    return try {
      val method = tm.javaClass.getDeclaredMethod("setDataEnabled", Boolean::class.java)
      method.isAccessible = true
      method.invoke(tm, enabled)
      true
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "legacy setDataEnabled failed: ${e.message}")
      false
    }
  }

  private fun getDefaultDataSubscriptionId(): Int? {
    return try {
      val id = SubscriptionManager.getDefaultDataSubscriptionId()
      if (id != SubscriptionManager.INVALID_SUBSCRIPTION_ID) id else null
    } catch (e: Exception) {
      Log.w("SecgoNetwork", "getDefaultDataSubscriptionId failed: ${e.message}")
      null
    }
  }

  private fun getAlipayNotificationState(): Map<String, Any> {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val hasAlipay = prefs.getBoolean(SecgoNotificationListenerService.KEY_HAS_ALIPAY, false)
    val updatedAt = prefs.getLong(SecgoNotificationListenerService.KEY_UPDATED_AT_MS, 0L)
    return mapOf(
      "enabled" to isNotificationListenerEnabled(),
      "hasAlipay" to hasAlipay,
      "updatedAtMs" to updatedAt,
    )
  }

  private fun getLatestAlipayNotification(): Map<String, Any>? {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val json = prefs.getString(SecgoNotificationListenerService.KEY_LAST_ALIPAY_JSON, null) ?: return null
    return parseJsonToMap(json)
  }

  private fun getLatestAlipayPaymentNotification(): Map<String, Any>? {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val json = prefs.getString(SecgoNotificationListenerService.KEY_LAST_ALIPAY_PAYMENT_JSON, null) ?: return null
    return parseJsonToMap(json)
  }

  private fun getActiveAlipayNotificationsSnapshot(): List<Map<String, Any>> {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val json = prefs.getString(SecgoNotificationListenerService.KEY_ACTIVE_ALIPAY_SNAPSHOT_JSON, null) ?: return emptyList()
    return parseJsonToListOfMaps(json)
  }

  private fun getWechatNotificationState(): Map<String, Any> {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val hasWechat = prefs.getBoolean(SecgoNotificationListenerService.KEY_HAS_WECHAT, false)
    val updatedAt = prefs.getLong(SecgoNotificationListenerService.KEY_UPDATED_AT_MS, 0L)
    return mapOf(
      "enabled" to isNotificationListenerEnabled(),
      "hasWechat" to hasWechat,
      "updatedAtMs" to updatedAt,
    )
  }

  private fun getLatestWechatNotification(): Map<String, Any>? {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val json = prefs.getString(SecgoNotificationListenerService.KEY_LAST_WECHAT_JSON, null) ?: return null
    return parseJsonToMap(json)
  }

  private fun getLatestWechatPaymentNotification(): Map<String, Any>? {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val json = prefs.getString(SecgoNotificationListenerService.KEY_LAST_WECHAT_PAYMENT_JSON, null) ?: return null
    return parseJsonToMap(json)
  }

  private fun getActiveWechatNotificationsSnapshot(): List<Map<String, Any>> {
    val prefs = getSharedPreferences(SecgoNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
    val json = prefs.getString(SecgoNotificationListenerService.KEY_ACTIVE_WECHAT_SNAPSHOT_JSON, null) ?: return emptyList()
    return parseJsonToListOfMaps(json)
  }

  private fun parseJsonToMap(json: String?): Map<String, Any>? {
    if (json == null || json.isBlank()) return null
    return try {
      val obj = JSONObject(json)
      val map = mutableMapOf<String, Any>()
      val it = obj.keys()
      while (it.hasNext()) {
        val k = it.next()
        val v = obj.opt(k)
        if (v == null || v == JSONObject.NULL) continue
        map[k] = v
      }
      map
    } catch (_: Exception) {
      null
    }
  }

  private fun parseJsonToListOfMaps(json: String?): List<Map<String, Any>> {
    if (json == null || json.isBlank()) return emptyList()
    return try {
      val arr = JSONArray(json)
      val result = mutableListOf<Map<String, Any>>()
      for (i in 0 until arr.length()) {
        val obj = arr.optJSONObject(i) ?: continue
        result.add(parseJsonToMap(obj.toString()) ?: continue)
      }
      result
    } catch (_: Exception) {
      emptyList()
    }
  }

  companion object {
    private const val METHOD_CHANNEL = "com.secgo.kiosk/notification_listener"
    private const val EVENTS_CHANNEL = "com.secgo.kiosk/notifications"
    private const val NETWORK_CHANNEL = "com.secgo.kiosk/network"
    private const val DISPLAY_CHANNEL = "com.secgo.kiosk/display"
    private const val AUDIO_CHANNEL = "com.secgo.kiosk/audio"
    private const val OTA_CHANNEL = "com.secgo.kiosk/ota"
    private const val OTA_EVENTS_CHANNEL = "com.secgo.kiosk/ota_events"

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var otaEventSink: EventChannel.EventSink? = null

    fun emitOtaEvent(event: Map<String, Any?>) {
      Handler(Looper.getMainLooper()).post {
        otaEventSink?.success(event)
      }
    }
  }
}
