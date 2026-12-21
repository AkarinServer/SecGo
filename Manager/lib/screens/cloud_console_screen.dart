import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:lpinyin/lpinyin.dart';
import 'package:manager/models/order.dart';
import 'package:manager/models/product.dart';
import 'package:manager/services/cloud_api_client.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/csv_download_helper.dart';
import 'package:manager/services/product_csv_service.dart';
import 'package:manager/services/web_oidc_helper.dart';
import 'package:manager/theme/manager_theme.dart';
import 'package:manager/widgets/manager_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

enum _CloudProductSort { recent, name, priceAsc, priceDesc, lowStock }

enum _CloudOrderRange { today, week, month, all }

/// Unified Cloud Control Center for SecGo (Cloudflare Workers + Durable Objects).
///
/// Runs identically on Flutter Web (SkWasm on Cloudflare Workers Static Assets) and
/// Native apps (Android / iOS / macOS / Windows / Linux) with zero `dart:io` or `sqflite`.
class CloudConsoleScreen extends StatefulWidget {
  final bool isRootWebMode;
  final Future<bool> Function({
    required String baseUrl,
    required String storeId,
    required String deviceId,
    required String deviceToken,
  })? onProvisionLanKiosk;
  final String? connectedLanDeviceId;
  final String? connectedLanLabel;

  const CloudConsoleScreen({
    super.key,
    this.isRootWebMode = false,
    this.onProvisionLanKiosk,
    this.connectedLanDeviceId,
    this.connectedLanLabel,
  });

  @override
  State<CloudConsoleScreen> createState() => _CloudConsoleScreenState();
}

class _CloudConsoleScreenState extends State<CloudConsoleScreen> {
  static const String _filterAll = '__ALL__';
  static const String _filterNoBarcode = '__NO_BARCODE__';
  static const String _filterLowStock = '__LOW_STOCK__';

  final CloudAuthService _auth = CloudAuthService.instance;
  final CloudApiClient _api = CloudApiClient();

  int _tabIndex = 0;
  bool _loading = false;
  String? _error;

  // Live WebSocket state with exponential backoff reconnect
  WebSocketChannel? _wsChannel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _wsPingTimer;
  Timer? _wsReconnectTimer;
  int _wsReconnectAttempts = 0;
  bool _wsConnected = false;
  bool _wsConnecting = false;

  // Store Data
  List<CloudDeviceInfo> _devices = [];
  String? _selectedDeviceId;
  List<CloudCommandInfo> _commands = [];

  // Products tab state
  List<Product> _products = [];
  String _productSearch = '';
  String _productFilter = _filterAll;
  _CloudProductSort _productSort = _CloudProductSort.recent;

  // Orders tab state
  List<Order> _orders = [];
  CloudOrderSummary _orderSummary = const CloudOrderSummary(
    paidCount: 0,
    totalRevenue: 0,
    alipayRevenue: 0,
    wechatRevenue: 0,
    manualRevenue: 0,
  );
  _CloudOrderRange _orderRange = _CloudOrderRange.today;
  String _orderDeviceFilter = _filterAll;
  String _orderStatusFilter = 'paid';

  // Device Config tab state (persistent controllers — never wiped by WS heartbeats!)
  Map<String, dynamic> _deviceConfig = {};
  int _deviceConfigRev = 0;
  bool _cfgDirty = false;
  final TextEditingController _cfgStoreNameCtrl = TextEditingController();
  final TextEditingController _cfgKioskIdCtrl = TextEditingController();
  final TextEditingController _cfgWelcomeCtrl = TextEditingController();
  final TextEditingController _cfgBagPriceCtrl = TextEditingController(text: '0.50');
  final TextEditingController _cfgIdleMinutesCtrl = TextEditingController(text: '5');
  String _cfgThemeMode = 'light';
  bool _cfgStandbyDim = true;
  String _cfgScanMode = 'usb_hid';
  bool _cfgVoiceEnabled = true;
  bool _cfgBagEnabled = true;
  bool _cfgBackgroundServer = true;

  // Device QRs
  List<Map<String, dynamic>> _deviceQrs = [];
  final Map<String, Uint8List> _qrImageCache = {};

  // Backups & PITR
  List<CloudBackupInfo> _backups = [];
  List<CloudPitrBookmarkInfo> _pitrBookmarks = [];
  String? _lastUndoBookmark;

  bool _signingIn = false;

