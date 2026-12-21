import 'dart:async';
import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:manager/models/order.dart';
import 'package:manager/models/product.dart';
import 'package:manager/services/cloud_api_client.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/web_oidc_helper.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Unified Cloud Control Center for SecGo (Cloudflare Workers + Durable Objects + R2).
///
/// Runs identically on Flutter Web (SkWasm on Cloudflare Pages) and Native apps
/// (Android / iOS / macOS / Windows / Linux) with zero `dart:io` or `sqflite` dependencies.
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
  final CloudAuthService _auth = CloudAuthService.instance;
  final CloudApiClient _api = CloudApiClient();

  int _tabIndex = 0;
  bool _loading = false;
  String? _error;

  // Live WebSocket state
  WebSocketChannel? _wsChannel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _wsPingTimer;
  bool _wsConnected = false;

  // Store Data
  List<CloudDeviceInfo> _devices = [];
  String? _selectedDeviceId;
  List<CloudCommandInfo> _commands = [];
  List<Product> _products = [];
  String _productSearch = '';
  List<Order> _orders = [];
  CloudOrderSummary _orderSummary = const CloudOrderSummary(
    paidCount: 0,
    totalRevenue: 0,
    alipayRevenue: 0,
    wechatRevenue: 0,
    manualRevenue: 0,
  );
  Map<String, dynamic> _deviceConfig = {};
  int _deviceConfigRev = 0;
  List<Map<String, dynamic>> _deviceQrs = [];
  final Map<String, Uint8List> _qrImageCache = {};
  List<CloudBackupInfo> _backups = [];
  String? _latestPitrBookmark;

  bool _signingIn = false;

  @override
  void initState() {
    super.initState();
    _auth.addListener(_onAuthChanged);
    if (_auth.isSignedIn) {
      _connectWebSocket();
      _refreshAll();
    }
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthChanged);
    _disconnectWebSocket();
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (_auth.isSignedIn) {
      _connectWebSocket();
      _refreshAll();
    } else {
      _disconnectWebSocket();
      setState(() {
        _devices = [];
        _commands = [];
        _products = [];
        _orders = [];
        _backups = [];
      });
    }
  }

  void _connectWebSocket() {
    _disconnectWebSocket();
    if (!_auth.isSignedIn) return;
    try {
      final channel = _api.connectStoreWebSocket();
      _wsChannel = channel;
      setState(() => _wsConnected = true);
      _wsSub = channel.stream.listen(
        (raw) {
          if (raw is! String || raw == 'pong') return;
          try {
            final msg = jsonDecode(raw);
            if (msg is! Map) return;
            final type = msg['type']?.toString();
            if (type == 'device_heartbeat' ||
                type == 'command_update' ||
                type == 'products_updated' ||
                type == 'orders_updated') {
              unawaited(_refreshAll(silent: true));
            }
          } catch (_) {}
        },
        onError: (_) {
          if (mounted) setState(() => _wsConnected = false);
        },
        onDone: () {
          if (mounted) setState(() => _wsConnected = false);
        },
      );
      _wsPingTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        try {
          _wsChannel?.sink.add('ping');
        } catch (_) {}
      });
    } catch (_) {
      if (mounted) setState(() => _wsConnected = false);
    }
  }

  void _disconnectWebSocket() {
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
        _api.queryOrders(limit: 200),
        _api.listBackups(),
      ]);

      final devices = results[0] as List<CloudDeviceInfo>;
      final products = results[1] as List<Product>;
      final orderRes = results[2] as ({List<Order> orders, CloudOrderSummary summary});
      final backups = results[3] as List<CloudBackupInfo>;

      String? selected = _selectedDeviceId;
      if (selected == null || !devices.any((d) => d.deviceId == selected)) {
        selected = devices.isNotEmpty ? devices.first.deviceId : null;
      }

      List<CloudCommandInfo> commands = [];
      Map<String, dynamic> cfg = {};
      int cfgRev = 0;
      List<Map<String, dynamic>> qrs = [];
      if (selected != null) {
        final devDetails = await Future.wait([
          _api.listCommands(selected, limit: 30),
          _api.getDeviceConfig(selected),
          _api.listDeviceQrs(selected),
        ]);
        commands = devDetails[0] as List<CloudCommandInfo>;
        final cfgRes = devDetails[1] as ({Map<String, dynamic> config, int rev});
        cfg = cfgRes.config;
        cfgRev = cfgRes.rev;
        final qrRes = devDetails[2] as ({int rev, List<Map<String, dynamic>> items});
        qrs = qrRes.items;

        for (final item in qrs) {
          final prov = item['provider']?.toString() ?? '';
          final key = '$selected:$prov:${item['sha256']}';
          if (prov.isNotEmpty && !_qrImageCache.containsKey(key)) {
            final bytes = await _api.fetchQrImageBytes(selected, prov);
            if (bytes != null && bytes.isNotEmpty) {
              _qrImageCache[key] = bytes;
            }
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _devices = devices;
        _selectedDeviceId = selected;
        _commands = commands;
        _products = products;
        _orders = orderRes.orders;
        _orderSummary = orderRes.summary;
        _deviceConfig = cfg;
        _deviceConfigRev = cfgRev;
        _deviceQrs = qrs;
        _backups = backups;
        _loading = false;
      });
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
      _toast('请在浏览器打开 $baseUrl 完成登录');
      return;
    }

    setState(() => _signingIn = true);
    try {
      final idToken = await launchWebOidcPopup(
        provider: provider,
        clientId: clientId,
        tenantId: tenantId,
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
        label: 'SecGo Web Console',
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
        title: const Text('配对新终端到云端'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: idCtrl,
              decoration: const InputDecoration(
                labelText: '设备 ID (deviceId)',
                hintText: '例如 kiosk-01 或 Kiosk 本机 UUID',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: labelCtrl,
              decoration: const InputDecoration(labelText: '终端名称'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('生成设备 Token')),
        ],
      ),
    );
    if (confirmed != true) return;
    final devId = idCtrl.text.trim();
    if (devId.isEmpty) {
      _toast('deviceId 不能为空');
      return;
    }

    try {
      final paired = await _api.pairDevice(deviceId: devId, label: labelCtrl.text.trim());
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
      await _refreshAll();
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
    Map<String, dynamic> payload = const {},
    bool forceImmediate = false,
    String? confirmMessage,
  }) async {
    final deviceId = _selectedDeviceId;
    if (deviceId == null) return;
    if (confirmMessage != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认远程操作'),
          content: Text(confirmMessage),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认执行')),
          ],
        ),
      );
      if (ok != true) return;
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
            ? '指令 [$type] 已通过 WebSocket 实时送达终端'
            : '指令 [$type] 已入队，终端下次心跳时自动执行',
      );
      await _refreshAll(silent: true);
    } catch (e) {
      _toast('发送指令失败：$e');
    }
  }

  // ==================== Product Actions ====================

  Future<void> _showProductEditor({Product? existing}) async {
    final barcodeCtrl = TextEditingController(text: existing?.barcode ?? '');
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final priceCtrl = TextEditingController(
      text: existing != null ? existing.price.toStringAsFixed(2) : '',
    );
    final stockCtrl = TextEditingController(
      text: existing?.stock != null ? '${existing!.stock}' : '',
    );
    final brandCtrl = TextEditingController(text: existing?.brand ?? '');
    final sizeCtrl = TextEditingController(text: existing?.size ?? '');
    final typeCtrl = TextEditingController(text: existing?.type ?? '');
    var lookingUp = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '新增云端商品' : '编辑云端商品'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: barcodeCtrl,
                        enabled: existing == null,
                        decoration: const InputDecoration(labelText: '条码'),
                      ),
                    ),
                    if (existing == null)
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
                                  if (hit.price > 0) priceCtrl.text = hit.price.toStringAsFixed(2);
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
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '商品名称')),
                TextField(
                  controller: priceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: '售价 (元)'),
                ),
                TextField(
                  controller: stockCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '库存（留空表示不追踪库存）'),
                ),
                TextField(controller: brandCtrl, decoration: const InputDecoration(labelText: '品牌')),
                TextField(controller: sizeCtrl, decoration: const InputDecoration(labelText: '规格')),
                TextField(controller: typeCtrl, decoration: const InputDecoration(labelText: '分类')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存并广播')),
          ],
        ),
      ),
    );
    if (saved != true) return;

    final barcode = barcodeCtrl.text.trim();
    final name = nameCtrl.text.trim();
    final price = double.tryParse(priceCtrl.text.trim());
    final stock = stockCtrl.text.trim().isEmpty ? null : int.tryParse(stockCtrl.text.trim());
    if (barcode.isEmpty || name.isEmpty || price == null || price < 0) {
      _toast('请填写合法的条码、名称与价格');
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final stockChanged = existing == null || existing.stock != stock;
    final product = Product(
      barcode: barcode,
      name: name,
      price: price,
      lastUpdated: now,
      metaUpdatedAt: now,
      stockUpdatedAt: stockChanged ? now : existing.stockUpdatedAt,
      brand: brandCtrl.text.trim().isEmpty ? null : brandCtrl.text.trim(),
      size: sizeCtrl.text.trim().isEmpty ? null : sizeCtrl.text.trim(),
      type: typeCtrl.text.trim().isEmpty ? null : typeCtrl.text.trim(),
      stock: stock,
      deleted: false,
    );

    try {
      await _api.syncProducts([product]);
      _toast('商品已保存并推送到门店终端');
      await _refreshAll(silent: true);
    } catch (e) {
      _toast('保存失败：$e');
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
        final overwrite = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('配置版本冲突 (409)'),
            content: Text('云端配置已更新到版本 r${res.rev}，是否强制覆盖？'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('放弃并刷新')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('强制覆盖')),
            ],
          ),
        );
        if (overwrite == true) {
          await _saveDeviceConfig(updated, force: true);
        } else {
          await _refreshAll(silent: true);
        }
        return;
      }
      setState(() {
        _deviceConfig = res.config;
        _deviceConfigRev = res.rev;
      });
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
      _toast('收款码 [$provider] 已上传到 R2 (r$rev) 并通知终端拉取');
      await _refreshAll(silent: true);
    } catch (e) {
      _toast('上传收款码失败：$e');
    }
  }

  Future<void> _showAdminAllowlistDialog() async {
    final emailCtrl = TextEditingController();
    var selectedProvider = 'all';
    var loading = true;
    String? err;
    var bootstrapGoogle = <String>[];
    var bootstrapMicrosoft = <String>[];
    var dynamicEntries = <({String provider, String email, String addedBy, int addedAt})>[];

    Future<void> reload(StateSetter setModalState) async {
      setModalState(() {
        loading = true;
        err = null;
      });
      try {
        final data = await _api.getAdminAllowlist();
        setModalState(() {
          bootstrapGoogle = data.bootstrapGoogle;
          bootstrapMicrosoft = data.bootstrapMicrosoft;
          dynamicEntries = data.dynamicEntries;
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
            return AlertDialog(
              title: const Text('管理员登录白名单'),
              content: SizedBox(
                width: 480,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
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
                            onPressed: loading
                                ? null
                                : () async {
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
                      if (err != null) ...[
                        const SizedBox(height: 8),
                        Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                      ],
                      const SizedBox(height: 16),
                      if (loading)
                        const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()))
                      else ...[
                        const Text('动态白名单（可随时增删）', style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 6),
                        if (dynamicEntries.isEmpty)
                          const Text('暂无动态添加的邮箱', style: TextStyle(color: Colors.grey, fontSize: 12))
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
                                trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline, color: Colors.red, size: 20),
                                  onPressed: () async {
                                    await _api.removeAdminAllowlistEmail(
                                      email: entry.email,
                                      provider: entry.provider,
                                    );
                                    await reload(setModalState);
                                  },
                                ),
                              )),
                        const Divider(height: 24),
                        const Text('系统保底管理员（防误删锁定，来自部署配置）',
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

  // ==================== Store Switcher ====================

  Future<void> _showSwitchStoreDialog() async {
    final ctrl = TextEditingController(text: _auth.storeId);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('切换门店 (Multi-Store)'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Store ID',
            hintText: '例如 default / store-a / store-b',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('切换')),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await _auth.switchStore(ctrl.text.trim());
    }
  }

  // ==================== Build ====================

  @override
  Widget build(BuildContext context) {
    if (!_auth.isSignedIn) {
      return _buildSignInScaffold(context);
    }

    final isWide = MediaQuery.sizeOf(context).width >= 900;
    final destinations = const [
      (icon: Icons.devices, label: '终端与远控'),
      (icon: Icons.inventory_2_outlined, label: '商品库'),
      (icon: Icons.receipt_long_outlined, label: '订单营收'),
      (icon: Icons.tune, label: '配置与收款码'),
      (icon: Icons.backup_outlined, label: '备份与时光机'),
    ];

    final body = _buildActiveTabBody(context);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Icon(Icons.cloud_done_outlined, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'SecGo Cloud · ${_auth.storeId}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          Chip(
            avatar: Icon(
              _wsConnected ? Icons.bolt : Icons.sync_disabled,
              size: 16,
              color: _wsConnected ? Colors.green : Colors.orange,
            ),
            label: Text(_wsConnected ? 'WS 实时' : 'WS 离线', style: const TextStyle(fontSize: 12)),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: '管理员登录白名单',
            icon: const Icon(Icons.admin_panel_settings_outlined),
            onPressed: _showAdminAllowlistDialog,
          ),
          IconButton(
            tooltip: '切换门店',
            icon: const Icon(Icons.store_mall_directory_outlined),
            onPressed: _showSwitchStoreDialog,
          ),
          IconButton(
            tooltip: '刷新数据',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refreshAll(),
          ),
          IconButton(
            tooltip: '退出云端登录',
            icon: const Icon(Icons.logout),
            onPressed: () => _auth.signOut(),
          ),
        ],
      ),
      body: isWide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _tabIndex,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (i) => setState(() => _tabIndex = i),
                  destinations: [
                    for (final d in destinations)
                      NavigationRailDestination(icon: Icon(d.icon), label: Text(d.label)),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            )
          : body,
      bottomNavigationBar: isWide
          ? null
          : NavigationBar(
              selectedIndex: _tabIndex,
              onDestinationSelected: (i) => setState(() => _tabIndex = i),
              destinations: [
                for (final d in destinations)
                  NavigationDestination(icon: Icon(d.icon), label: d.label),
              ],
            ),
    );
  }

  Widget _buildSignInScaffold(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.storefront_outlined, size: 56, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  'SecGo',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 32),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: _signingIn ? null : () => _signInWithProvider('google'),
                  icon: const Icon(Icons.g_mobiledata, size: 28),
                  label: const Text('使用 Google 登录'),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: _signingIn ? null : () => _signInWithProvider('microsoft'),
                  icon: const Icon(Icons.window, size: 20),
                  label: const Text('使用 Microsoft 登录'),
                ),
                if (_signingIn) ...[
                  const SizedBox(height: 20),
                  const Center(child: CircularProgressIndicator()),
                ],
              ],
            ),
          ),
        ),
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

  Widget _buildFleetTab(BuildContext context) {
    final selectedDevice = _devices.where((d) => d.deviceId == _selectedDeviceId).firstOrNull;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Text('门店终端 (${_devices.length})', style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            FilledButton.icon(
              onPressed: _showPairDeviceDialog,
              icon: const Icon(Icons.add_link),
              label: Text(
                widget.connectedLanDeviceId != null ? '配对/一键绑定局域网终端' : '配对新终端',
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_devices.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('当前门店尚未配对任何终端，请点击右上角「配对新终端」生成设备 Token。'),
            ),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: _devices.map((d) {
              final isSelected = d.deviceId == _selectedDeviceId;
              final tel = d.telemetry;
              final kioskVer = tel['kioskVersionName']?.toString() ?? '-';
              final supVer = tel['supervisorVersionName']?.toString() ?? '-';
              final freeMb = tel['dataFreeBytes'] is num
                  ? ((tel['dataFreeBytes'] as num).toDouble() / (1024 * 1024)).toStringAsFixed(0)
                  : '-';
              return SizedBox(
                width: 320,
                child: Card(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: isSelected ? Theme.of(context).colorScheme.primary : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      setState(() => _selectedDeviceId = d.deviceId);
                      _refreshAll(silent: true);
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                d.online ? Icons.check_circle : Icons.offline_bolt,
                                color: d.online ? Colors.green : Colors.grey,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  d.label.isEmpty ? d.deviceId : d.label,
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (d.wsConnected)
                                const Tooltip(
                                  message: 'Hibernation WebSocket 在线（亚秒级远控）',
                                  child: Icon(Icons.bolt, size: 18, color: Colors.amber),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text('ID: ${d.deviceId}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                          Text('Kiosk: $kioskVer · Supervisor: $supVer · 剩余: ${freeMb}MB',
                              style: const TextStyle(fontSize: 12)),
                          Text(
                            '配置 r${d.configRev} · 收款码 r${d.qrRev}',
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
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
                    '远程运维控制 · ${selectedDevice.label} (${selectedDevice.deviceId})',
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
                          confirmMessage: '确认安全重启终端？（有顾客结账时自动延后）',
                        ),
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('安全重启'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _sendRemoteCommand(
                          'reboot',
                          forceImmediate: true,
                          confirmMessage: '警告：强制立即重启将中断当前结账，确认继续？',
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
                      FilledButton.tonalIcon(
                        onPressed: () => _sendRemoteCommand('backup_now'),
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('立即云端备份'),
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
                          try {
                            await _api.revokeDevice(selectedDevice.deviceId);
                            _toast('已吊销终端凭据并断开连接');
                            await _refreshAll();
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
            final color = switch (c.status) {
              'succeeded' => Colors.green,
              'failed' || 'expired' => Colors.red,
              'running' => Colors.blue,
              _ => Colors.orange,
            };
            return Card(
              child: ListTile(
                leading: Icon(Icons.terminal, color: color),
                title: Text('${c.type} · ${c.status}'),
                subtitle: Text(
                  'ID: ${c.id} · ${DateFormat('MM-dd HH:mm:ss').format(DateTime.fromMillisecondsSinceEpoch(c.createdAt))}'
                  '${c.result != null ? '\n结果: ${jsonEncode(c.result)}' : ''}',
                ),
              ),
            );
          }),
        ],
      ],
    );
  }

  Widget _buildProductsTab(BuildContext context) {
    final q = _productSearch.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _products
        : _products
            .where((p) =>
                p.name.toLowerCase().contains(q) ||
                p.barcode.toLowerCase().contains(q) ||
                (p.brand?.toLowerCase().contains(q) ?? false))
            .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索条码 / 名称 / 品牌...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _productSearch = v),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: () => _showProductEditor(),
                icon: const Icon(Icons.add),
                label: const Text('新增商品'),
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('暂无商品'))
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (ctx, idx) {
                    final p = filtered[idx];
                    return ListTile(
                      title: Text(p.name),
                      subtitle: Text(
                        '条码: ${p.barcode} · 库存: ${p.stock?.toString() ?? '不限'}'
                        '${p.brand != null ? ' · ${p.brand}' : ''}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '¥${p.price.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          IconButton(
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _showProductEditor(existing: p),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, color: Colors.red),
                            onPressed: () async {
                              try {
                                await _api.deleteProduct(p.barcode);
                                _toast('已软删除 ${p.name}');
                                await _refreshAll(silent: true);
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

  Widget _buildOrdersTab(BuildContext context) {
    final fmt = NumberFormat.currency(symbol: '¥');
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              spacing: 24,
              runSpacing: 12,
              children: [
                _metric('实收总额', fmt.format(_orderSummary.totalRevenue), Colors.green),
                _metric('有效订单', '${_orderSummary.paidCount} 笔', Colors.blue),
                _metric('支付宝', fmt.format(_orderSummary.alipayRevenue), Colors.indigo),
                _metric('微信支付', fmt.format(_orderSummary.wechatRevenue), Colors.teal),
                _metric('人工确认', fmt.format(_orderSummary.manualRevenue), Colors.orange),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        ..._orders.map((o) {
          final dt = DateFormat('yyyy-MM-dd HH:mm:ss')
              .format(DateTime.fromMillisecondsSinceEpoch(o.timestamp));
          return Card(
            child: ListTile(
              leading: Icon(
                o.isPaid ? Icons.check_circle : Icons.pending_outlined,
                color: o.isPaid ? Colors.green : Colors.orange,
              ),
              title: Text('${fmt.format(o.totalAmount)} · ${o.status}'),
              subtitle: Text('单号: ${o.id} · $dt · ${o.items.length} 件商品'),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildConfigAndQrTab(BuildContext context) {
    final deviceId = _selectedDeviceId;
    if (deviceId == null) {
      return const Center(child: Text('请先在「终端与远控」中配对并选择一个终端'));
    }

    final storeNameCtrl = TextEditingController(text: _deviceConfig['storeName']?.toString() ?? '');
    final welcomeCtrl = TextEditingController(text: _deviceConfig['welcomeMessage']?.toString() ?? '');
    final bagPriceCtrl = TextEditingController(
      text: (_deviceConfig['bagPrice'] ?? 0.5).toString(),
    );
    final providers = ['alipay', 'wechat', 'default'];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('云端门店配置 ($deviceId · r$_deviceConfigRev)',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                TextField(
                  controller: storeNameCtrl,
                  decoration: const InputDecoration(labelText: '门店名称', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: welcomeCtrl,
                  decoration: const InputDecoration(labelText: '欢迎语', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: bagPriceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: '购物袋价格 (元)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () {
                    final next = Map<String, dynamic>.from(_deviceConfig)
                      ..['storeName'] = storeNameCtrl.text.trim()
                      ..['welcomeMessage'] = welcomeCtrl.text.trim()
                      ..['bagPrice'] = double.tryParse(bagPriceCtrl.text.trim()) ?? 0.5;
                    _saveDeviceConfig(next);
                  },
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存并实时下发'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text('云端收款码 (R2 存储 · 自动下发到终端)', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: providers.map((prov) {
            final meta = _deviceQrs.where((e) => e['provider'] == prov).firstOrNull;
            final cacheKey = '$deviceId:$prov:${meta?['sha256']}';
            final imgBytes = _qrImageCache[cacheKey];
            return SizedBox(
              width: 240,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      Text(prov.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 160,
                        child: imgBytes != null
                            ? Image.memory(imgBytes, fit: BoxFit.contain)
                            : const Center(child: Icon(Icons.qr_code_2, size: 64, color: Colors.grey)),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          FilledButton.tonal(
                            onPressed: () => _uploadQr(prov),
                            child: const Text('上传'),
                          ),
                          if (meta != null) ...[
                            const SizedBox(width: 8),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, color: Colors.red),
                              onPressed: () async {
                                await _api.deleteQrImage(deviceId, prov);
                                _toast('已删除 $prov 收款码');
                                await _refreshAll(silent: true);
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

  Widget _buildBackupsAndPitrTab(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('30 天云端时光机 (Durable Object SQLite PITR)',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                const Text('一键保存当前门店云端数据库书签，或按书签回滚误删的商品与配置。',
                    style: TextStyle(color: Colors.grey)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        try {
                          final bm = await _api.createPitrBookmark();
                          setState(() => _latestPitrBookmark = bm);
                          _toast('已获取 PITR 书签');
                        } catch (e) {
                          _toast('获取书签失败：$e');
                        }
                      },
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: const Text('记录当前书签'),
                    ),
                    if (_latestPitrBookmark != null && _latestPitrBookmark!.isNotEmpty)
                      OutlinedButton.icon(
                        onPressed: () async {
                          try {
                            await _api.restorePitr(bookmark: _latestPitrBookmark);
                            _toast('已回滚至书签并断开旧连接');
                            await _refreshAll();
                          } catch (e) {
                            _toast('回滚失败：$e');
                          }
                        },
                        icon: const Icon(Icons.history),
                        label: const Text('回滚到该书签'),
                      ),
                  ],
                ),
                if (_latestPitrBookmark != null) ...[
                  const SizedBox(height: 8),
                  SelectableText('书签: $_latestPitrBookmark', style: const TextStyle(fontSize: 12)),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Text('终端 SQLite R2 备份 (${_backups.length})',
                style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            if (_selectedDeviceId != null)
              FilledButton.icon(
                onPressed: () => _sendRemoteCommand('backup_now'),
                icon: const Icon(Icons.backup),
                label: const Text('通知终端立即备份'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ..._backups.map((b) {
          final dt = DateFormat('yyyy-MM-dd HH:mm:ss')
              .format(DateTime.fromMillisecondsSinceEpoch(b.createdAt));
          final kb = (b.sizeBytes / 1024).toStringAsFixed(1);
          return Card(
            child: ListTile(
              leading: const Icon(Icons.storage_outlined),
              title: Text('${b.deviceId} · ${kb}KB'),
              subtitle: Text('$dt · ID: ${b.id}'),
              trailing: Wrap(
                spacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () async {
                      try {
                        final signedUrl = await _api.getBackupSignedUrl(b.deviceId, b.id);
                        await Clipboard.setData(ClipboardData(text: signedUrl));
                        _toast('临时签名下载链接已复制（10 分钟有效）');
                      } catch (e) {
                        _toast('生成下载链接失败：$e');
                      }
                    },
                    child: const Text('复制下载链接'),
                  ),
                  FilledButton.tonal(
                    onPressed: () async {
                      try {
                        final signedUrl = await _api.getBackupSignedUrl(b.deviceId, b.id);
                        await _sendRemoteCommand(
                          'restore_backup',
                          payload: {'signedUrl': signedUrl, 'backupId': b.id},
                          confirmMessage: '确认让终端远程恢复备份 ${b.id}？',
                        );
                      } catch (e) {
                        _toast('远程恢复失败：$e');
                      }
                    },
                    child: const Text('远程恢复'),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _metric(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ],
    );
  }
}
