import 'dart:convert';
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';

import 'package:kiosk/services/android_launcher_service.dart';
import 'package:kiosk/services/android_network_service.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  final KioskServerService _serverService = KioskServerService.instance;
  final TextEditingController _pinController = TextEditingController();
  final SettingsService _settingsService = SettingsService(); // Add SettingsService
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
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _networkDebounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _serverService.onRestoreComplete = _onRestoreComplete;
    _homeAppPackage = _settingsService.getHomeAppPackage();
    _homeAppLabel = _settingsService.getHomeAppLabel();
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
      OtaSupervisorService.instance.requestStatus();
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
    if (_serverService.onRestoreComplete == _onRestoreComplete) {
      _serverService.onRestoreComplete = null;
    }
    if (!_settingsService.isBackgroundServerEnabled()) {
      _serverService.stopServer();
    }
    _pinController.dispose();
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
                                    trailing: selected ? const Icon(Icons.check) : null,
                                    onTap: () => Navigator.pop(context, {'packageName': '', 'label': ''}),
                                  );
                                }
                                final app = filtered[index - 1];
                                final pkg = app['packageName'] ?? '';
                                final label = app['label'] ?? pkg;
                                final selected = _homeAppPackage == pkg;
                                return ListTile(
                                  title: Text(label),
                                  subtitle: Text(pkg),
                                  trailing: selected ? const Icon(Icons.check) : null,
                                  onTap: () => Navigator.pop(context, {'packageName': pkg, 'label': label}),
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
    await OtaSupervisorService.instance.pauseWatchdog(
      duration: const Duration(minutes: 15),
      reason: 'admin_open_launcher',
    );

    final pkg = _settingsService.getHomeAppPackage();
    bool launched = false;
    if (pkg != null && pkg.isNotEmpty) {
      launched = await _launcherService.openApp(pkg);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.homeAppOpenFailed(pkg))),
        );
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
            subtitle: Text(_homeAppLabel ?? _homeAppPackage ?? l10n.homeAppNotSet),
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
    } catch (_) {
    }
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
        } catch (_) {
        }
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
                message.isEmpty ? l10n.networkToggleFailed : l10n.hotspotFailedWithReason(message),
              ),
            ),
          );
        }
      }
    } catch (_) {
      try {
        await _networkService.openHotspotSettings();
      } catch (_) {
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.networkToggleFailed)),
        );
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
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l10n.networkToggleFailed)),
          );
        }
      }
    } catch (_) {
      try {
        await _networkService.openInternetSettings();
      } catch (_) {
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.networkToggleFailed)),
        );
      }
    } finally {
      await _loadNetworkState();
      await _refreshServerStatus();
      if (mounted) setState(() => _networkBusy = false);
    }
  }

  Future<void> _openOtaConfigDialog(Map<String, dynamic>? currentStatus) async {
    final cfg = (currentStatus?['config'] is Map)
        ? Map<String, dynamic>.from(currentStatus!['config'] as Map)
        : <String, dynamic>{};

    final manifestController = TextEditingController(
      text: (cfg['manifestUrl'] ??
              'https://github.com/AkarinServer/SecGo/releases/latest/download/ota-manifest.json')
          .toString(),
    );
    final mirrorController = TextEditingController(
      text: (cfg['mirrorPrefix'] ?? '').toString(),
    );
    var autoAppUpdate = cfg['autoAppUpdateEnabled'] as bool? ?? true;
    var autoSystemDownload = cfg['autoSystemDownloadEnabled'] as bool? ?? true;
    var watchdogEnabled = cfg['watchdogEnabled'] as bool? ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('OTA 源与守护配置'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: manifestController,
                        decoration: const InputDecoration(
                          labelText: 'Manifest URL',
                          hintText: 'https://.../ota-manifest.json',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: mirrorController,
                        decoration: const InputDecoration(
                          labelText: 'GitHub 镜像加速前缀（可选）',
                          hintText: '例如：https://ghproxy.example.com',
                        ),
                      ),
                      const SizedBox(height: 12),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('应用全自动静默 OTA'),
                        subtitle: const Text('空闲无结账时自动升级 Kiosk 与 Supervisor'),
                        value: autoAppUpdate,
                        onChanged: (v) => setDialogState(() => autoAppUpdate = v),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('系统 OTA 后台静默下载（半自动安装）'),
                        subtitle: const Text('仅下载并校验签名，绝不自动重启刷机'),
                        value: autoSystemDownload,
                        onChanged: (v) => setDialogState(() => autoSystemDownload = v),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('双应用互相拉起守护（Watchdog）'),
                        subtitle: const Text('异常闪退后自动重新拉起 Kiosk'),
                        value: watchdogEnabled,
                        onChanged: (v) => setDialogState(() => watchdogEnabled = v),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );

    if (saved != true || !mounted) return;
    await OtaSupervisorService.instance.updateConfig({
      'manifestUrl': manifestController.text.trim(),
      'mirrorPrefix': mirrorController.text.trim(),
      'autoAppUpdateEnabled': autoAppUpdate,
      'autoSystemDownloadEnabled': autoSystemDownload,
      'watchdogEnabled': watchdogEnabled,
    });
    await OtaSupervisorService.instance.requestStatus();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('OTA 配置已同步到 Supervisor')),
      );
    }
  }

  Future<void> _confirmSystemOtaInstall(Map<String, dynamic> sysOta) async {
    final ok = await _confirmPin();
    if (!ok || !mounted) return;

    final targetVer = (sysOta['stagedRomVersion'] ?? '-').toString();
    final notes = (sysOta['releaseNotes'] ?? '').toString();
    final isCharging = sysOta['isCharging'] == true;
    final batteryPct = sysOta['batteryPercent'] ?? -1;

    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认安装系统更新（半自动 OTA）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('目标固件版本：$targetVer'),
            Text('当前电源状态：${isCharging ? "已接通电源" : "未接电源"}（电量：$batteryPct%）'),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('更新说明：\n$notes'),
            ],
            const SizedBox(height: 12),
            const Text(
              '注意：设备将立即备份本地数据库并重启进入 Recovery 执行系统更新，请确认已停止收银且电源连接稳定。',
              style: TextStyle(color: Colors.red),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('暂不升级'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('确认重启升级'),
          ),
        ],
      ),
    );

    if (proceed != true || !mounted) return;
    final sent = await OtaSupervisorService.instance.confirmSystemOta();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(sent ? '已下发系统升级指令，准备重启进入 Recovery…' : '下发系统升级失败，请检查 Supervisor 状态'),
        ),
      );
    }
  }

  Widget _buildOtaSection() {
    return ValueListenableBuilder<bool>(
      valueListenable: OtaSupervisorService.instance.supervisorInstalledNotifier,
      builder: (context, installed, _) {
        return ValueListenableBuilder<Map<String, dynamic>?>(
          valueListenable: OtaSupervisorService.instance.statusNotifier,
          builder: (context, status, _) {
            final sysOta = (status?['systemOta'] is Map)
                ? Map<String, dynamic>.from(status!['systemOta'] as Map)
                : <String, dynamic>{};
            final sysState = (sysOta['state'] ?? 'idle').toString();
            final appState = (status?['appOtaState'] ?? 'idle').toString();
            final appDetail = (status?['appOtaDetail'] ?? '').toString();
            final hasSilent = status?['hasSilentInstallPrivilege'] == true;
            final hasRecovery = status?['hasRecoveryPrivilege'] == true;
            final supVer = status != null
                ? '${status['supervisorVersionName'] ?? '-'} (${status['supervisorVersionCode'] ?? '-'})'
                : '-';
            final kioskVer = status != null
                ? '${status['kioskVersionName'] ?? '-'} (${status['kioskVersionCode'] ?? '-'})'
                : '-';
            final lastError = status?['lastError']?.toString();

            return Card(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: Icon(
                      installed ? Icons.system_update_alt : Icons.warning_amber_outlined,
                      color: installed ? Colors.blue : Colors.orange,
                    ),
                    title: const Text('OTA 升级与双端守护'),
                    subtitle: Text(
                      !installed
                          ? '未安装 SecGoSupervisor（请刷入含 priv-app 的定制固件或手动安装）'
                          : 'Kiosk: $kioskVer | Supervisor: $supVer\n'
                              '权限：静默安装=${hasSilent ? "已授权" : "未授权"}，系统Recovery=${hasRecovery ? "已授权" : "未授权"}\n'
                              '应用OTA：$appState${appDetail.isNotEmpty ? "（$appDetail）" : ""}'
                              '${lastError != null && lastError.isNotEmpty ? "\n最近错误：$lastError" : ""}',
                    ),
                  ),
                  if (installed) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () async {
                              final messenger = ScaffoldMessenger.of(context);
                              await OtaSupervisorService.instance.checkNow();
                              if (mounted) {
                                messenger.showSnackBar(
                                  const SnackBar(content: Text('已通知 Supervisor 检查更新')),
                                );
                              }
                            },
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text('立即检查'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _openOtaConfigDialog(status),
                            icon: const Icon(Icons.tune, size: 18),
                            label: const Text('OTA 配置'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () async {
                              await OtaSupervisorService.instance.wakeSupervisor();
                              await OtaSupervisorService.instance.requestStatus();
                            },
                            icon: const Icon(Icons.shield_outlined, size: 18),
                            label: const Text('唤醒守护'),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(
                        sysState == 'ready_for_install'
                            ? Icons.system_security_update_good
                            : Icons.memory_outlined,
                        color: sysState == 'ready_for_install' ? Colors.green : null,
                      ),
                      title: const Text('系统固件半自动 OTA'),
                      subtitle: Text(
                        '当前版本：${sysOta['currentRomVersion'] ?? '-'}\n'
                        '状态：$sysState'
                        '${sysState == 'downloading' ? " (${sysOta['downloadProgressPercent'] ?? 0}%)" : ""}'
                        '${(sysOta['stagedRomVersion'] ?? '').toString().isNotEmpty ? "\n待安装版本：${sysOta['stagedRomVersion']}" : ""}'
                        '${sysOta['lastError'] != null ? "\n错误：${sysOta['lastError']}" : ""}',
                      ),
                    ),
                    if (sysState == 'ready_for_install')
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => OtaSupervisorService.instance.cancelSystemOta(),
                              child: const Text('取消暂存包'),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton.icon(
                              onPressed: () => _confirmSystemOtaInstall(sysOta),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.green,
                                foregroundColor: Colors.white,
                              ),
                              icon: const Icon(Icons.restart_alt),
                              label: const Text('确认重启升级系统'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _editStoreProfileDialog() async {
    final nameCtrl = TextEditingController(text: _settingsService.getStoreName());
    final idCtrl = TextEditingController(text: _settingsService.getKioskId());
    final welcomeCtrl = TextEditingController(text: _settingsService.getWelcomeMessage());
    final bagPriceCtrl = TextEditingController(
      text: _settingsService.getBagPrice().toStringAsFixed(2),
    );
    final idleCtrl = TextEditingController(
      text: _settingsService.getIdleTimeoutMinutes().toString(),
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('门店与收银台信息'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '门店名称'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: idCtrl,
                  decoration: const InputDecoration(labelText: '终端编号（如 0001）'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: welcomeCtrl,
                  decoration: const InputDecoration(labelText: '屏保欢迎语'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: bagPriceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: '购物袋单价（元）'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: idleCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '屏保与购物车闲置清空时长（分钟）'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );

    if (ok != true || !mounted) return;
    await _settingsService.applyStoreConfig({
      'storeName': nameCtrl.text.trim(),
      'kioskId': idCtrl.text.trim(),
      'welcomeMessage': welcomeCtrl.text.trim(),
      'bagPrice': double.tryParse(bagPriceCtrl.text.trim()) ?? _settingsService.getBagPrice(),
      'idleTimeoutMinutes':
          int.tryParse(idleCtrl.text.trim()) ?? _settingsService.getIdleTimeoutMinutes(),
    });
    if (mounted) setState(() {});
  }

  Widget _buildStoreCheckoutSection() {
    final scanMode = _settingsService.getScanMode();
    final voiceEnabled = _settingsService.isVoiceEnabled();
    final bagEnabled = _settingsService.isBagEnabled();
    final bgServer = _settingsService.isBackgroundServerEnabled();

    return Card(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.storefront_outlined),
            title: const Text('门店与收银台设置'),
            subtitle: Text(
              '${_settingsService.getStoreName()} · 编号 ${_settingsService.getKioskId()} · 屏保 ${_settingsService.getIdleTimeoutMinutes()} 分钟',
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _editStoreProfileDialog,
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('扫码输入方式', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: KioskScanMode.usbHid,
                      icon: Icon(Icons.barcode_reader),
                      label: Text('USB扫码枪'),
                    ),
                    ButtonSegment(
                      value: KioskScanMode.camera,
                      icon: Icon(Icons.camera_alt_outlined),
                      label: Text('摄像头'),
                    ),
                    ButtonSegment(
                      value: KioskScanMode.manualOnly,
                      icon: Icon(Icons.touch_app_outlined),
                      label: Text('仅触屏'),
                    ),
                  ],
                  selected: {scanMode},
                  onSelectionChanged: (v) async {
                    await _settingsService.setScanMode(v.first);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: voiceEnabled,
            title: const Text('扫码提示音与语音播报'),
            subtitle: const Text('扫码“滴”声、结算金额与收款成功播报'),
            onChanged: (v) async {
              await _settingsService.setVoiceEnabled(v);
              if (mounted) setState(() {});
            },
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: bagEnabled,
            title: const Text('显示购物袋一键加购'),
            subtitle: Text('当前单价 ¥${_settingsService.getBagPrice().toStringAsFixed(2)}'),
            onChanged: (v) async {
              await _settingsService.setBagEnabled(v);
              if (mounted) setState(() {});
            },
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: bgServer,
            title: const Text('后台常驻同步服务'),
            subtitle: const Text('退出设置页后仍保持局域网发现与 Manager 连接'),
            onChanged: (v) async {
              await _settingsService.setBackgroundServerEnabled(v);
              if (v) {
                await _startServer(silent: true);
              }
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
    );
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

  Future<void> _startServer({bool silent = false}) async {
    final l10n = AppLocalizations.of(context)!;
    if (_isLoading) return;
    if (_pinController.text.length < 4) {
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.pinLength)),
        );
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.serverNoIp)),
        );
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
                            child: QrImageView(
                              data: _qrData!,
                              size: 250,
                            ),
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
                              _buildStoreCheckoutSection(),
                              const SizedBox(height: 16),
                              _buildLauncherSection(),
                              const SizedBox(height: 16),
                              _buildNetworkSection(),
                              const SizedBox(height: 16),
                              _buildOtaSection(),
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
                        const Icon(Icons.error_outline, size: 60, color: Colors.red),
                        const SizedBox(height: 20),
                        Text(
                          l10n.serverStartFailedTitle,
                          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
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
                              _buildStoreCheckoutSection(),
                              const SizedBox(height: 16),
                              _buildLauncherSection(),
                              const SizedBox(height: 16),
                              _buildNetworkSection(),
                              const SizedBox(height: 16),
                              _buildOtaSection(),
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
                        const Icon(Icons.check_circle, color: Colors.green, size: 96),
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
                          style: const TextStyle(color: Colors.white70, fontSize: 16),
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
