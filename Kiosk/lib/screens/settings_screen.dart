import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';

import 'package:kiosk/services/android_launcher_service.dart';
import 'package:kiosk/services/android_network_service.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  late final KioskServerService _serverService;
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _alipayDiscountController =
      TextEditingController();
  final TextEditingController _wechatDiscountController =
      TextEditingController();
  final SettingsService _settingsService =
      SettingsService(); // Add SettingsService
  final AndroidLauncherService _launcherService = AndroidLauncherService();
  final AndroidNetworkService _networkService = AndroidNetworkService();
  bool _isServerRunning = false;
  bool _isLoading = false;
  bool _showRestoreComplete = false;
  String? _qrData;
  String? _deviceId;
  String? _homeAppPackage;
  String? _homeAppLabel;
  bool _hotspotEnabled = false;
  bool _mobileDataEnabled = false;
  String? _hotspotSsid;
  String? _hotspotPassword;
  String? _hotspotMode;
  bool _networkBusy = false;
  bool _cameraBarcodeRecognitionEnabled = true;
  bool _faceWakeupEnabled = true;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _networkDebounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _serverService = KioskServerService(onRestoreComplete: _onRestoreComplete);
    _homeAppPackage = _settingsService.getHomeAppPackage();
    _homeAppLabel = _settingsService.getHomeAppLabel();
    _alipayDiscountController.text = _formatFold(
      _settingsService.getPaymentDiscountFold('alipay'),
    );
    _wechatDiscountController.text = _formatFold(
      _settingsService.getPaymentDiscountFold('wechat'),
    );
    _cameraBarcodeRecognitionEnabled =
        _settingsService.getCameraBarcodeRecognitionEnabled();
    _faceWakeupEnabled = _settingsService.getFaceWakeupEnabled();
    // Pre-fill PIN if available
    final savedPin = _settingsService.getPin();
    if (savedPin != null) {
      _pinController.text = savedPin;
      // Auto-start server if PIN is available
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startServer();
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadNetworkState();
    });

    _connectivitySub = Connectivity().onConnectivityChanged.listen((_) {
      _onNetworkChanged();
    });
  }

  @override
  void dispose() {
    _networkDebounce?.cancel();
    _connectivitySub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _serverService.stopServer();
    _pinController.dispose();
    _alipayDiscountController.dispose();
    _wechatDiscountController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onNetworkChanged();
    }
  }

  Future<bool> _confirmPin() async {
    final expected = _settingsService.getPin() ?? _pinController.text.trim();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PinInputDialog(expectedPin: expected),
    );
    return ok ?? false;
  }

  Future<void> _pickHomeApp() async {
    final l10n = AppLocalizations.of(context)!;
    final apps = await _launcherService.listLaunchableApps();
    apps.sort((a, b) {
      final al = (a['label'] ?? a['packageName'] ?? '').toLowerCase();
      final bl = (b['label'] ?? b['packageName'] ?? '').toLowerCase();
      return al.compareTo(bl);
    });

    if (!mounted) return;
    final result = await showDialog<Map<String, String>?>(
      context: context,
      builder: (context) {
        var query = '';
        final searchController = TextEditingController();
        return StatefulBuilder(
          builder: (context, setState) {
            final filtered = query.isEmpty
                ? apps
                : apps.where((e) {
                    final label = (e['label'] ?? '').toLowerCase();
                    final pkg = (e['packageName'] ?? '').toLowerCase();
                    final q = query.toLowerCase();
                    return label.contains(q) || pkg.contains(q);
                  }).toList();

            return AlertDialog(
              title: Text(l10n.homeAppTitle),
              content: SizedBox(
                width: 520,
                height: 520,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: searchController,
                      decoration: InputDecoration(
                        hintText: l10n.searchApps,
                        prefixIcon: const Icon(Icons.search),
                      ),
                      onChanged: (v) => setState(() => query = v.trim()),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(child: Text(l10n.noAppsFound))
                          : ListView.builder(
                              itemCount: filtered.length + 1,
                              itemBuilder: (context, index) {
                                if (index == 0) {
                                  final selected = _homeAppPackage == null;
                                  return ListTile(
                                    leading: const Icon(Icons.home_outlined),
                                    title: Text(l10n.launcherDefault),
                                    trailing: selected
                                        ? const Icon(Icons.check)
                                        : null,
                                    onTap: () => Navigator.pop(context, {
                                      'packageName': '',
                                      'label': '',
                                    }),
                                  );
                                }
                                final app = filtered[index - 1];
                                final pkg = app['packageName'] ?? '';
                                final label = app['label'] ?? pkg;
                                final selected = _homeAppPackage == pkg;
                                return ListTile(
                                  title: Text(label),
                                  subtitle: Text(pkg),
                                  trailing: selected
                                      ? const Icon(Icons.check)
                                      : null,
                                  onTap: () => Navigator.pop(context, {
                                    'packageName': pkg,
                                    'label': label,
                                  }),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, null),
                  child: Text(l10n.cancel),
                ),
              ],
            );
          },
        );
      },
    );

    if (!mounted) return;
    if (result == null) return;
    final pkg = (result['packageName'] ?? '').trim();
    final label = (result['label'] ?? '').trim();
    if (pkg.isEmpty) {
      await _settingsService.clearHomeAppSelection();
      if (!mounted) return;
      setState(() {
        _homeAppPackage = null;
        _homeAppLabel = null;
      });
      return;
    }
    await _settingsService.setHomeAppPackage(pkg);
    await _settingsService.setHomeAppLabel(label.isEmpty ? pkg : label);
    if (!mounted) return;
    setState(() {
      _homeAppPackage = pkg;
      _homeAppLabel = label.isEmpty ? pkg : label;
    });
  }

  Future<void> _openLauncher() async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await _confirmPin();
    if (!ok) return;

    await _settingsService.setPendingPaymentOrderId(null);

    final pkg = _settingsService.getHomeAppPackage();
    bool launched = false;
    if (pkg != null && pkg.isNotEmpty) {
      launched = await _launcherService.openApp(pkg);
      if (!launched && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.homeAppOpenFailed(pkg))));
      }
    }
    if (!launched) {
      await _launcherService.openLauncherHome();
    }

    if (!mounted) return;
    Navigator.pop(context, 'reset');
  }

  Widget _buildLauncherSection() {
    final l10n = AppLocalizations.of(context)!;
    final target = _homeAppLabel ?? _homeAppPackage ?? l10n.launcherDefault;
    return Card(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.home_outlined),
            title: Text(l10n.openLauncher),
            subtitle: Text(l10n.launcherTarget(target)),
            onTap: _openLauncher,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.apps_outlined),
            title: Text(l10n.homeAppTitle),
            subtitle: Text(
              _homeAppLabel ?? _homeAppPackage ?? l10n.homeAppNotSet,
            ),
            onTap: _pickHomeApp,
          ),
        ],
      ),
    );
  }

  void _onRestoreComplete() {
    if (_showRestoreComplete) return;
    _runRestoreCompleteFlow();
  }

  Future<void> _runRestoreCompleteFlow() async {
    if (!mounted) return;
    RestoreNotifier.instance.notifyRestored();
    setState(() => _showRestoreComplete = true);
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
    final pin = _pinController.text;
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

    if (_pinController.text.length >= 4) {
      await _startServer(silent: true);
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
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l10n.hotspotChangeInSystemSettings)),
            );
          }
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
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l10n.locationPermissionRequired)),
            );
          }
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
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l10n.locationServiceRequired)),
            );
          }
          return;
        }
        await _networkService.openHotspotSettings();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                message.isEmpty
                    ? l10n.networkToggleFailed
                    : l10n.hotspotFailedWithReason(message),
              ),
            ),
          );
        }
      }
    } catch (_) {
      try {
        await _networkService.openHotspotSettings();
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.networkToggleFailed)));
      }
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
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.networkToggleFailed)));
        }
      }
    } catch (_) {
      try {
        await _networkService.openInternetSettings();
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.networkToggleFailed)));
      }
    } finally {
      await _loadNetworkState();
      await _refreshServerStatus();
      if (mounted) setState(() => _networkBusy = false);
    }
  }

  Widget _buildNetworkSection() {
    final l10n = AppLocalizations.of(context)!;
    final hotspotSubtitle = _hotspotMode == 'system'
        ? (_hotspotSsid != null
              ? '${l10n.hotspotEnabledInSystemSettings}\n${l10n.ssidLabel}: ${_hotspotSsid ?? '-'}\n${l10n.passwordLabel}: ${_hotspotPassword ?? '-'}'
              : '${l10n.hotspotEnabledInSystemSettings}\n${l10n.hotspotChangeInSystemSettings}')
        : (_hotspotEnabled && _hotspotSsid != null
              ? '${l10n.hotspotHint}\n${l10n.ssidLabel}: ${_hotspotSsid ?? '-'}\n${l10n.passwordLabel}: ${_hotspotPassword ?? '-'}'
              : l10n.hotspotHint);
    return Card(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.wifi_tethering_outlined),
            title: Text(l10n.networkSettings),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: _hotspotEnabled,
            onChanged: _networkBusy ? null : _setHotspot,
            title: Text(l10n.hotspot),
            subtitle: Text(hotspotSubtitle),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: _mobileDataEnabled,
            onChanged: _networkBusy ? null : _setMobileData,
            title: Text(l10n.mobileData),
            subtitle: Text(l10n.mobileDataHint),
          ),
        ],
      ),
    );
  }

  String _formatFold(double fold) {
    final s = fold.toStringAsFixed(2);
    return s.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  Future<void> _savePaymentDiscounts() async {
    final l10n = AppLocalizations.of(context)!;
    final alipayFold =
        double.tryParse(_alipayDiscountController.text.trim()) ?? 10.0;
    final wechatFold =
        double.tryParse(_wechatDiscountController.text.trim()) ?? 10.0;
    final valid =
        alipayFold > 0 &&
        alipayFold <= 10 &&
        wechatFold > 0 &&
        wechatFold <= 10;
    if (!valid) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('折扣需在 0~10 之间，例如 9.9')));
      return;
    }
    await _settingsService.setPaymentDiscountFold('alipay', alipayFold);
    await _settingsService.setPaymentDiscountFold('wechat', wechatFold);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.save)));
  }

  Widget _buildPaymentDiscountSection() {
    final l10n = AppLocalizations.of(context)!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '渠道优惠',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text('结算页显示原价；实收自动校验按渠道折扣计算。'),
            const SizedBox(height: 12),
            TextField(
              controller: _alipayDiscountController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '${l10n.paymentMethodAlipay} 折扣(折)',
                hintText: '10',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _wechatDiscountController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '${l10n.paymentMethodWechat} 折扣(折)',
                hintText: '9.9',
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _savePaymentDiscounts,
                child: Text(l10n.save),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _setCameraBarcodeRecognition(bool enabled) async {
    if (enabled) {
      final status = await Permission.camera.status;
      if (!status.isGranted) {
        final next = await Permission.camera.request();
        if (!next.isGranted) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('相机权限被拒绝，无法启用摄像头识别')),
            );
          }
          return;
        }
      }
    }

    await _settingsService.setCameraBarcodeRecognitionEnabled(enabled);
    if (!mounted) return;
    setState(() {
      _cameraBarcodeRecognitionEnabled = enabled;
    });
  }

  Future<void> _setFaceWakeupEnabled(bool enabled) async {
    await _settingsService.setFaceWakeupEnabled(enabled);
    if (!mounted) return;
    setState(() {
      _faceWakeupEnabled = enabled;
    });
  }

  Widget _buildBarcodeRecognitionSection() {
    return Card(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            value: _cameraBarcodeRecognitionEnabled,
            onChanged: _setCameraBarcodeRecognition,
            title: const Text('通过摄像头识别条形码'),
            subtitle: const Text('关闭后保留相机画面，但不进行条码识别'),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: _faceWakeupEnabled,
            onChanged: _setFaceWakeupEnabled,
            title: const Text('检测到人脸自动亮屏'),
            subtitle: const Text('启用后检测到人脸会自动解除黑屏并重置熄屏计时'),
          ),
        ],
      ),
    );
  }

  Future<void> _startServer({bool silent = false}) async {
    final l10n = AppLocalizations.of(context)!;
    if (_isLoading) return;
    if (_pinController.text.length < 4) {
      if (!silent) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.pinLength)));
      }
      return;
    }

    if (!silent) {
      setState(() {
        _isLoading = true;
      });
    }

    _deviceId ??= await _settingsService.getOrCreateDeviceId();
    await _serverService.startServer(_pinController.text, deviceId: _deviceId);

    if (mounted) {
      setState(() {
        _isLoading = false;
        _isServerRunning = _serverService.ipAddress != null;
        _updateQrData();
      });
      if (!silent && _serverService.ipAddress == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.serverNoIp)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.kioskSettings)),
      body: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Center(
              child: _isLoading
                  ? const CircularProgressIndicator()
                  : _isServerRunning
                  ? SingleChildScrollView(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            l10n.kioskReadyToSync,
                            style: TextStyle(fontSize: 24, color: Colors.green),
                          ),
                          const SizedBox(height: 20),
                          if (_qrData != null)
                            Container(
                              color: Colors.white,
                              padding: const EdgeInsets.all(16),
                              child: QrImageView(data: _qrData!, size: 250),
                            ),
                          const SizedBox(height: 20),
                          Text(
                            l10n.ipAddressLabel(
                              _serverService.ipAddress ?? '-',
                              _serverService.port,
                            ),
                          ),
                          const SizedBox(height: 24),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildLauncherSection(),
                                const SizedBox(height: 16),
                                _buildNetworkSection(),
                                const SizedBox(height: 16),
                                _buildPaymentDiscountSection(),
                                const SizedBox(height: 16),
                                _buildBarcodeRecognitionSection(),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton(
                            onPressed: () {
                              // Restart server logic or close page
                              Navigator.pop(context);
                            },
                            child: Text(l10n.close),
                          ),
                        ],
                      ),
                    )
                  : SingleChildScrollView(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            size: 60,
                            color: Colors.red,
                          ),
                          const SizedBox(height: 20),
                          Text(
                            l10n.serverStartFailedTitle,
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            l10n.serverStartFailedMessage,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 24),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildLauncherSection(),
                                const SizedBox(height: 16),
                                _buildNetworkSection(),
                                const SizedBox(height: 16),
                                _buildPaymentDiscountSection(),
                                const SizedBox(height: 16),
                                _buildBarcodeRecognitionSection(),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          ElevatedButton(
                            onPressed: _startServer,
                            child: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
          if (_showRestoreComplete)
            Positioned.fill(
              child: Container(
                color: Colors.black.withValues(alpha: 0.65),
                child: Center(
                  child: AnimatedScale(
                    scale: _showRestoreComplete ? 1 : 0.9,
                    duration: const Duration(milliseconds: 300),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.check_circle,
                          color: Colors.green,
                          size: 96,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          l10n.restoreComplete,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.returningHome,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
