import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/services/android_launcher_service.dart';
import 'package:kiosk/services/android_network_service.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// Streamlined Kiosk Local Maintenance & Pairing Console.
///
/// Full store, display, PIN, catalog, QR, backup, and OTA configuration is
/// managed remotely via Manager App (and future Web Console) over Kiosk API.
/// This local panel keeps only on-device essentials:
/// - Pairing QR & LAN endpoint
/// - On-device network / hotspot / mobile data toggles
/// - Android Notification Listener permission jump
/// - Read-only health readout & emergency exit to Android Launcher
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  final KioskServerService _serverService = KioskServerService.instance;
  final SettingsService _settingsService = SettingsService();
  final AndroidLauncherService _launcherService = AndroidLauncherService();
  final AndroidNetworkService _networkService = AndroidNetworkService();
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();

  bool _isServerRunning = false;
  bool _isLoading = false;
  bool _showRestoreComplete = false;
  String? _qrData;
  String? _deviceId;

  bool _hotspotEnabled = false;
  bool _mobileDataEnabled = false;
  String? _hotspotSsid;
  String? _hotspotPassword;
  String? _hotspotMode;
  bool _networkBusy = false;

  int? _skuCount;
  int? _todayPaidOrderCount;
  bool _notificationAccessEnabled = false;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _networkDebounce;

  @override
  void initState() {
    super.initState();
    ScreenSaverController.pause();
    WidgetsBinding.instance.addObserver(this);
    _serverService.onRestoreComplete = _onRestoreComplete;
    SettingsService.configVersion.addListener(_onConfigChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startServer();
      _loadNetworkState();
      _loadDiagnostics();
      OtaSupervisorService.instance.requestStatus();
    });

    _connectivitySub = Connectivity().onConnectivityChanged.listen((_) {
      _onNetworkChanged();
    });
  }

  @override
  void dispose() {
    ScreenSaverController.resume();
    _networkDebounce?.cancel();
    _connectivitySub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    SettingsService.configVersion.removeListener(_onConfigChanged);
    if (_serverService.onRestoreComplete == _onRestoreComplete) {
      _serverService.onRestoreComplete = null;
    }
    if (!_settingsService.isBackgroundServerEnabled()) {
      _serverService.stopServer();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onNetworkChanged();
      _loadDiagnostics();
    }
  }

  void _onConfigChanged() {
    if (!mounted) return;
    _updateQrData();
    setState(() {});
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _loadDiagnostics() async {
    try {
      final sku = await DatabaseHelper.instance.getProductCount();
      final orders = await DatabaseHelper.instance.getTodayPaidOrderCount();
      final notifOk = Platform.isAndroid
          ? await _notificationListenerService.isEnabled()
          : false;
      if (!mounted) return;
      setState(() {
        _skuCount = sku;
        _todayPaidOrderCount = orders;
        _notificationAccessEnabled = notifOk;
      });
    } catch (_) {}
  }

  Future<bool> _confirmPin() async {
    final expected = _settingsService.getPin();
    if (expected == null || expected.isEmpty) return true;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x9E09090B),
      builder: (context) => PinInputDialog(expectedPin: expected),
    );
    return ok ?? false;
  }

  Future<void> _openLauncher() async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await _confirmPin();
    if (!ok) return;

    await _settingsService.setPendingPaymentOrderId(null);
    await OtaSupervisorService.instance.pauseWatchdog(
      duration: const Duration(minutes: 15),
      reason: 'admin_open_launcher',
    );

    final pkg = _settingsService.getHomeAppPackage();
    bool launched = false;
    if (pkg != null && pkg.isNotEmpty) {
      launched = await _launcherService.openApp(pkg);
      if (!launched && mounted) {
        _showToast(l10n.homeAppOpenFailed(pkg));
      }
    }
    if (!launched) {
      await _launcherService.openLauncherHome();
    }

    if (!mounted) return;
    Navigator.pop(context, 'reset');
  }

  void _onRestoreComplete() {
    if (_showRestoreComplete) return;
    _runRestoreCompleteFlow();
  }

  Future<void> _runRestoreCompleteFlow() async {
    if (!mounted) return;
    RestoreNotifier.instance.notifyRestored();
    setState(() => _showRestoreComplete = true);
    await _loadDiagnostics();
    await Future.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    setState(() => _showRestoreComplete = false);
  }

  Future<void> _loadNetworkState() async {
    try {
      final hotspotInfo = await _networkService.getHotspotInfo();
      final mobile = await _networkService.getMobileDataEnabled();
      if (!mounted) return;
      setState(() {
        _hotspotEnabled = hotspotInfo.enabled;
        _hotspotMode = hotspotInfo.mode;
        _hotspotSsid = hotspotInfo.ssid;
        _hotspotPassword = hotspotInfo.password;
        _mobileDataEnabled = mobile;
      });
    } catch (_) {}
  }

  void _onNetworkChanged() {
    _networkDebounce?.cancel();
    _networkDebounce = Timer(const Duration(milliseconds: 600), () async {
      if (!mounted) return;
      await _loadNetworkState();
      await _refreshServerStatus();
    });
  }

  void _updateQrData() {
    final ip = _serverService.ipAddress;
    final pin = _settingsService.getPin() ?? '';
    if (ip == null || pin.length < 4) {
      _qrData = null;
      return;
    }
    _qrData = jsonEncode({
      'ip': ip,
      'port': _serverService.port,
      'pin': pin,
      'deviceId': _deviceId,
    });
  }

  Future<void> _refreshServerStatus() async {
    if (_isLoading) return;
    if (_serverService.isRunning) {
      await _serverService.refreshIpAddress();
      if (!mounted) return;
      setState(() {
        _isServerRunning = _serverService.ipAddress != null;
        _updateQrData();
      });
      return;
    }

    await _serverService.refreshIpAddress();
    if (!mounted) return;
    if (_serverService.ipAddress == null) {
      setState(() {
        _isServerRunning = false;
        _qrData = null;
      });
      return;
    }

    await _startServer(silent: true);
  }

  Future<void> _startServer({bool silent = false}) async {
    final l10n = AppLocalizations.of(context)!;
    if (_isLoading) return;
    final pin = _settingsService.getPin() ?? '';
    if (pin.length < 4) {
      if (!silent) _showToast(l10n.pinLength);
      return;
    }

    if (!silent) {
      setState(() => _isLoading = true);
    }

    _deviceId ??= await _settingsService.getOrCreateDeviceId();
    await _serverService.startServer(pin, deviceId: _deviceId);

    if (mounted) {
      setState(() {
        _isLoading = false;
        _isServerRunning = _serverService.ipAddress != null;
        _updateQrData();
      });
      if (!silent && _serverService.ipAddress == null) {
        _showToast(l10n.serverNoIp);
      }
    }
  }

  Future<void> _setHotspot(bool enabled) async {
    final l10n = AppLocalizations.of(context)!;
    if (_hotspotMode == 'system') {
      setState(() => _networkBusy = true);
      try {
        final ok = await _networkService.setHotspotEnabled(enabled);
        if (!ok) {
          await _networkService.openHotspotSettings();
          _showToast(l10n.hotspotChangeInSystemSettings);
        }
      } catch (_) {
        try {
          await _networkService.openHotspotSettings();
        } catch (_) {}
      } finally {
        await _loadNetworkState();
        await _refreshServerStatus();
        if (mounted) setState(() => _networkBusy = false);
      }
      return;
    }
    if (enabled) {
      final status = await Permission.location.status;
      if (!status.isGranted) {
        final next = await Permission.location.request();
        if (!next.isGranted) {
          _showToast(l10n.locationPermissionRequired);
          return;
        }
      }
    }
    setState(() => _networkBusy = true);
    try {
      final ok = await _networkService.setHotspotEnabled(enabled);
      if (!ok) {
        final err = await _networkService.getHotspotLastError();
        final message = (err['message'] ?? '').toString();
        if (message == 'location_disabled') {
          await _networkService.openLocationSettings();
          _showToast(l10n.locationServiceRequired);
          return;
        }
        await _networkService.openHotspotSettings();
        _showToast(
          message.isEmpty
              ? l10n.networkToggleFailed
              : l10n.hotspotFailedWithReason(message),
        );
      }
    } catch (_) {
      try {
        await _networkService.openHotspotSettings();
      } catch (_) {}
      _showToast(l10n.networkToggleFailed);
    } finally {
      await _loadNetworkState();
      await _refreshServerStatus();
      if (mounted) setState(() => _networkBusy = false);
    }
  }

  Future<void> _setMobileData(bool enabled) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() => _networkBusy = true);
    try {
      final ok = await _networkService.setMobileDataEnabled(enabled);
      if (!ok) {
        await _networkService.openInternetSettings();
        _showToast(l10n.networkToggleFailed);
      }
    } catch (_) {
      try {
        await _networkService.openInternetSettings();
      } catch (_) {}
      _showToast(l10n.networkToggleFailed);
    } finally {
      await _loadNetworkState();
      await _refreshServerStatus();
      if (mounted) setState(() => _networkBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final l10n = AppLocalizations.of(context)!;
    final kioskId = _settingsService.getKioskId();

    return Scaffold(
      backgroundColor: k.panel,
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                // 58dp Architectural Top Bar
                Container(
                  height: 58,
                  decoration: BoxDecoration(
                    color: k.bg,
                    border: Border(bottom: BorderSide(color: k.ruleHard)),
                  ),
                  child: Row(
                    children: [
                      KioskHardwareButton(
                        onTap: () => Navigator.pop(context),
                        height: 58,
                        borderRadius: 0,
                        invertOnPress: true,
                        backgroundColor: k.card,
                        customBorder: Border(
                          right: BorderSide(color: k.ruleHard),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 22),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.arrow_back_rounded, size: 18, color: k.ink),
                            const SizedBox(width: 8),
                            Text(
                              '返回收银台',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: k.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      const KioskBrandLogo(size: 22),
                      const SizedBox(width: 10),
                      Text(
                        '终端配对与本机维护',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                        ),
                      ),
                      const Spacer(),
                      Padding(
                        padding: const EdgeInsets.only(right: 20),
                        child: Text(
                          'UNIT $kioskId',
                          style: KioskTheme.mono(
                            fontSize: 12,
                            color: k.ink3,
                            letterSpacing: 1.8,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Slim 2-Column Body
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 740;
                      final pairingCard = _buildPairingCard(k, l10n);
                      final localControls = _buildLocalControls(k, l10n);

                      if (isWide) {
                        return SingleChildScrollView(
                          padding: const EdgeInsets.all(20),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(width: 360, child: pairingCard),
                              const SizedBox(width: 18),
                              Expanded(child: localControls),
                            ],
                          ),
                        );
                      }

                      return SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            pairingCard,
                            const SizedBox(height: 16),
                            localControls,
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),

            if (_showRestoreComplete)
              Positioned.fill(
                child: Container(
                  color: const Color(0xCC09090B),
                  alignment: Alignment.center,
                  child: Container(
                    width: 400,
                    padding: const EdgeInsets.all(28),
                    decoration: BoxDecoration(
                      color: k.card,
                      borderRadius: BorderRadius.circular(KioskTheme.rLg),
                      border: Border.all(color: k.ok, width: 2),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle_outline, color: k.ok, size: 64),
                        const SizedBox(height: 14),
                        Text(
                          l10n.restoreComplete,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: k.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.returningHome,
                          style: TextStyle(fontSize: 14, color: k.ink2),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _framedCard(KioskColors k, {required Widget child, Color? border}) {
    return Container(
      decoration: BoxDecoration(
        color: k.card,
        borderRadius: BorderRadius.circular(KioskTheme.rLg),
        border: Border.all(color: border ?? k.lineStrong),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _buildPairingCard(KioskColors k, AppLocalizations l10n) {
    return _framedCard(
      k,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'PAIRING QR',
                  style: KioskTheme.mono(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: k.ink3,
                    letterSpacing: 1.8,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _isServerRunning ? k.okTint : k.errTint,
                    borderRadius: BorderRadius.circular(KioskTheme.rSm),
                  ),
                  child: Text(
                    _isServerRunning ? '● API 服务就绪' : '● 未获取到 IP',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _isServerRunning ? k.ok : k.err,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Center(
              child: _isLoading
                  ? const SizedBox(
                      height: 204,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : _isServerRunning && _qrData != null
                      ? Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: Border.all(color: k.line),
                          ),
                          child: QrImageView(
                            data: _qrData!,
                            size: 192,
                            backgroundColor: Colors.white,
                          ),
                        )
                      : Container(
                          height: 192,
                          width: double.infinity,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: k.panel,
                            borderRadius: BorderRadius.circular(KioskTheme.rMd),
                            border: Border.all(color: k.line),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.wifi_off_rounded, size: 36, color: k.err),
                              const SizedBox(height: 8),
                              Text(
                                l10n.serverStartFailedTitle,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: k.ink,
                                ),
                              ),
                              const SizedBox(height: 10),
                              KioskBrandCta(
                                onTap: _startServer,
                                height: 36,
                                borderRadius: KioskTheme.rMd,
                                padding: const EdgeInsets.symmetric(horizontal: 18),
                                child: Center(
                                  child: Text(
                                    l10n.retry,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
            ),
            const SizedBox(height: 16),
            Text(
              _serverService.ipAddress != null
                  ? '${_serverService.ipAddress}:${_serverService.port}'
                  : '无有效局域网地址',
              textAlign: TextAlign.center,
              style: KioskTheme.mono(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: k.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '使用手机端 Manager App 扫码配对',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: k.ink2),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: k.brandTint,
                borderRadius: BorderRadius.circular(KioskTheme.rMd),
                border: Border.all(color: k.brandBorder),
              ),
              child: Text(
                '门店名称、主题外观、商品改价、收款码、修改 PIN 与 OTA 升级均已迁至 Manager App 统一远程管理。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                  color: k.ink2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocalControls(KioskColors k, AppLocalizations l10n) {
    final hotspotSubtitle = _hotspotMode == 'system'
        ? (_hotspotSsid != null
            ? 'SSID: $_hotspotSsid / PASS: ${_hotspotPassword ?? '-'}'
            : l10n.hotspotChangeInSystemSettings)
        : (_hotspotEnabled && _hotspotSsid != null
            ? 'SSID: $_hotspotSsid / PASS: ${_hotspotPassword ?? '-'}'
            : '无门店 Wi-Fi 时可开启本机热点供手机直连配对');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Read-only Local Status Strip
        ValueListenableBuilder<Map<String, dynamic>?>(
          valueListenable: OtaSupervisorService.instance.statusNotifier,
          builder: (context, status, _) {
            final sysOta = (status?['systemOta'] is Map)
                ? Map<String, dynamic>.from(status!['systemOta'] as Map)
                : const <String, dynamic>{};
            final kioskVer = status != null
                ? 'v${status['kioskVersionName'] ?? '-'}'
                : 'API v${KioskServerService.apiVersion}';
            final romVer = (sysOta['currentRomVersion'] ?? '-').toString();

            return _framedCard(
              k,
              child: Row(
                children: [
                  Expanded(
                    child: _statCell(
                      k,
                      label: 'LOCAL SKU',
                      value: _skuCount != null ? '$_skuCount' : '--',
                    ),
                  ),
                  Container(width: 1, height: 64, color: k.line),
                  Expanded(
                    child: _statCell(
                      k,
                      label: 'TODAY PAID',
                      value: _todayPaidOrderCount != null
                          ? '$_todayPaidOrderCount 笔'
                          : '--',
                    ),
                  ),
                  Container(width: 1, height: 64, color: k.line),
                  Expanded(
                    child: _statCell(
                      k,
                      label: 'KIOSK / ROM',
                      value: '$kioskVer · $romVer',
                      smallValue: true,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 14),

        // On-device Network Controls
        _framedCard(
          k,
          child: Column(
            children: [
              _row(
                k,
                title: '便携热点（无路由器配对直连）',
                subtitle: hotspotSubtitle,
                trailing: KioskSwitch(
                  value: _hotspotEnabled,
                  onChanged: _networkBusy ? null : _setHotspot,
                ),
              ),
              Divider(height: 1, color: k.line),
              _row(
                k,
                title: '移动数据备用链路',
                subtitle: l10n.mobileDataHint,
                trailing: KioskSwitch(
                  value: _mobileDataEnabled,
                  onChanged: _networkBusy ? null : _setMobileData,
                ),
              ),
              Divider(height: 1, color: k.line),
              _row(
                k,
                title: '刷新本机局域网状态',
                subtitle: _serverService.ipAddress != null
                    ? '当前地址：${_serverService.ipAddress}:${_serverService.port}'
                    : '未检测到有效局域网 IP',
                trailing: KioskHardwareButton(
                  onTap: () async {
                    await _loadNetworkState();
                    await _refreshServerStatus();
                    await _loadDiagnostics();
                  },
                  backgroundColor: k.panel,
                  invertOnPress: true,
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Center(
                    child: Text(
                      '刷新状态',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // On-device Permissions & Emergency Maintenance
        _framedCard(
          k,
          child: Column(
            children: [
              _row(
                k,
                title: '微信 / 支付宝通知监听权限',
                subtitle: 'Android 系统要求在本机授予通知使用权，自动收款核销依赖此项',
                trailing: KioskHardwareButton(
                  onTap: () async {
                    await _notificationListenerService.openSettings();
                    await _loadDiagnostics();
                  },
                  backgroundColor:
                      _notificationAccessEnabled ? k.okTint : k.warnTint,
                  borderColor: (_notificationAccessEnabled ? k.ok : k.warn)
                      .withValues(alpha: 0.4),
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Center(
                    child: Text(
                      _notificationAccessEnabled ? '● 已授权' : '○ 去开启授权',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _notificationAccessEnabled ? k.ok : k.warn,
                      ),
                    ),
                  ),
                ),
              ),
              Divider(height: 1, color: k.line),
              _row(
                k,
                title: '退出到系统桌面启动器',
                subtitle: '需再次验证管理员 PIN，并自动暂停 Watchdog 守护 15 分钟',
                trailing: KioskHardwareButton(
                  onTap: _openLauncher,
                  borderColor: k.err,
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Center(
                    child: Text(
                      '退出收银台',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: k.err,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _statCell(
    KioskColors k, {
    required String label,
    required String value,
    bool smallValue = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: KioskTheme.mono(
              fontSize: 10,
              color: k.ink3,
              letterSpacing: 1.4,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: KioskTheme.mono(
              fontSize: smallValue ? 13 : 18,
              fontWeight: FontWeight.w700,
              color: k.ink,
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(
    KioskColors k, {
    required String title,
    String? subtitle,
    required Widget trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: k.ink,
                  ),
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 12, color: k.ink2),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 16),
          trailing,
        ],
      ),
    );
  }
}