  @override
  void initState() {
    super.initState();
    _auth.addListener(_onAuthChanged);
    if (_auth.isSignedIn) {
      unawaited(_connectWebSocket());
      unawaited(_refreshAll());
    }
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthChanged);
    _disconnectWebSocket(allowReconnect: false);
    _cfgStoreNameCtrl.dispose();
    _cfgKioskIdCtrl.dispose();
    _cfgWelcomeCtrl.dispose();
    _cfgBagPriceCtrl.dispose();
    _cfgIdleMinutesCtrl.dispose();
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (_auth.isSignedIn) {
      _wsReconnectAttempts = 0;
      unawaited(_connectWebSocket());
      unawaited(_refreshAll());
    } else {
      _disconnectWebSocket(allowReconnect: false);
      setState(() {
        _devices = [];
        _selectedDeviceId = null;
        _commands = [];
        _products = [];
        _orders = [];
        _deviceConfig = {};
        _deviceQrs = [];
        _backups = [];
        _pitrBookmarks = [];
        _cfgDirty = false;
      });
    }
  }

  // ==================== Real-time WebSocket (Single-Use Ticket + Auto-Reconnect) ====================

  Future<void> _connectWebSocket() async {
    _disconnectWebSocket(allowReconnect: false);
    if (!_auth.isSignedIn || _wsConnecting) return;
    _wsConnecting = true;
    try {
      final channel = await _api.connectStoreWebSocket();
      if (!mounted || !_auth.isSignedIn) {
        try {
          await channel.sink.close();
        } catch (_) {}
        return;
      }
      _wsChannel = channel;
      _wsReconnectAttempts = 0;
      setState(() => _wsConnected = true);

      _wsSub = channel.stream.listen(
        (raw) {
          if (raw is! String || raw == 'pong') return;
          try {
            final msg = jsonDecode(raw);
            if (msg is! Map) return;
            final type = msg['type']?.toString();
            switch (type) {
              case 'device_heartbeat':
                unawaited(_refreshDevicesOnly());
                break;
              case 'command_update':
                unawaited(_refreshCommandsOnly());
                break;
              case 'products_updated':
                unawaited(_refreshProductsOnly());
                break;
              case 'orders_updated':
                unawaited(_refreshOrdersOnly());
                break;
              case 'config_updated':
                unawaited(_refreshDeviceConfigOnly(preserveDirty: true));
                break;
              case 'qr_updated':
                unawaited(_refreshDeviceQrsOnly());
                break;
            }
          } catch (_) {}
        },
        onError: (_) => _handleWsClosed(),
        onDone: _handleWsClosed,
      );

      _wsPingTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        try {
          _wsChannel?.sink.add('ping');
        } catch (_) {}
      });
    } catch (_) {
      _handleWsClosed();
    } finally {
      _wsConnecting = false;
    }
  }

  void _handleWsClosed() {
    _wsPingTimer?.cancel();
    _wsPingTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    _wsChannel = null;
    if (mounted && _wsConnected) {
      setState(() => _wsConnected = false);
    }
    if (!mounted || !_auth.isSignedIn) return;
    _wsReconnectTimer?.cancel();
    final delaySec = min(30, 2 * pow(2, min(_wsReconnectAttempts, 4)).toInt());
    _wsReconnectAttempts++;
    _wsReconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (mounted && _auth.isSignedIn && !_wsConnected) {
        unawaited(_connectWebSocket());
      }
    });
  }

  void _disconnectWebSocket({bool allowReconnect = false}) {
    if (!allowReconnect) {
      _wsReconnectTimer?.cancel();
      _wsReconnectTimer = null;
    }
    _wsPingTimer?.cancel();
    _wsPingTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    try {
      _wsChannel?.sink.close();
    } catch (_) {}
    _wsChannel = null;
    _wsConnected = false;
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<bool> _confirmAction({
    required String title,
    required String message,
    String confirmLabel = '确认',
    bool destructive = false,
  }) async {
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(backgroundColor: Colors.red)
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return res == true;
  }

  // ==================== Targeted Data Loaders ====================

  int _orderRangeSinceMs() {
    final now = DateTime.now();
    return switch (_orderRange) {
      _CloudOrderRange.today => DateTime(now.year, now.month, now.day).millisecondsSinceEpoch,
      _CloudOrderRange.week => now.subtract(const Duration(days: 7)).millisecondsSinceEpoch,
      _CloudOrderRange.month => DateTime(now.year, now.month, 1).millisecondsSinceEpoch,
      _CloudOrderRange.all => 0,
    };
  }

  String? _effectiveOrderStatusQuery() {
    return switch (_orderStatusFilter) {
      'all' => null,
      'paid' => 'paid',
      'paid_alipay' => OrderStatus.paidAlipay,
      'paid_wechat' => OrderStatus.paidWechat,
      'paid_manual' => OrderStatus.paidManual,
      'unpaid' => null,
      _ => null,
    };
  }

  Future<void> _refreshDevicesOnly() async {
    if (!_auth.isSignedIn) return;
    try {
      final devices = await _api.listDevices();
      if (!mounted) return;
      String? selected = _selectedDeviceId;
      final selectionChanged = selected == null || !devices.any((d) => d.deviceId == selected);
      if (selectionChanged) {
        selected = devices.isNotEmpty ? devices.first.deviceId : null;
      }
      setState(() {
        _devices = devices;
        _selectedDeviceId = selected;
      });
      if (selectionChanged && selected != null) {
        await _loadSelectedDeviceDetails(selected, forceHydrateConfig: true);
      }
    } catch (_) {}
  }

  Future<void> _refreshCommandsOnly() async {
    final devId = _selectedDeviceId;
    if (!_auth.isSignedIn || devId == null) return;
    try {
      final cmds = await _api.listCommands(devId, limit: 30);
      if (mounted && _selectedDeviceId == devId) {
        setState(() => _commands = cmds);
      }
    } catch (_) {}
  }

  Future<void> _refreshProductsOnly() async {
    if (!_auth.isSignedIn) return;
    try {
      final products = await _api.listProducts(includeDeleted: false);
      if (mounted) setState(() => _products = products);
    } catch (_) {}
  }

  Future<void> _refreshOrdersOnly() async {
    if (!_auth.isSignedIn) return;
    try {
      final res = await _api.queryOrders(
        deviceId: _orderDeviceFilter == _filterAll ? null : _orderDeviceFilter,
        sinceMs: _orderRangeSinceMs(),
        status: _effectiveOrderStatusQuery(),
        limit: 200,
      );
      if (mounted) {
        setState(() {
          _orders = res.orders;
          _orderSummary = res.summary;
        });
      }
    } catch (_) {}
  }

  Future<void> _refreshDeviceConfigOnly({bool preserveDirty = false}) async {
    final devId = _selectedDeviceId;
    if (!_auth.isSignedIn || devId == null) return;
    try {
      final cfgRes = await _api.getDeviceConfig(devId);
      if (!mounted || _selectedDeviceId != devId) return;
      setState(() {
        _deviceConfig = cfgRes.config;
        _deviceConfigRev = cfgRes.rev;
      });
      if (!preserveDirty || !_cfgDirty) {
        _hydrateConfigForm(cfgRes.config);
      }
    } catch (_) {}
  }

  Future<void> _refreshDeviceQrsOnly() async {
    final devId = _selectedDeviceId;
    if (!_auth.isSignedIn || devId == null) return;
    try {
      final qrRes = await _api.listDeviceQrs(devId);
      for (final item in qrRes.items) {
        final prov = item['provider']?.toString() ?? '';
        final key = '$devId:$prov:${item['sha256']}';
        if (prov.isNotEmpty && !_qrImageCache.containsKey(key)) {
          final bytes = await _api.fetchQrImageBytes(devId, prov);
          if (bytes != null && bytes.isNotEmpty) {
            _qrImageCache[key] = bytes;
          }
        }
      }
      if (mounted && _selectedDeviceId == devId) {
        setState(() => _deviceQrs = qrRes.items);
      }
    } catch (_) {}
  }

  Future<void> _refreshBackupsAndPitrOnly() async {
    if (!_auth.isSignedIn) return;
    try {
      final results = await Future.wait([
        _api.listBackups(),
        _api.listPitrBookmarks(),
      ]);
      if (!mounted) return;
      setState(() {
        _backups = results[0] as List<CloudBackupInfo>;
        _pitrBookmarks = results[1] as List<CloudPitrBookmarkInfo>;
      });
    } catch (_) {}
  }

  void _hydrateConfigForm(Map<String, dynamic> cfg) {
    _cfgStoreNameCtrl.text = cfg['storeName']?.toString() ?? '';
    _cfgKioskIdCtrl.text = cfg['kioskId']?.toString() ?? '';
    _cfgWelcomeCtrl.text = cfg['welcomeMessage']?.toString() ?? '';
    final bagPrice = (cfg['bagPrice'] as num?)?.toDouble() ?? 0.5;
    _cfgBagPriceCtrl.text = bagPrice.toStringAsFixed(2);
    final idleMin = (cfg['idleTimeoutMinutes'] as num?)?.toInt() ?? 5;
    _cfgIdleMinutesCtrl.text = '$idleMin';

    final theme = cfg['themeMode']?.toString() ?? 'light';
    final scan = cfg['scanMode']?.toString() ?? 'usb_hid';
    setState(() {
      _cfgThemeMode = (theme == 'dark' || theme == 'system') ? theme : 'light';
      _cfgStandbyDim = cfg['standbyDimEnabled'] != false;
      _cfgScanMode = (scan == 'camera' || scan == 'manual_only') ? scan : 'usb_hid';
      _cfgVoiceEnabled = cfg['voiceEnabled'] != false;
      _cfgBagEnabled = cfg['bagEnabled'] != false;
      _cfgBackgroundServer = cfg['backgroundServerEnabled'] != false;
      _cfgDirty = false;
    });
  }

  Future<void> _loadSelectedDeviceDetails(
    String deviceId, {
    bool forceHydrateConfig = false,
  }) async {
    final devDetails = await Future.wait([
      _api.listCommands(deviceId, limit: 30),
      _api.getDeviceConfig(deviceId),
      _api.listDeviceQrs(deviceId),
    ]);
    final commands = devDetails[0] as List<CloudCommandInfo>;
    final cfgRes = devDetails[1] as ({Map<String, dynamic> config, int rev});
    final qrRes = devDetails[2] as ({int rev, List<Map<String, dynamic>> items});

    for (final item in qrRes.items) {
      final prov = item['provider']?.toString() ?? '';
      final key = '$deviceId:$prov:${item['sha256']}';
      if (prov.isNotEmpty && !_qrImageCache.containsKey(key)) {
        final bytes = await _api.fetchQrImageBytes(deviceId, prov);
        if (bytes != null && bytes.isNotEmpty) {
          _qrImageCache[key] = bytes;
        }
      }
    }

    if (!mounted || _selectedDeviceId != deviceId) return;
    setState(() {
      _commands = commands;
      _deviceConfig = cfgRes.config;
      _deviceConfigRev = cfgRes.rev;
      _deviceQrs = qrRes.items;
    });
    if (forceHydrateConfig || !_cfgDirty) {
      _hydrateConfigForm(cfgRes.config);
    }
  }

  Future<void> _refreshAll({bool silent = false}) async {
    if (!_auth.isSignedIn) return;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait([
        _api.listDevices(),
        _api.listProducts(includeDeleted: false),
        _api.queryOrders(
          deviceId: _orderDeviceFilter == _filterAll ? null : _orderDeviceFilter,
          sinceMs: _orderRangeSinceMs(),
          status: _effectiveOrderStatusQuery(),
          limit: 200,
        ),
        _api.listBackups(),
        _api.listPitrBookmarks(),
      ]);

      final devices = results[0] as List<CloudDeviceInfo>;
      final products = results[1] as List<Product>;
      final orderRes = results[2] as ({List<Order> orders, CloudOrderSummary summary});
      final backups = results[3] as List<CloudBackupInfo>;
      final bookmarks = results[4] as List<CloudPitrBookmarkInfo>;

      String? selected = _selectedDeviceId;
      final selectionChanged = selected == null || !devices.any((d) => d.deviceId == selected);
      if (selectionChanged) {
        selected = devices.isNotEmpty ? devices.first.deviceId : null;
      }

      if (!mounted) return;
      setState(() {
        _devices = devices;
        _selectedDeviceId = selected;
        _products = products;
        _orders = orderRes.orders;
        _orderSummary = orderRes.summary;
        _backups = backups;
        _pitrBookmarks = bookmarks;
        _loading = false;
      });

      if (selected != null) {
        await _loadSelectedDeviceDetails(
          selected,
          forceHydrateConfig: !silent || selectionChanged,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  // ==================== Sign-In Actions ====================

  Future<void> _signInWithProvider(String provider) async {
    final baseUrl = _auth.baseUrl.isNotEmpty ? _auth.baseUrl : CloudAuthService.builtInBaseUrl;
    final storeId = _auth.storeId.isNotEmpty ? _auth.storeId : 'default';
    final clientId = provider == 'google'
        ? _auth.oidcConfig.googleClientId
        : _auth.oidcConfig.microsoftClientId;
    final tenantId = _auth.oidcConfig.microsoftTenantId;

    if (!supportsWebOidcPopup) {
      _toast('当前平台暂不支持自动 OIDC 登录，请访问 $baseUrl');
      return;
    }

    setState(() => _signingIn = true);
    try {
      final idToken = await launchWebOidcPopup(
        provider: provider,
        clientId: clientId,
        tenantId: tenantId,
        baseUrl: baseUrl,
      );
      if (idToken == null || idToken.isEmpty) {
        _toast('登录已取消');
        return;
      }
      final res = await _auth.signInWithOidcToken(
        baseUrl: baseUrl,
        storeId: storeId,
        provider: provider,
        idToken: idToken,
        label: widget.isRootWebMode ? 'SecGo Web Console' : 'SecGo Manager App',
      );
      if (!res.ok) {
        _toast('登录失败：${res.error}');
      }
    } catch (e) {
      _toast('登录出错：$e');
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  // ==================== Device & Remote Command Actions ====================

  Future<void> _showPairDeviceDialog() async {
    final idCtrl = TextEditingController(text: widget.connectedLanDeviceId ?? '');
    final labelCtrl = TextEditingController(text: widget.connectedLanLabel ?? '收银终端-1');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('手动配对终端（通常开机已自动入网）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '提示：新版 Kiosk/Supervisor 开机即自动零配置接入云端；仅在需要手动换发 Token 时使用此功能。',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: idCtrl,
              decoration: const InputDecoration(
                labelText: '设备 ID (deviceId)',
                hintText: '例如 Kiosk 本机 UUID',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: labelCtrl,
              decoration: const InputDecoration(
                labelText: '终端名称',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('生成设备 Token')),
        ],
      ),
    );
    final devId = idCtrl.text.trim();
    final label = labelCtrl.text.trim();
    idCtrl.dispose();
    labelCtrl.dispose();
    if (confirmed != true) return;
    if (devId.isEmpty) {
      _toast('deviceId 不能为空');
      return;
    }

    try {
      final paired = await _api.pairDevice(deviceId: devId, label: label);
      var autoProvisioned = false;
      if (widget.onProvisionLanKiosk != null &&
          widget.connectedLanDeviceId != null &&
          widget.connectedLanDeviceId == devId) {
        autoProvisioned = await widget.onProvisionLanKiosk!(
          baseUrl: _auth.baseUrl,
          storeId: paired.storeId,
          deviceId: paired.deviceId,
          deviceToken: paired.deviceToken,
        );
      }
      await _refreshDevicesOnly();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(autoProvisioned ? '配对并自动下发成功' : '设备 Token 已生成（仅展示一次）'),
          content: SelectableText(
            'Store ID: ${paired.storeId}\n'
            'Device ID: ${paired.deviceId}\n'
            'Device Token:\n${paired.deviceToken}',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: paired.deviceToken));
                _toast('Token 已复制');
              },
              child: const Text('复制 Token'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('完成')),
          ],
        ),
      );
    } catch (e) {
      _toast('配对失败：$e');
    }
  }

  Future<void> _sendRemoteCommand(
    String type, {
    String? targetDeviceId,
    Map<String, dynamic> payload = const {},
    bool forceImmediate = false,
    String? confirmMessage,
    bool destructive = false,
  }) async {
    final deviceId = targetDeviceId ?? _selectedDeviceId;
    if (deviceId == null) return;
    if (confirmMessage != null) {
      final ok = await _confirmAction(
        title: '确认远程操作',
        message: confirmMessage,
        confirmLabel: '确认执行',
        destructive: destructive,
      );
      if (!ok) return;
    }

    try {
      final res = await _api.enqueueCommand(
        deviceId: deviceId,
        type: type,
        payload: payload,
        forceImmediate: forceImmediate,
      );
      _toast(
        res.pushedRealtime
            ? '指令 [$type] 已通过 WebSocket 实时送达 $deviceId'
            : '指令 [$type] 已入队，终端下次心跳时自动执行',
      );
      await _refreshCommandsOnly();
    } catch (e) {
      _toast('发送指令失败：$e');
    }
  }

  Future<void> _showUpdatePinDialog(CloudDeviceInfo device) async {
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? err;
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text('远程修改管理 PIN · ${device.label.isEmpty ? device.deviceId : device.label}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '修改后立即生效（同时更新本机管理密码和局域网 HTTP 校验密码）。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 8,
                decoration: const InputDecoration(
                  labelText: '新 PIN（4-8 位数字）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: confirmCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 8,
                decoration: InputDecoration(
                  labelText: '再次输入新 PIN',
                  border: const OutlineInputBorder(),
                  errorText: err,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final p1 = pinCtrl.text.trim();
                final p2 = confirmCtrl.text.trim();
                if (!RegExp(r'^\d{4,8}$').hasMatch(p1)) {
                  setModalState(() => err = 'PIN 须为 4-8 位纯数字');
                  return;
                }
                if (p1 != p2) {
                  setModalState(() => err = '两次输入的 PIN 不一致');
                  return;
                }
                Navigator.pop(ctx, p1);
              },
              child: const Text('下发新 PIN'),
            ),
          ],
        ),
      ),
    );
    pinCtrl.dispose();
    confirmCtrl.dispose();
    if (submitted == null) return;
    await _sendRemoteCommand(
      'update_pin',
      targetDeviceId: device.deviceId,
      payload: {'newPin': submitted},
    );
  }

  Future<void> _showOtaConfigDialog(CloudDeviceInfo device) async {
    final extra = device.telemetry['extra'] is Map
        ? Map<String, dynamic>.from(device.telemetry['extra'] as Map)
        : const <String, dynamic>{};
    final manifestCtrl = TextEditingController(
      text: extra['manifestUrl']?.toString() ?? '',
    );
    final mirrorCtrl = TextEditingController(
      text: extra['mirrorPrefix']?.toString() ?? '',
    );
    var autoAppUpdate = extra['autoAppUpdateEnabled'] != false;
    var autoSystemDownload = extra['autoSystemDownloadEnabled'] == true;
    var watchdogEnabled = extra['watchdogEnabled'] != false;
    var nightlyBackup = extra['nightlyBackupEnabled'] != false;
    var nightlyReboot = extra['nightlyRebootEnabled'] != false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: const Text('远程修改 Supervisor OTA 与运维策略'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: manifestCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Manifest URL（留空保持当前值）',
                      hintText: 'https://github.com/.../manifest.json',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: mirrorCtrl,
                    decoration: const InputDecoration(
                      labelText: '镜像加速前缀（可选）',
                      hintText: '例如 https://ghfast.top/',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('自动静默更新 App（Kiosk / Supervisor）'),
                    value: autoAppUpdate,
                    onChanged: (v) => setModalState(() => autoAppUpdate = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('自动后台下载系统 ROM OTA'),
                    value: autoSystemDownload,
                    onChanged: (v) => setModalState(() => autoSystemDownload = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用 Kiosk 前台看门狗'),
                    value: watchdogEnabled,
                    onChanged: (v) => setModalState(() => watchdogEnabled = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('凌晨自动备份 SQLite'),
                    value: nightlyBackup,
                    onChanged: (v) => setModalState(() => nightlyBackup = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('凌晨空闲自动安全重启'),
                    value: nightlyReboot,
                    onChanged: (v) => setModalState(() => nightlyReboot = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('下发策略')),
          ],
        ),
      ),
    );

    final manifest = manifestCtrl.text.trim();
    final mirror = mirrorCtrl.text.trim();
    manifestCtrl.dispose();
    mirrorCtrl.dispose();
    if (saved != true) return;

    final payload = <String, dynamic>{
      if (manifest.isNotEmpty) 'manifestUrl': manifest,
      'mirrorPrefix': mirror,
      'autoAppUpdateEnabled': autoAppUpdate,
      'autoSystemDownloadEnabled': autoSystemDownload,
      'watchdogEnabled': watchdogEnabled,
      'nightlyBackupEnabled': nightlyBackup,
      'nightlyRebootEnabled': nightlyReboot,
    };
    await _sendRemoteCommand(
      'update_ota_config',
      targetDeviceId: device.deviceId,
      payload: payload,
    );
  }

  // ==================== Product Actions (Full Parity + Bug Fixes) ====================

  Future<void> _showProductEditor({Product? existing}) async {
    var noBarcodeMode = existing != null && existing.barcode.startsWith('NB-');
    final barcodeCtrl = TextEditingController(text: existing?.barcode ?? '');
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final priceCtrl = TextEditingController(
      text: existing != null ? existing.price.toStringAsFixed(2) : '',
    );
    final costCtrl = TextEditingController(
      text: existing?.costPrice != null ? existing!.costPrice!.toStringAsFixed(2) : '',
    );
    final stockCtrl = TextEditingController(
      text: existing?.stock != null ? '${existing!.stock}' : '',
    );
    final brandCtrl = TextEditingController(text: existing?.brand ?? '');
    final sizeCtrl = TextEditingController(text: existing?.size ?? '');
    final typeCtrl = TextEditingController(text: existing?.type ?? '');
    var lookingUp = false;
    String? formError;

    final categories = <String>{
      for (final p in _products)
        if (p.type != null && p.type!.trim().isNotEmpty) p.type!.trim(),
    }.toList()
      ..sort();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '新增云端商品' : '编辑云端商品'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (existing == null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('无条码商品（自动生成 NB- 编码）'),
                      value: noBarcodeMode,
                      onChanged: (v) {
                        setDialogState(() {
                          noBarcodeMode = v;
                          if (v) {
                            barcodeCtrl.text = 'NB-${DateTime.now().millisecondsSinceEpoch}';
                          } else {
                            barcodeCtrl.clear();
                          }
                        });
                      },
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: barcodeCtrl,
                          enabled: existing == null && !noBarcodeMode,
                          decoration: const InputDecoration(
                            labelText: '条码 / 编码',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      if (existing == null && !noBarcodeMode)
                        IconButton(
                          tooltip: '通过云端阿里云代理查询条码',
                          icon: lookingUp
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.search),
                          onPressed: lookingUp
                              ? null
                              : () async {
                                  final code = barcodeCtrl.text.trim();
                                  if (code.isEmpty) return;
                                  setDialogState(() => lookingUp = true);
                                  final hit = await _api.lookupBarcode(code);
                                  setDialogState(() => lookingUp = false);
                                  if (hit != null) {
                                    nameCtrl.text = hit.name;
                                    if (hit.price > 0) {
                                      priceCtrl.text = hit.price.toStringAsFixed(2);
                                    }
                                    brandCtrl.text = hit.brand ?? '';
                                    sizeCtrl.text = hit.size ?? '';
                                    typeCtrl.text = hit.type ?? '';
                                  } else {
                                    _toast('云端未查到该条码信息，请手动填写');
                                  }
                                },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: '商品名称 *',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(
                            labelText: '售价 (元) *',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: costCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(
                            labelText: '进价 (元，算毛利)',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: stockCtrl,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          decoration: const InputDecoration(
                            labelText: '库存（留空=不追踪）',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: typeCtrl,
                          decoration: const InputDecoration(
                            labelText: '分类（如饮料/零食）',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (categories.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: categories
                          .map((c) => ActionChip(
                                label: Text(c, style: const TextStyle(fontSize: 11)),
                                onPressed: () => setDialogState(() => typeCtrl.text = c),
                              ))
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: brandCtrl,
                          decoration: const InputDecoration(
                            labelText: '品牌',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: sizeCtrl,
                          decoration: const InputDecoration(
                            labelText: '规格（如 500ml）',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (formError != null) ...[
                    const SizedBox(height: 8),
                    Text(formError!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final code = barcodeCtrl.text.trim();
                final name = nameCtrl.text.trim();
                final price = double.tryParse(priceCtrl.text.trim());
                final costRaw = costCtrl.text.trim();
                final cost = costRaw.isEmpty ? null : double.tryParse(costRaw);
                final stockRaw = stockCtrl.text.trim();
                final stock = stockRaw.isEmpty ? null : int.tryParse(stockRaw);
                if (code.isEmpty || name.isEmpty) {
                  setDialogState(() => formError = '条码和商品名称不能为空');
                  return;
                }
                if (price == null || !price.isFinite || price < 0) {
                  setDialogState(() => formError = '请输入合法的非负售价');
                  return;
                }
                if (costRaw.isNotEmpty && (cost == null || !cost.isFinite || cost < 0)) {
                  setDialogState(() => formError = '进价格式无效');
                  return;
                }
                if (stockRaw.isNotEmpty && (stock == null || stock < 0)) {
                  setDialogState(() => formError = '库存必须为非负整数');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('保存并广播'),
            ),
          ],
        ),
      ),
    );

    final barcode = barcodeCtrl.text.trim();
    final name = nameCtrl.text.trim();
    final price = double.tryParse(priceCtrl.text.trim());
    final costPrice = costCtrl.text.trim().isEmpty
        ? null
        : double.tryParse(costCtrl.text.trim());
    final stock = stockCtrl.text.trim().isEmpty
        ? null
        : int.tryParse(stockCtrl.text.trim());
    final brand = brandCtrl.text.trim();
    final size = sizeCtrl.text.trim();
    final type = typeCtrl.text.trim();

    barcodeCtrl.dispose();
    nameCtrl.dispose();
    priceCtrl.dispose();
    costCtrl.dispose();
    stockCtrl.dispose();
    brandCtrl.dispose();
    sizeCtrl.dispose();
    typeCtrl.dispose();

    if (saved != true || price == null) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final stockChanged = existing == null || existing.stock != stock;
    final pinyin = PinyinHelper.getPinyin(
      name,
      separator: ' ',
      format: PinyinFormat.WITHOUT_TONE,
    ).toLowerCase();
    final initials = PinyinHelper.getShortPinyin(name).toLowerCase();

    final product = Product(
      barcode: barcode,
      name: name,
      price: double.parse(price.toStringAsFixed(2)),
      costPrice: costPrice != null ? double.parse(costPrice.toStringAsFixed(2)) : null,
      lastUpdated: now,
      metaUpdatedAt: now,
      stockUpdatedAt: stockChanged ? now : existing.stockUpdatedAt,
      brand: brand.isEmpty ? null : brand,
      size: size.isEmpty ? null : size,
      type: type.isEmpty ? null : type,
      pinyin: pinyin.isNotEmpty ? pinyin : existing?.pinyin,
      initials: initials.isNotEmpty ? initials : existing?.initials,
      stock: stock,
      deleted: false,
    );

    try {
      await _api.syncProducts([product]);
      _toast('商品已保存并推送到门店终端');
      await _refreshProductsOnly();
    } catch (e) {
      _toast('保存失败：$e');
    }
  }

  Future<void> _exportProductsCsv(List<Product> target) async {
    if (target.isEmpty) {
      _toast('当前没有可导出的商品');
      return;
    }
    final csv = ProductCsvService.exportProductsToCsv(target);
    final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final fileName = 'secgo_products_$ts.csv';
    final downloaded = await triggerWebCsvDownload(fileName, csv);
    if (downloaded) {
      _toast('已导出 ${target.length} 件商品 ($fileName)');
      return;
    }
    await Clipboard.setData(ClipboardData(text: csv));
    _toast('已复制 ${target.length} 件商品的 CSV 内容到剪贴板');
  }

  Future<void> _importProductsCsv() async {
    const typeGroup = XTypeGroup(
      label: 'CSV 商品表 (.csv)',
      extensions: ['csv', 'txt'],
    );
    final picked = await openFile(acceptedTypeGroups: [typeGroup]);
    if (picked == null || !mounted) return;

    String raw;
    try {
      final bytes = await picked.readAsBytes();
      raw = utf8.decode(bytes, allowMalformed: true);
    } catch (e) {
      _toast('读取 CSV 失败：$e');
      return;
    }

    final parsed = ProductCsvService.parseProductsFromCsv(raw);
    if (!mounted) return;
    if (parsed.products.isEmpty) {
      _toast(parsed.errors.isEmpty ? 'CSV 中未解析到有效商品' : parsed.errors.first);
      return;
    }

    final existingMap = {for (final p in _products) p.barcode: p};
    var newCount = 0;
    var updateCount = 0;
    final toSync = <Product>[];
    for (final prod in parsed.products) {
      final existing = existingMap[prod.barcode];
      if (existing != null) {
        updateCount++;
        final stockChanged = prod.stock != existing.stock;
        toSync.add(
          prod.copyWith(
            metaUpdatedAt: prod.lastUpdated,
            stockUpdatedAt: stockChanged ? prod.lastUpdated : existing.stockUpdatedAt,
            lastUpdated: prod.lastUpdated >= existing.stockUpdatedAt
                ? prod.lastUpdated
                : existing.stockUpdatedAt,
          ),
        );
      } else {
        newCount++;
        toSync.add(prod);
      }
    }

    final ok = await _confirmAction(
      title: '确认批量导入商品 CSV',
      message: '文件：${picked.name}\n'
          '有效商品：${toSync.length} 件（新增 $newCount 件，更新 $updateCount 件）'
          '${parsed.errors.isNotEmpty ? '\n\n跳过异常行（${parsed.errors.length} 条）：\n${parsed.errors.take(4).join('\n')}' : ''}',
      confirmLabel: '确认上传并广播',
    );
    if (!ok) return;

    try {
      await _api.syncProducts(toSync);
      _toast('已批量导入 ${toSync.length} 件商品并广播到门店终端');
      await _refreshProductsOnly();
    } catch (e) {
      _toast('批量导入失败：$e');
    }
  }

  Future<void> _exportOrdersCsv(List<Order> orders) async {
    if (orders.isEmpty) {
      _toast('当前筛选条件下没有订单');
      return;
    }
    final buf = StringBuffer('\uFEFF');
    buf.writeln('order_id,device_id,time,status,total_amount,item_count,items');
    final dtFmt = DateFormat('yyyy-MM-dd HH:mm:ss');
    for (final o in orders) {
      final itemsText = o.items
          .map((i) => '${i.name}x${i.quantity}(¥${i.price.toStringAsFixed(2)})')
          .join('; ')
          .replaceAll('"', '""');
      buf.writeln(
        '${o.id},${o.deviceId ?? ""},${dtFmt.format(DateTime.fromMillisecondsSinceEpoch(o.timestamp))},'
        '${o.status},${o.totalAmount.toStringAsFixed(2)},${o.items.fold<int>(0, (s, i) => s + i.quantity)},"$itemsText"',
      );
    }
    final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final fileName = 'secgo_orders_$ts.csv';
    final downloaded = await triggerWebCsvDownload(fileName, buf.toString());
    if (downloaded) {
      _toast('已导出 ${orders.length} 笔订单 ($fileName)');
    } else {
      await Clipboard.setData(ClipboardData(text: buf.toString()));
      _toast('已复制 ${orders.length} 笔订单的 CSV 到剪贴板');
    }
  }

  // ==================== Store Config & QR Actions ====================

  Future<void> _saveDeviceConfig(Map<String, dynamic> updated, {bool force = false}) async {
    final deviceId = _selectedDeviceId;
    if (deviceId == null) return;
    try {
      final res = await _api.updateDeviceConfig(
        deviceId: deviceId,
        config: updated,
        baseRev: _deviceConfigRev,
        force: force,
      );
      if (res.conflict) {
        if (!mounted) return;
        final overwrite = await _confirmAction(
          title: '配置版本冲突 (409)',
          message: '云端配置已更新到版本 r${res.rev}，是否强制覆盖？',
          confirmLabel: '强制覆盖',
          destructive: true,
        );
        if (overwrite) {
          await _saveDeviceConfig(updated, force: true);
        } else {
          await _refreshDeviceConfigOnly(preserveDirty: false);
        }
        return;
      }
      setState(() {
        _deviceConfig = res.config;
        _deviceConfigRev = res.rev;
      });
      _hydrateConfigForm(res.config);
      _toast('配置已更新 (r${res.rev}) 并通过 WebSocket 下发');
    } catch (e) {
      _toast('配置更新失败：$e');
    }
  }

  Future<void> _uploadQr(String provider) async {
    final deviceId = _selectedDeviceId;
    if (deviceId == null) return;
    const typeGroup = XTypeGroup(label: 'images', extensions: ['png', 'jpg', 'jpeg', 'webp']);
    final picked = await openFile(acceptedTypeGroups: [typeGroup]);
    if (picked == null) return;
    try {
      final bytes = await picked.readAsBytes();
      final lower = picked.name.toLowerCase();
      final contentType = lower.endsWith('.jpg') || lower.endsWith('.jpeg')
          ? 'image/jpeg'
          : (lower.endsWith('.webp') ? 'image/webp' : 'image/png');
      final rev = await _api.uploadQrImage(
        deviceId: deviceId,
        provider: provider,
        bytes: bytes,
        contentType: contentType,
      );
      _toast('收款码 [$provider] 已上传 (r$rev) 并通知终端拉取');
      await _refreshDeviceQrsOnly();
    } catch (e) {
      _toast('上传收款码失败：$e');
    }
  }

  Future<void> _showAddCustomQrDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新增自定义收款码渠道'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: '渠道标识（英文/数字）',
            hintText: '例如 unionpay / cloudpay / bank',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('选择图片上传')),
        ],
      ),
    );
    final provider = ctrl.text.trim().toLowerCase();
    ctrl.dispose();
    if (ok != true) return;
    if (!RegExp(r'^[a-z0-9_-]{1,32}$').hasMatch(provider)) {
      _toast('渠道标识仅支持 1-32 位小写字母、数字、下划线或短横线');
      return;
    }
    await _uploadQr(provider);
  }

  // ==================== Security Dialog (Allowlist + Active Sessions) ====================

  Future<void> _showSecurityDialog() async {
    final emailCtrl = TextEditingController();
    var selectedProvider = 'all';
    var activeSection = 0; // 0 = allowlist, 1 = sessions
    var loading = true;
    String? err;
    var canManage = false;
    var myRole = _auth.session?.role ?? 'admin';
    var bootstrapGoogle = <String>[];
    var bootstrapMicrosoft = <String>[];
    var dynamicEntries = <({String provider, String email, String addedBy, int addedAt})>[];
    var sessions = <CloudAdminSessionInfo>[];
    var currentDevice = _auth.session?.device ?? '';

    Future<void> reload(StateSetter setModalState) async {
      setModalState(() {
        loading = true;
        err = null;
      });
      try {
        final results = await Future.wait([
          _api.getAdminAllowlist(),
          _api.listSessions(),
        ]);
        final allow = results[0] as ({
          String role,
          bool canManage,
          List<String> bootstrapGoogle,
          List<String> bootstrapMicrosoft,
          List<({String provider, String email, String addedBy, int addedAt})> dynamicEntries,
        });
        final sess = results[1]
            as ({List<CloudAdminSessionInfo> sessions, String currentDevice});
        setModalState(() {
          myRole = allow.role;
          canManage = allow.canManage;
          bootstrapGoogle = allow.bootstrapGoogle;
          bootstrapMicrosoft = allow.bootstrapMicrosoft;
          dynamicEntries = allow.dynamicEntries;
          sessions = sess.sessions;
          currentDevice = sess.currentDevice;
          loading = false;
        });
      } catch (e) {
        setModalState(() {
          loading = false;
          err = e.toString();
        });
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        var initialized = false;
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            if (!initialized) {
              initialized = true;
              unawaited(reload(setModalState));
            }
            final bootstrapAll = <String>{...bootstrapGoogle, ...bootstrapMicrosoft}.toList()..sort();
            final dtFmt = DateFormat('MM-dd HH:mm');
            return AlertDialog(
              title: Row(
                children: [
                  const Text('安全与权限管理'),
                  const Spacer(),
                  Chip(
                    label: Text(
                      myRole == 'owner' ? 'Owner（最高权限）' : 'Admin',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 540,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SegmentedButton<int>(
                        segments: [
                          const ButtonSegment(
                            value: 0,
                            icon: Icon(Icons.verified_user_outlined, size: 18),
                            label: Text('管理员白名单'),
                          ),
                          ButtonSegment(
                            value: 1,
                            icon: const Icon(Icons.devices_other_outlined, size: 18),
                            label: Text('活跃会话 (${sessions.length})'),
                          ),
                        ],
                        selected: {activeSection},
                        onSelectionChanged: (s) =>
                            setModalState(() => activeSection = s.first),
                      ),
                      const SizedBox(height: 14),
                      if (err != null) ...[
                        Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                        const SizedBox(height: 8),
                      ],
                      if (loading)
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.all(20),
                            child: CircularProgressIndicator(),
                          ),
                        )
                      else if (activeSection == 0) ...[
                        if (!canManage)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              '当前账号为普通管理员（只读），仅部署保底 Owner 可修改登录白名单。',
                              style: TextStyle(fontSize: 12),
                            ),
                          )
                        else
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: emailCtrl,
                                  decoration: const InputDecoration(
                                    labelText: '新增允许登录的邮箱',
                                    hintText: 'user@example.com',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              DropdownButton<String>(
                                value: selectedProvider,
                                items: const [
                                  DropdownMenuItem(value: 'all', child: Text('全部')),
                                  DropdownMenuItem(value: 'google', child: Text('Google')),
                                  DropdownMenuItem(value: 'microsoft', child: Text('Microsoft')),
                                ],
                                onChanged: (v) {
                                  if (v != null) setModalState(() => selectedProvider = v);
                                },
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: () async {
                                  final email = emailCtrl.text.trim();
                                  if (email.isEmpty) return;
                                  try {
                                    await _api.addAdminAllowlistEmail(
                                      email: email,
                                      provider: selectedProvider,
                                    );
                                    emailCtrl.clear();
                                    await reload(setModalState);
                                  } catch (e) {
                                    setModalState(() => err = e.toString());
                                  }
                                },
                                child: const Text('添加'),
                              ),
                            ],
                          ),
                        const SizedBox(height: 14),
                        const Text('动态白名单（删除时将立刻踢出对应会话）',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 6),
                        if (dynamicEntries.isEmpty)
                          const Text('暂无动态添加的邮箱',
                              style: TextStyle(color: Colors.grey, fontSize: 12))
                        else
                          ...dynamicEntries.map((entry) => ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.person_outline, size: 20),
                                title: Text(entry.email),
                                subtitle: Text(
                                  entry.provider == 'all'
                                      ? 'Google + Microsoft'
                                      : entry.provider.toUpperCase(),
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: canManage
                                    ? IconButton(
                                        icon: const Icon(Icons.delete_outline,
                                            color: Colors.red, size: 20),
                                        onPressed: () async {
                                          final ok = await _confirmAction(
                                            title: '移除管理员',
                                            message:
                                                '确认移除 ${entry.email} (${entry.provider})？该账号已登录的所有会话将被立即吊销。',
                                            confirmLabel: '确认移除',
                                            destructive: true,
                                          );
                                          if (!ok) return;
                                          try {
                                            final kicked = await _api.removeAdminAllowlistEmail(
                                              email: entry.email,
                                              provider: entry.provider,
                                            );
                                            _toast(kicked > 0
                                                ? '已移除 ${entry.email} 并踢出 $kicked 个活跃会话'
                                                : '已移除 ${entry.email}');
                                            await reload(setModalState);
                                          } catch (e) {
                                            setModalState(() => err = e.toString());
                                          }
                                        },
                                      )
                                    : null,
                              )),
                        const Divider(height: 20),
                        const Text('系统保底 Owner（来自部署配置，不可删除）',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: bootstrapAll
                              .map((e) => Chip(
                                    avatar: const Icon(Icons.lock_outline, size: 14),
                                    label: Text(e, style: const TextStyle(fontSize: 12)),
                                  ))
                              .toList(),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                '可随时吊销异常或闲置设备的云端登录态。',
                                style: TextStyle(fontSize: 12, color: Colors.grey),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: sessions.length <= 1
                                  ? null
                                  : () async {
                                      final ok = await _confirmAction(
                                        title: '踢出其他全部设备',
                                        message: '将立即吊销除当前浏览器/设备外的所有登录会话，确认继续？',
                                        confirmLabel: '全部踢出',
                                        destructive: true,
                                      );
                                      if (!ok) return;
                                      try {
                                        final count = await _api.revokeOtherSessions();
                                        _toast('已踢出 $count 个其他设备会话');
                                        await reload(setModalState);
                                      } catch (e) {
                                        setModalState(() => err = e.toString());
                                      }
                                    },
                              icon: const Icon(Icons.logout, size: 16, color: Colors.red),
                              label: const Text('踢出其他全部',
                                  style: TextStyle(color: Colors.red)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ...sessions.map((s) {
                          final isCurrent = s.device == currentDevice;
                          final expText = s.expires > 0
                              ? dtFmt.format(DateTime.fromMillisecondsSinceEpoch(s.expires))
                              : '-';
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              isCurrent ? Icons.laptop_mac : Icons.devices_outlined,
                              color: isCurrent ? Colors.green : null,
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    s.label.isEmpty ? s.device : s.label,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isCurrent) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: Colors.green.withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text('当前设备',
                                        style: TextStyle(fontSize: 10, color: Colors.green)),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Text(
                              '${s.subject} · ${s.role} · 过期 $expText',
                              style: const TextStyle(fontSize: 11),
                            ),
                            trailing: isCurrent
                                ? null
                                : IconButton(
                                    tooltip: '踢出该设备',
                                    icon: const Icon(Icons.block, color: Colors.red, size: 18),
                                    onPressed: () async {
                                      final ok = await _confirmAction(
                                        title: '吊销登录会话',
                                        message: '确认立即踢出「${s.label} (${s.subject})」？',
                                        confirmLabel: '踢出',
                                        destructive: true,
                                      );
                                      if (!ok) return;
                                      try {
                                        await _api.revokeSession(s.device);
                                        await reload(setModalState);
                                      } catch (e) {
                                        setModalState(() => err = e.toString());
                                      }
                                    },
                                  ),
                          );
                        }),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
              ],
            );
          },
        );
      },
    );
    emailCtrl.dispose();
  }

  // ==================== Store Switcher (With Known Store List & Creation) ====================

  Future<void> _showSwitchStoreDialog() async {
    var stores = <CloudStoreInfo>[];
    var loading = true;
    final newStoreIdCtrl = TextEditingController();
    final newLabelCtrl = TextEditingController();
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        var initialized = false;
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            if (!initialized) {
              initialized = true;
              unawaited(() async {
                try {
                  final list = await _api.listStores();
                  setModalState(() {
                    stores = list;
                    loading = false;
                  });
                } catch (e) {
                  setModalState(() {
                    loading = false;
                    err = e.toString();
                  });
                }
              }());
            }
            return AlertDialog(
              title: const Text('切换 / 新建门店'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (loading)
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.all(16),
                            child: CircularProgressIndicator(),
                          ),
                        )
                      else ...[
                        const Text('已有门店', style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 6),
                        ...stores.map((st) {
                          final active = st.storeId == _auth.storeId;
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              active ? Icons.radio_button_checked : Icons.store_outlined,
                              color: active ? Theme.of(context).colorScheme.primary : null,
                            ),
                            title: Text(st.label.isEmpty ? st.storeId : '${st.label} (${st.storeId})'),
                            trailing: active ? const Text('当前', style: TextStyle(fontSize: 12)) : null,
                            onTap: () async {
                              Navigator.pop(ctx);
                              await _auth.switchStore(st.storeId);
                            },
                          );
                        }),
                        const Divider(height: 20),
                        const Text('新建门店', style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 8),
                        TextField(
                          controller: newStoreIdCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Store ID（字母/数字/短横线）',
                            hintText: '例如 store-2',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: newLabelCtrl,
                          decoration: const InputDecoration(
                            labelText: '门店名称（可选）',
                            hintText: '例如 二号便利店',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        if (err != null) ...[
                          const SizedBox(height: 6),
                          Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
                FilledButton(
                  onPressed: () async {
                    final id = newStoreIdCtrl.text.trim();
                    if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id)) {
                      setModalState(() => err = 'Store ID 仅允许 1-64 位字母、数字、_ 或 -');
                      return;
                    }
                    try {
                      await _api.createStore(storeId: id, label: newLabelCtrl.text.trim());
                      if (ctx.mounted) Navigator.pop(ctx);
                      await _auth.switchStore(id);
                      _toast('已切换到门店 $id');
                    } catch (e) {
                      setModalState(() => err = e.toString());
                    }
                  },
                  child: const Text('创建并切换'),
                ),
              ],
            );
          },
        );
      },
    );
    newStoreIdCtrl.dispose();
    newLabelCtrl.dispose();
  }

  // ==================== Build ====================

  @override
  Widget build(BuildContext context) {
    if (!_auth.isSignedIn) {
      return _buildSignInScaffold(context);
    }

    final p = ManagerPalette.of(context);
    final isWide = MediaQuery.sizeOf(context).width >= 900;
    const destinations = [
      (icon: Icons.devices_outlined, activeIcon: Icons.devices, label: '终端与远控'),
      (icon: Icons.inventory_2_outlined, activeIcon: Icons.inventory_2, label: '商品库'),
      (icon: Icons.receipt_long_outlined, activeIcon: Icons.receipt_long, label: '订单营收'),
      (icon: Icons.tune_outlined, activeIcon: Icons.tune, label: '配置与收款码'),
      (icon: Icons.backup_outlined, activeIcon: Icons.backup, label: '备份与时光机'),
    ];

    final body = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: _buildActiveTabBody(context),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        titleSpacing: isWide ? 20 : 12,
        title: Row(
          children: [
            ManagerBrandMark(
              title: 'SecGo',
              badge: isWide ? 'Cloud' : null,
            ),
            const SizedBox(width: 10),
            InkWell(
              onTap: _showSwitchStoreDialog,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: p.subtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.line),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.store_mall_directory_outlined, size: 15, color: p.ink2),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(
                        _auth.storeId,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.ink,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: p.ink3),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
          ManagerStatusPill(
            label: _wsConnected ? 'WS 实时' : 'WS 离线',
            color: _wsConnected ? p.ok : p.warn,
            backgroundColor: _wsConnected ? p.okTint : p.warnTint,
            showDot: true,
            onTap: () {
              _wsReconnectAttempts = 0;
              unawaited(_connectWebSocket());
              _toast('正在重新建立实时连接...');
            },
          ),
          const SizedBox(width: 4),
          const ManagerThemeToggleButton(),
          IconButton(
            tooltip: '安全与权限（白名单 / 活跃会话）',
            icon: const Icon(Icons.admin_panel_settings_outlined),
            onPressed: _showSecurityDialog,
          ),
          IconButton(
            tooltip: '刷新数据',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _refreshAll(),
          ),
          IconButton(
            tooltip: '退出云端登录',
            icon: const Icon(Icons.logout_rounded),
            onPressed: () async {
              final ok = await _confirmAction(
                title: '退出云端登录',
                message: '确认退出当前账号（${_auth.session?.subject ?? ''}）？',
                confirmLabel: '退出',
              );
              if (ok) await _auth.signOut();
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: isWide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _tabIndex,
                  labelType: NavigationRailLabelType.all,
                  minWidth: 88,
                  onDestinationSelected: (i) => setState(() => _tabIndex = i),
                  destinations: [
                    for (final d in destinations)
                      NavigationRailDestination(
                        icon: Icon(d.icon),
                        selectedIcon: Icon(d.activeIcon),
                        label: Text(d.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            )
          : body,
      bottomNavigationBar: isWide
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: p.line)),
              ),
              child: NavigationBar(
                selectedIndex: _tabIndex,
                onDestinationSelected: (i) => setState(() => _tabIndex = i),
                destinations: [
                  for (final d in destinations)
                    NavigationDestination(
                      icon: Icon(d.icon),
                      selectedIcon: Icon(d.activeIcon),
                      label: d.label,
                    ),
                ],
              ),
            ),
    );
  }

  Widget _buildSignInScaffold(BuildContext context) {
    final p = ManagerPalette.of(context);
    return Scaffold(
      appBar: widget.isRootWebMode
          ? null
          : AppBar(
              title: const ManagerBrandMark(title: 'SecGo', badge: 'Cloud'),
              actions: const [ManagerThemeToggleButton()],
            ),
      body: Stack(
        children: [
          if (widget.isRootWebMode)
            const Positioned(
              top: 16,
              right: 16,
              child: ManagerThemeToggleButton(),
            ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: ManagerSurfaceCard(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(
                        child: ManagerBrandMark(
                          title: 'SecGo',
                          badge: 'Cloud',
                          iconSize: 40,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '门店自助收银云端控制台',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: p.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '使用已授权的管理员账号登录，管理多门店终端、商品库存与实时营收。',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.ink2, fontSize: 12.5, height: 1.5),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          ManagerStatusPill(
                            label: '零配置入网',
                            color: p.brand,
                            backgroundColor: p.brandTint,
                          ),
                          ManagerStatusPill(
                            label: 'WS 实时远控',
                            color: p.ok,
                            backgroundColor: p.okTint,
                          ),
                          ManagerStatusPill(
                            label: '30天时光机',
                            color: p.info,
                            backgroundColor: p.infoTint,
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: _signingIn ? null : () => _signInWithProvider('google'),
                        icon: const Icon(Icons.g_mobiledata, size: 26),
                        label: const Text('使用 Google 账号登录'),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: _signingIn ? null : () => _signInWithProvider('microsoft'),
                        icon: const Icon(Icons.window_rounded, size: 19),
                        label: const Text('使用 Microsoft 账号登录'),
                      ),
                      if (_signingIn) ...[
                        const SizedBox(height: 18),
                        const Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          ),
                        ),
                      ],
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

  Widget _buildActiveTabBody(BuildContext context) {
    if (_loading && _devices.isEmpty && _products.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        if (_error != null)
          MaterialBanner(
            content: Text('云端请求异常：$_error'),
            actions: [
              TextButton(onPressed: () => _refreshAll(), child: const Text('重试')),
            ],
          ),
        Expanded(
          child: switch (_tabIndex) {
            0 => _buildFleetTab(context),
            1 => _buildProductsTab(context),
            2 => _buildOrdersTab(context),
            3 => _buildConfigAndQrTab(context),
            _ => _buildBackupsAndPitrTab(context),
          },
        ),
      ],
    );
  }

  // ==================== Tab 0: Fleet & Remote Control ====================

  Widget _buildFleetTab(BuildContext context) {
    final p = ManagerPalette.of(context);
    final selectedDevice = _devices.where((d) => d.deviceId == _selectedDeviceId).firstOrNull;
    final dtFmt = DateFormat('MM-dd HH:mm:ss');
    final onlineCount = _devices.where((d) => d.online).length;
    final wsCount = _devices.where((d) => d.wsConnected).length;
    final isWide = MediaQuery.sizeOf(context).width >= 760;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        GridView.count(
          crossAxisCount: isWide ? 4 : 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: isWide ? 2.5 : 2.1,
          children: [
            ManagerKpiTile(
              label: '在线终端',
              value: '$onlineCount / ${_devices.length}',
              accent: p.ok,
              icon: Icons.devices_rounded,
            ),
            ManagerKpiTile(
              label: 'WS 实时通道',
              value: '$wsCount 台',
              accent: p.brand,
              icon: Icons.bolt_rounded,
            ),
            ManagerKpiTile(
              label: '在售商品',
              value: '${_products.length} 件',
              accent: p.info,
              icon: Icons.inventory_2_outlined,
            ),
            ManagerKpiTile(
              label: '当前汇总实收',
              value: NumberFormat.currency(symbol: '¥').format(_orderSummary.totalRevenue),
              accent: p.ok,
              icon: Icons.payments_outlined,
            ),
          ],
        ),
        const SizedBox(height: 20),
        ManagerSectionHeader(
          title: '门店终端',
          countLabel: '${_devices.length}',
          subtitle: '收银机联网开机即自动入网，点击卡片切换远控与配置目标',
          actions: [
            OutlinedButton.icon(
              onPressed: _showPairDeviceDialog,
              icon: const Icon(Icons.add_link, size: 17),
              label: const Text('手动配对'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_devices.isEmpty)
          const ManagerEmptyState(
            icon: Icons.point_of_sale_outlined,
            title: '当前门店暂无已上线终端',
            subtitle: '收银机联网启动后将自动零配置接入云端并实时出现在此处。',
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: _devices.map((d) {
              final isSelected = d.deviceId == _selectedDeviceId;
              final tel = d.telemetry;
              final extra = tel['extra'] is Map
                  ? Map<String, dynamic>.from(tel['extra'] as Map)
                  : const <String, dynamic>{};
              final kioskVer = tel['kioskVersionName']?.toString() ?? '-';
              final supVer = tel['supervisorVersionName']?.toString() ?? '-';
              final romVer = tel['romVersion']?.toString() ?? '';
              final freeMb = tel['dataFreeBytes'] is num
                  ? ((tel['dataFreeBytes'] as num).toDouble() / (1024 * 1024)).toStringAsFixed(0)
                  : '-';
              final notifyBound = tel['notificationListenerBound'] == true;
              final deviceOwner = tel['isDeviceOwner'] == true;
              final lastHb = d.lastHeartbeatAt > 0
                  ? dtFmt.format(DateTime.fromMillisecondsSinceEpoch(d.lastHeartbeatAt))
                  : '-';
              final ip = extra['ip']?.toString() ?? '';

              return SizedBox(
                width: 348,
                child: ManagerSurfaceCard(
                  padding: const EdgeInsets.all(14),
                  borderColor: isSelected ? p.brand : p.line,
                  borderWidth: isSelected ? 1.8 : 1,
                  onTap: () {
                    if (_selectedDeviceId != d.deviceId) {
                      setState(() => _selectedDeviceId = d.deviceId);
                      unawaited(
                        _loadSelectedDeviceDetails(d.deviceId, forceHydrateConfig: true),
                      );
                    }
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: d.online ? p.ok : p.ink3,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              d.label.isEmpty ? d.deviceId : d.label,
                              style: TextStyle(
                                color: p.ink,
                                fontWeight: FontWeight.w700,
                                fontSize: 14.5,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (d.wsConnected)
                            ManagerStatusPill(
                              label: 'WS',
                              icon: Icons.bolt,
                              color: p.brand,
                              backgroundColor: p.brandTint,
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${d.deviceId}${ip.isNotEmpty ? ' · $ip' : ''}',
                        style: TextStyle(fontSize: 11.5, color: p.ink3, fontFamily: 'monospace'),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Kiosk $kioskVer · Supervisor $supVer${romVer.isNotEmpty ? ' · ROM $romVer' : ''}',
                        style: TextStyle(fontSize: 12, color: p.ink2),
                      ),
                      Text(
                        '剩余空间 ${freeMb}MB · 配置 r${d.configRev} · 收款码 r${d.qrRev}',
                        style: TextStyle(fontSize: 12, color: p.ink3),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        children: [
                          ManagerStatusPill(
                            label: notifyBound ? '收款监听正常' : '监听未授权',
                            color: notifyBound ? p.ok : p.warn,
                            backgroundColor: notifyBound ? p.okTint : p.warnTint,
                          ),
                          if (deviceOwner)
                            ManagerStatusPill(
                              label: 'Device Owner',
                              color: p.info,
                              backgroundColor: p.infoTint,
                            ),
                          ManagerStatusPill(
                            label: '心跳 $lastHb',
                            color: p.ink2,
                            backgroundColor: p.subtle,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        if (selectedDevice != null) ...[
          const SizedBox(height: 20),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '远程运维控制 · ${selectedDevice.label.isEmpty ? selectedDevice.deviceId : selectedDevice.label}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () => _sendRemoteCommand(
                          'reboot',
                          confirmMessage: '确认安全重启终端？（有顾客结账时自动进入延迟队列，结账完成后自动重启）',
                        ),
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('安全重启'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand(
                          'reboot',
                          forceImmediate: true,
                          confirmMessage: '警告：强制立即重启将中断当前结账，确认继续？',
                          destructive: true,
                        ),
                        icon: const Icon(Icons.power_settings_new, color: Colors.red),
                        label: const Text('强制重启'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _sendRemoteCommand('ota_check'),
                        icon: const Icon(Icons.system_update),
                        label: const Text('检查 OTA'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand(
                          'ota_system_confirm',
                          confirmMessage: '确认安装已暂存的系统 ROM OTA 并重启？',
                        ),
                        icon: const Icon(Icons.upgrade),
                        label: const Text('确认系统 OTA'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand('ota_system_cancel'),
                        icon: const Icon(Icons.cancel_outlined),
                        label: const Text('取消系统 OTA'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _showOtaConfigDialog(selectedDevice),
                        icon: const Icon(Icons.settings_applications_outlined),
                        label: const Text('OTA 与运维策略'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _sendRemoteCommand('backup_now'),
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('立即云端备份'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _showUpdatePinDialog(selectedDevice),
                        icon: const Icon(Icons.pin_outlined),
                        label: const Text('远程修改 PIN'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand('relaunch_kiosk'),
                        icon: const Icon(Icons.open_in_new),
                        label: const Text('拉起 Kiosk'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand(
                          'pause_watchdog',
                          payload: {'durationMs': 15 * 60 * 1000},
                        ),
                        icon: const Icon(Icons.pause_circle_outline),
                        label: const Text('暂停看门狗 15m'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand('resume_watchdog'),
                        icon: const Icon(Icons.play_circle_outline),
                        label: const Text('恢复看门狗'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand('sync_products'),
                        icon: const Icon(Icons.sync),
                        label: const Text('强制同步商品'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand('sync_qrs'),
                        icon: const Icon(Icons.qr_code),
                        label: const Text('强制拉取收款码'),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final ok = await _confirmAction(
                            title: '吊销终端凭据',
                            message:
                                '确认吊销终端「${selectedDevice.label.isEmpty ? selectedDevice.deviceId : selectedDevice.label}」？该终端将立即断开云端连接。',
                            confirmLabel: '确认吊销',
                            destructive: true,
                          );
                          if (!ok) return;
                          try {
                            await _api.revokeDevice(selectedDevice.deviceId);
                            _toast('已吊销终端凭据并断开连接');
                            await _refreshDevicesOnly();
                          } catch (e) {
                            _toast('吊销失败：$e');
                          }
                        },
                        icon: const Icon(Icons.link_off, color: Colors.red),
                        label: const Text('吊销设备', style: TextStyle(color: Colors.red)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('最近远控指令 (${_commands.length})', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ..._commands.take(15).map((c) {
            final (color, label) = switch (c.status) {
              'succeeded' => (Colors.green, '已成功'),
              'failed' => (Colors.red, '失败'),
              'expired' => (Colors.red, '已过期'),
              'running' => (Colors.blue, '执行中'),
              'deferred' => (Colors.deepOrange, '已延后(等待空闲)'),
              _ => (Colors.orange, '待执行'),
            };
            return Card(
              child: ListTile(
                leading: Icon(Icons.terminal, color: color),
                title: Row(
                  children: [
                    Text(c.type, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    _tinyBadge(label, color),
                  ],
                ),
                subtitle: Text(
                  'ID: ${c.id} · ${dtFmt.format(DateTime.fromMillisecondsSinceEpoch(c.createdAt))}'
                  '${c.result != null ? '\n结果: ${jsonEncode(c.result)}' : ''}',
                ),
              ),
            );
          }),
        ],
      ],
    );
  }

  // ==================== Tab 1: Products (Full Parity) ====================

  Widget _buildProductsTab(BuildContext context) {
    final categories = <String>{
      for (final p in _products)
        if (p.type != null && p.type!.trim().isNotEmpty) p.type!.trim(),
    }.toList()
      ..sort();

    final q = _productSearch.trim().toLowerCase();
    final filtered = _products.where((p) {
      if (_productFilter == _filterNoBarcode && !p.barcode.startsWith('NB-')) {
        return false;
      } else if (_productFilter == _filterLowStock && (p.stock == null || p.stock! > 5)) {
        return false;
      } else if (_productFilter != _filterAll &&
          _productFilter != _filterNoBarcode &&
          _productFilter != _filterLowStock &&
          (p.type?.trim() ?? '') != _productFilter) {
        return false;
      }
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) ||
          p.barcode.toLowerCase().contains(q) ||
          (p.brand?.toLowerCase().contains(q) ?? false) ||
          (p.type?.toLowerCase().contains(q) ?? false) ||
          (p.pinyin?.toLowerCase().contains(q) ?? false) ||
          (p.initials?.toLowerCase().contains(q) ?? false);
    }).toList();

    switch (_productSort) {
      case _CloudProductSort.recent:
        filtered.sort((a, b) => b.lastUpdated.compareTo(a.lastUpdated));
        break;
      case _CloudProductSort.name:
        filtered.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        break;
      case _CloudProductSort.priceAsc:
        filtered.sort((a, b) => a.price.compareTo(b.price));
        break;
      case _CloudProductSort.priceDesc:
        filtered.sort((a, b) => b.price.compareTo(a.price));
        break;
      case _CloudProductSort.lowStock:
        filtered.sort((a, b) => (a.stock ?? 999999).compareTo(b.stock ?? 999999));
        break;
    }

    final lowStockCount = _products.where((p) => p.stock != null && p.stock! <= 5).length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 300,
                child: TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索条码 / 名称 / 拼音 / 品牌...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _productSearch = v),
                ),
              ),
              PopupMenuButton<_CloudProductSort>(
                tooltip: '排序方式',
                initialValue: _productSort,
                onSelected: (s) => setState(() => _productSort = s),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: _CloudProductSort.recent, child: Text('按最近更新')),
                  PopupMenuItem(value: _CloudProductSort.name, child: Text('按商品名称')),
                  PopupMenuItem(value: _CloudProductSort.priceAsc, child: Text('售价从低到高')),
                  PopupMenuItem(value: _CloudProductSort.priceDesc, child: Text('售价从高到低')),
                  PopupMenuItem(value: _CloudProductSort.lowStock, child: Text('低库存优先')),
                ],
                child: const Chip(
                  avatar: Icon(Icons.sort, size: 16),
                  label: Text('排序'),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _importProductsCsv,
                icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: const Text('导入 CSV'),
              ),
              OutlinedButton.icon(
                onPressed: () => _exportProductsCsv(filtered),
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('导出 CSV'),
              ),
              FilledButton.icon(
                onPressed: () => _showProductEditor(),
                icon: const Icon(Icons.add),
                label: const Text('新增商品'),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text('全部 (${_products.length})'),
                  selected: _productFilter == _filterAll,
                  onSelected: (_) => setState(() => _productFilter = _filterAll),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: const Text('无条码'),
                  selected: _productFilter == _filterNoBarcode,
                  onSelected: (_) => setState(() => _productFilter = _filterNoBarcode),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text('低库存 ($lowStockCount)'),
                  selected: _productFilter == _filterLowStock,
                  onSelected: (_) => setState(() => _productFilter = _filterLowStock),
                ),
              ),
              for (final cat in categories)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(cat),
                    selected: _productFilter == cat,
                    onSelected: (_) => setState(() => _productFilter = cat),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('暂无符合条件的商品'))
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (ctx, idx) {
                    final p = filtered[idx];
                    final lowStock = p.stock != null && p.stock! <= 5;
                    final meta = [
                      p.barcode,
                      if (p.type != null && p.type!.trim().isNotEmpty) p.type!.trim(),
                      if (p.brand != null && p.brand!.trim().isNotEmpty) p.brand!.trim(),
                      if (p.size != null && p.size!.trim().isNotEmpty) p.size!.trim(),
                      if (p.costPrice != null) '进价 ¥${p.costPrice!.toStringAsFixed(2)}',
                    ];
                    return ListTile(
                      title: Text(p.name),
                      subtitle: Row(
                        children: [
                          Expanded(
                            child: Text(meta.join(' · '), overflow: TextOverflow.ellipsis),
                          ),
                          if (p.stock != null) ...[
                            const SizedBox(width: 6),
                            _tinyBadge(
                              '库存 ${p.stock}',
                              lowStock ? Colors.orange : Colors.teal,
                            ),
                          ],
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '¥${p.price.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          IconButton(
                            tooltip: '编辑商品',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _showProductEditor(existing: p),
                          ),
                          IconButton(
                            tooltip: '删除商品',
                            icon: const Icon(Icons.delete_outline, color: Colors.red),
                            onPressed: () async {
                              final ok = await _confirmAction(
                                title: '确认删除商品',
                                message: '确认软删除「${p.name} (${p.barcode})」？所有门店终端将同步下架该商品。',
                                confirmLabel: '确认删除',
                                destructive: true,
                              );
                              if (!ok) return;
                              try {
                                await _api.deleteProduct(p.barcode);
                                _toast('已软删除 ${p.name}');
                                await _refreshProductsOnly();
                              } catch (e) {
                                _toast('删除失败：$e');
                              }
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ==================== Tab 2: Orders & Revenue Analytics ====================

  Widget _buildOrdersTab(BuildContext context) {
    final fmt = NumberFormat.currency(symbol: '¥');
    final dtFmt = DateFormat('yyyy-MM-dd HH:mm:ss');

    final displayedOrders = _orderStatusFilter == 'unpaid'
        ? _orders.where((o) => !o.isPaid).toList()
        : _orders;

    final productCostMap = {
      for (final p in _products)
        if (p.costPrice != null) p.barcode: p.costPrice!,
    };

    double estimatedGrossProfit = 0;
    var hasCostData = false;
    final topSellerQty = <String, int>{};
    final topSellerRev = <String, double>{};
    final topSellerName = <String, String>{};

    for (final o in displayedOrders) {
      if (!o.isPaid) continue;
      for (final item in o.items) {
        final key = item.barcode.isNotEmpty ? item.barcode : item.name;
        topSellerName[key] = item.name;
        topSellerQty[key] = (topSellerQty[key] ?? 0) + item.quantity;
        topSellerRev[key] = (topSellerRev[key] ?? 0) + item.price * item.quantity;
        final unitCost = item.costPrice ?? productCostMap[item.barcode];
        if (unitCost != null) {
          hasCostData = true;
          estimatedGrossProfit += (item.price - unitCost) * item.quantity;
        }
      }
    }

    final topSellers = topSellerQty.keys.toList()
      ..sort((a, b) => (topSellerQty[b] ?? 0).compareTo(topSellerQty[a] ?? 0));

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              label: const Text('今日'),
              selected: _orderRange == _CloudOrderRange.today,
              onSelected: (_) {
                setState(() => _orderRange = _CloudOrderRange.today);
                unawaited(_refreshOrdersOnly());
              },
            ),
            ChoiceChip(
              label: const Text('近 7 天'),
              selected: _orderRange == _CloudOrderRange.week,
              onSelected: (_) {
                setState(() => _orderRange = _CloudOrderRange.week);
                unawaited(_refreshOrdersOnly());
              },
            ),
            ChoiceChip(
              label: const Text('本月'),
              selected: _orderRange == _CloudOrderRange.month,
              onSelected: (_) {
                setState(() => _orderRange = _CloudOrderRange.month);
                unawaited(_refreshOrdersOnly());
              },
            ),
            ChoiceChip(
              label: const Text('全部'),
              selected: _orderRange == _CloudOrderRange.all,
              onSelected: (_) {
                setState(() => _orderRange = _CloudOrderRange.all);
                unawaited(_refreshOrdersOnly());
              },
            ),
            const SizedBox(width: 8),
            DropdownButton<String>(
              value: _devices.any((d) => d.deviceId == _orderDeviceFilter)
                  ? _orderDeviceFilter
                  : _filterAll,
              items: [
                const DropdownMenuItem(value: _filterAll, child: Text('全部终端')),
                for (final d in _devices)
                  DropdownMenuItem(
                    value: d.deviceId,
                    child: Text(d.label.isEmpty ? d.deviceId : d.label),
                  ),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _orderDeviceFilter = v);
                unawaited(_refreshOrdersOnly());
              },
            ),
            DropdownButton<String>(
              value: _orderStatusFilter,
              items: const [
                DropdownMenuItem(value: 'paid', child: Text('仅已付款')),
                DropdownMenuItem(value: 'all', child: Text('全部状态')),
                DropdownMenuItem(value: 'paid_alipay', child: Text('支付宝')),
                DropdownMenuItem(value: 'paid_wechat', child: Text('微信支付')),
                DropdownMenuItem(value: 'paid_manual', child: Text('人工确认')),
                DropdownMenuItem(value: 'unpaid', child: Text('未付/取消/超时')),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _orderStatusFilter = v);
                unawaited(_refreshOrdersOnly());
              },
            ),
            OutlinedButton.icon(
              onPressed: () => _exportOrdersCsv(displayedOrders),
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('导出 CSV'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final p = ManagerPalette.of(context);
            final cols = constraints.maxWidth >= 900
                ? (hasCostData ? 3 : 5)
                : (constraints.maxWidth >= 560 ? 3 : 2);
            return GridView.count(
              crossAxisCount: cols,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: constraints.maxWidth >= 700 ? 2.4 : 1.9,
              children: [
                ManagerKpiTile(
                  label: '全量实收总额',
                  value: fmt.format(_orderSummary.totalRevenue),
                  accent: p.ok,
                  icon: Icons.payments_outlined,
                ),
                ManagerKpiTile(
                  label: '有效订单',
                  value: '${_orderSummary.paidCount} 笔',
                  accent: p.info,
                  icon: Icons.receipt_long_outlined,
                ),
                ManagerKpiTile(
                  label: '支付宝实收',
                  value: fmt.format(_orderSummary.alipayRevenue),
                  accent: p.alipay,
                  icon: Icons.account_balance_wallet_outlined,
                ),
                ManagerKpiTile(
                  label: '微信实收',
                  value: fmt.format(_orderSummary.wechatRevenue),
                  accent: p.wechat,
                  icon: Icons.chat_bubble_outline_rounded,
                ),
                ManagerKpiTile(
                  label: '人工确认',
                  value: fmt.format(_orderSummary.manualRevenue),
                  accent: p.warn,
                  icon: Icons.verified_outlined,
                ),
                if (hasCostData)
                  ManagerKpiTile(
                    label: '估算毛利(近200单)',
                    value: fmt.format(estimatedGrossProfit),
                    accent: p.brand,
                    icon: Icons.trending_up_rounded,
                  ),
              ],
            );
          },
        ),
        if (topSellers.isNotEmpty) ...[
          const SizedBox(height: 8),
          Card(
            child: ExpansionTile(
              leading: const Icon(Icons.leaderboard_outlined),
              title: Text('热销商品排行 TOP ${min(10, topSellers.length)}'),
              children: [
                for (var i = 0; i < min(10, topSellers.length); i++)
                  ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      radius: 13,
                      child: Text('${i + 1}', style: const TextStyle(fontSize: 12)),
                    ),
                    title: Text(topSellerName[topSellers[i]] ?? topSellers[i]),
                    trailing: Text(
                      '${topSellerQty[topSellers[i]]} 件 · ${fmt.format(topSellerRev[topSellers[i]] ?? 0)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (displayedOrders.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('当前筛选范围内暂无订单')),
            ),
          )
        else
          ...displayedOrders.map((o) {
            final dt = dtFmt.format(DateTime.fromMillisecondsSinceEpoch(o.timestamp));
            final totalQty = o.items.fold<int>(0, (s, i) => s + i.quantity);
            return Card(
              child: ExpansionTile(
                leading: Icon(
                  o.isPaid ? Icons.check_circle : Icons.cancel_outlined,
                  color: o.isPaid ? Colors.green : Colors.orange,
                ),
                title: Text(
                  '${fmt.format(o.totalAmount)} · ${_orderStatusLabel(o.status)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '单号: ${o.id} · $dt · $totalQty 件'
                  '${o.deviceId != null ? ' · 终端 ${o.deviceId}' : ''}',
                ),
                children: [
                  for (final item in o.items)
                    ListTile(
                      dense: true,
                      title: Text(item.name),
                      subtitle: Text('条码: ${item.barcode} · 单价 ${fmt.format(item.price)}'),
                      trailing: Text(
                        '×${item.quantity}  ${fmt.format(item.price * item.quantity)}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                ],
              ),
            );
          }),
      ],
    );
  }

  String _orderStatusLabel(String status) {
    return switch (status) {
      OrderStatus.paidAlipay => '支付宝已付',
      OrderStatus.paidWechat => '微信已付',
      OrderStatus.paidManual => '人工确认',
      OrderStatus.cancelled => '已取消',
      OrderStatus.timeout => '超时未付',
      _ => '待支付',
    };
  }

  // ==================== Tab 3: Device Config & QRs (Full Parity, Bug-Free) ====================

  Widget _buildConfigAndQrTab(BuildContext context) {
    final deviceId = _selectedDeviceId;
    if (deviceId == null) {
      return const Center(child: Text('请先在「终端与远控」中选择一个在线终端'));
    }

    final customProviders = _deviceQrs
        .map((e) => e['provider']?.toString() ?? '')
        .where((p) => p.isNotEmpty && p != 'alipay' && p != 'wechat' && p != 'default')
        .toSet()
        .toList()
      ..sort();
    final providers = ['alipay', 'wechat', 'default', ...customProviders];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '云端门店与终端配置 ($deviceId · r$_deviceConfigRev)',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (_cfgDirty)
                      _tinyBadge('有未保存修改', Colors.orange),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _cfgStoreNameCtrl,
                        onChanged: (_) => setState(() => _cfgDirty = true),
                        decoration: const InputDecoration(
                          labelText: '门店名称',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _cfgKioskIdCtrl,
                        onChanged: (_) => setState(() => _cfgDirty = true),
                        decoration: const InputDecoration(
                          labelText: '终端编号 (kioskId)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _cfgWelcomeCtrl,
                  onChanged: (_) => setState(() => _cfgDirty = true),
                  decoration: const InputDecoration(
                    labelText: '欢迎语',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _cfgThemeMode,
                        decoration: const InputDecoration(
                          labelText: '主题模式',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'light', child: Text('浅色 (Light)')),
                          DropdownMenuItem(value: 'dark', child: Text('深色 (Dark)')),
                          DropdownMenuItem(value: 'system', child: Text('跟随系统')),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            setState(() {
                              _cfgThemeMode = v;
                              _cfgDirty = true;
                            });
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _cfgScanMode,
                        decoration: const InputDecoration(
                          labelText: '扫码模式',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'usb_hid', child: Text('USB HID 扫码枪')),
                          DropdownMenuItem(value: 'camera', child: Text('摄像头扫码')),
                          DropdownMenuItem(value: 'manual_only', child: Text('仅手动选品')),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            setState(() {
                              _cfgScanMode = v;
                              _cfgDirty = true;
                            });
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _cfgBagPriceCtrl,
                        onChanged: (_) => setState(() => _cfgDirty = true),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: '购物袋价格 (元)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _cfgIdleMinutesCtrl,
                        onChanged: (_) => setState(() => _cfgDirty = true),
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: const InputDecoration(
                          labelText: '屏保待机超时 (分钟)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用购物袋加购按钮'),
                  value: _cfgBagEnabled,
                  onChanged: (v) => setState(() {
                    _cfgBagEnabled = v;
                    _cfgDirty = true;
                  }),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('语音播报提示'),
                  value: _cfgVoiceEnabled,
                  onChanged: (v) => setState(() {
                    _cfgVoiceEnabled = v;
                    _cfgDirty = true;
                  }),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('待机屏保自动调暗屏幕'),
                  value: _cfgStandbyDim,
                  onChanged: (v) => setState(() {
                    _cfgStandbyDim = v;
                    _cfgDirty = true;
                  }),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('开启局域网管理服务 (HTTP :8081)'),
                  value: _cfgBackgroundServer,
                  onChanged: (v) => setState(() {
                    _cfgBackgroundServer = v;
                    _cfgDirty = true;
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        final bagPrice = double.tryParse(_cfgBagPriceCtrl.text.trim()) ?? 0.5;
                        final idleMin = int.tryParse(_cfgIdleMinutesCtrl.text.trim()) ?? 5;
                        final next = Map<String, dynamic>.from(_deviceConfig)
                          ..['storeName'] = _cfgStoreNameCtrl.text.trim()
                          ..['kioskId'] = _cfgKioskIdCtrl.text.trim()
                          ..['welcomeMessage'] = _cfgWelcomeCtrl.text.trim()
                          ..['themeMode'] = _cfgThemeMode
                          ..['standbyDimEnabled'] = _cfgStandbyDim
                          ..['scanMode'] = _cfgScanMode
                          ..['voiceEnabled'] = _cfgVoiceEnabled
                          ..['bagEnabled'] = _cfgBagEnabled
                          ..['bagPrice'] = bagPrice < 0 ? 0.0 : bagPrice
                          ..['idleTimeoutMinutes'] = idleMin < 1 ? 1 : idleMin
                          ..['backgroundServerEnabled'] = _cfgBackgroundServer;
                        _saveDeviceConfig(next);
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('保存并实时下发'),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: () => _refreshDeviceConfigOnly(preserveDirty: false),
                      child: const Text('从云端重新加载'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                '云端收款码（自动下发到终端）',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            OutlinedButton.icon(
              onPressed: _showAddCustomQrDialog,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: const Text('添加自定义渠道'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: providers.map((prov) {
            final meta = _deviceQrs.where((e) => e['provider'] == prov).firstOrNull;
            final cacheKey = '$deviceId:$prov:${meta?['sha256']}';
            final imgBytes = _qrImageCache[cacheKey];
            final title = switch (prov) {
              'alipay' => '支付宝 (ALIPAY)',
              'wechat' => '微信支付 (WECHAT)',
              'default' => '通用收款码 (DEFAULT)',
              _ => prov.toUpperCase(),
            };
            return SizedBox(
              width: 240,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 160,
                        child: imgBytes != null
                            ? Image.memory(imgBytes, fit: BoxFit.contain)
                            : const Center(
                                child: Icon(Icons.qr_code_2, size: 64, color: Colors.grey),
                              ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          FilledButton.tonal(
                            onPressed: () => _uploadQr(prov),
                            child: Text(meta != null ? '替换' : '上传'),
                          ),
                          if (meta != null) ...[
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: '删除收款码',
                              icon: const Icon(Icons.delete_outline, color: Colors.red),
                              onPressed: () async {
                                final ok = await _confirmAction(
                                  title: '删除收款码',
                                  message: '确认删除 [$prov] 收款码？终端将同步移除该收款码。',
                                  confirmLabel: '确认删除',
                                  destructive: true,
                                );
                                if (!ok) return;
                                try {
                                  await _api.deleteQrImage(deviceId, prov);
                                  _toast('已删除 $prov 收款码');
                                  await _refreshDeviceQrsOnly();
                                } catch (e) {
                                  _toast('删除失败：$e');
                                }
                              },
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  // ==================== Tab 4: Backups & 30-Day PITR ====================

  Future<void> _createNamedPitrBookmark() async {
    final labelCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('记录当前 PITR 书签'),
        content: TextField(
          controller: labelCtrl,
          decoration: const InputDecoration(
            labelText: '备注名称（可选）',
            hintText: '例如 批量改价前快照',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('创建书签')),
        ],
      ),
    );
    final label = labelCtrl.text.trim();
    labelCtrl.dispose();
    if (ok != true) return;
    try {
      await _api.createPitrBookmark(label: label);
      _toast('已记录当前云端数据库书签');
      await _refreshBackupsAndPitrOnly();
    } catch (e) {
      _toast('获取书签失败：$e');
    }
  }

  Future<void> _restorePitrByTimePicker() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now.subtract(const Duration(days: 30)),
      lastDate: now,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now),
    );
    if (time == null || !mounted) return;
    final target = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    final ok = await _confirmAction(
      title: '确认按时间点回滚云端数据库',
      message:
          '将把当前门店 (${_auth.storeId}) 云端 SQLite 回滚至：\n${DateFormat('yyyy-MM-dd HH:mm').format(target)}\n\n系统会自动返回一个可撤销书签，确认继续？',
      confirmLabel: '确认回滚',
      destructive: true,
    );
    if (!ok) return;
    try {
      final res = await _api.restorePitr(timestampMs: target.millisecondsSinceEpoch);
      setState(() => _lastUndoBookmark = res.undoBookmark);
      _toast('已按时间点回滚！撤销书签已显示在下方');
      await _refreshAll();
    } catch (e) {
      _toast('按时间点回滚失败：$e');
    }
  }

  Future<void> _restorePitrByManualBookmark() async {
    final ctrl = TextEditingController(text: _lastUndoBookmark ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('按书签字符串回滚'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'PITR Bookmark',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('回滚')),
        ],
      ),
    );
    final bm = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || bm.isEmpty) return;
    try {
      final res = await _api.restorePitr(bookmark: bm);
      setState(() => _lastUndoBookmark = res.undoBookmark);
      _toast('已回滚至指定书签');
      await _refreshAll();
    } catch (e) {
      _toast('回滚失败：$e');
    }
  }

  Widget _buildBackupsAndPitrTab(BuildContext context) {
    final dtFmt = DateFormat('yyyy-MM-dd HH:mm:ss');
    final deviceMap = {for (final d in _devices) d.deviceId: d};

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '30 天云端时光机 (Durable Object SQLite PITR)',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                const Text(
                  '书签会持久保存在云端，刷新页面不丢失；也支持直接选择过去 30 天内任意时间点回滚。',
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _createNamedPitrBookmark,
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: const Text('记录当前书签'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _restorePitrByTimePicker,
                      icon: const Icon(Icons.schedule),
                      label: const Text('按时间点回滚'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _restorePitrByManualBookmark,
                      icon: const Icon(Icons.restore),
                      label: const Text('输入书签回滚'),
                    ),
                  ],
                ),
                if (_lastUndoBookmark != null && _lastUndoBookmark!.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.blue.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      '最近一次回滚的撤销书签（Undo Bookmark）：\n$_lastUndoBookmark',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
                if (_pitrBookmarks.isNotEmpty) ...[
                  const Divider(height: 22),
                  const Text('已保存书签历史', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  ..._pitrBookmarks.take(10).map((bm) {
                    final created = dtFmt.format(
                      DateTime.fromMillisecondsSinceEpoch(bm.createdAt),
                    );
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bookmark_outline, size: 20),
                      title: Text(bm.label.isEmpty ? '手动快照' : bm.label),
                      subtitle: Text('$created · ${bm.createdBy}\n${bm.bookmark}'),
                      trailing: OutlinedButton(
                        onPressed: () async {
                          final ok = await _confirmAction(
                            title: '确认回滚到该书签',
                            message: '确认回滚门店 (${_auth.storeId}) 云端数据库到「${bm.label.isEmpty ? created : bm.label}」？',
                            confirmLabel: '确认回滚',
                            destructive: true,
                          );
                          if (!ok) return;
                          try {
                            final res = await _api.restorePitr(bookmark: bm.bookmark);
                            setState(() => _lastUndoBookmark = res.undoBookmark);
                            _toast('已回滚至书签并生成撤销书签');
                            await _refreshAll();
                          } catch (e) {
                            _toast('回滚失败：$e');
                          }
                        },
                        child: const Text('回滚'),
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                '终端 SQLite 云端备份 (${_backups.length} · 每台设备自动保留最近 10 份)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (_selectedDeviceId != null)
              FilledButton.icon(
                onPressed: () => _sendRemoteCommand('backup_now'),
                icon: const Icon(Icons.backup),
                label: const Text('通知终端立即备份'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_backups.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('暂无终端云端备份')),
            ),
          )
        else
          ..._backups.map((b) {
            final dt = dtFmt.format(DateTime.fromMillisecondsSinceEpoch(b.createdAt));
            final kb = (b.sizeBytes / 1024).toStringAsFixed(1);
            final ownerDev = deviceMap[b.deviceId];
            final ownerLabel = ownerDev != null && ownerDev.label.isNotEmpty
                ? '${ownerDev.label} (${b.deviceId})'
                : b.deviceId;
            return Card(
              child: ListTile(
                leading: const Icon(Icons.storage_outlined),
                title: Text('$ownerLabel · ${kb}KB'),
                subtitle: Text('$dt · ID: ${b.id}'),
                trailing: Wrap(
                  spacing: 6,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        try {
                          final signedUrl = await _api.getBackupSignedUrl(b.deviceId, b.id);
                          final opened = await launchUrl(
                            Uri.parse(signedUrl),
                            mode: LaunchMode.externalApplication,
                          );
                          if (!opened) {
                            await Clipboard.setData(ClipboardData(text: signedUrl));
                            _toast('临时签名下载链接已复制（10 分钟有效）');
                          }
                        } catch (e) {
                          _toast('生成下载链接失败：$e');
                        }
                      },
                      icon: const Icon(Icons.download_outlined, size: 16),
                      label: const Text('下载'),
                    ),
                    FilledButton.tonal(
                      onPressed: () async {
                        final onlineHint = (ownerDev?.online == true)
                            ? ''
                            : '\n\n注意：目标终端当前离线，指令将排队等待其上线后执行。';
                        final ok = await _confirmAction(
                          title: '确认远程恢复到原终端',
                          message:
                              '将把备份 ${b.id} 严格恢复到其所属终端：\n$ownerLabel\n（系统禁止跨设备误恢复；若终端正在结账将自动拒绝执行）$onlineHint',
                          confirmLabel: '确认恢复',
                          destructive: true,
                        );
                        if (!ok) return;
                        try {
                          final signedUrl = await _api.getBackupSignedUrl(b.deviceId, b.id);
                          await _sendRemoteCommand(
                            'restore_backup',
                            targetDeviceId: b.deviceId,
                            payload: {'signedUrl': signedUrl, 'backupId': b.id},
                          );
                        } catch (e) {
                          _toast('远程恢复失败：$e');
                        }
                      },
                      child: const Text('恢复到原终端'),
                    ),
                    IconButton(
                      tooltip: '删除此备份',
                      icon: const Icon(Icons.delete_outline, color: Colors.red),
                      onPressed: () async {
                        final ok = await _confirmAction(
                          title: '删除云端备份',
                          message: '确认永久删除终端 $ownerLabel 的备份 ${b.id}？',
                          confirmLabel: '确认删除',
                          destructive: true,
                        );
                        if (!ok) return;
                        try {
                          await _api.deleteBackup(b.deviceId, b.id);
                          _toast('已删除备份 ${b.id}');
                          await _refreshBackupsAndPitrOnly();
                        } catch (e) {
                          _toast('删除备份失败：$e');
                        }
                      },
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _tinyBadge(String text, Color color) {
    return ManagerStatusPill(label: text, color: color);
  }
}
