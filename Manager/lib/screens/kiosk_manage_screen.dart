import 'package:intl/intl.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/screens/kiosk_backup_screen.dart';
import 'package:manager/screens/kiosk_history_screen.dart';
import 'package:manager/screens/kiosk_ota_screen.dart';
import 'package:manager/screens/kiosk_store_config_screen.dart';
import 'package:manager/screens/qr_upload_screen.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:material_ui/material_ui.dart';

class KioskManageScreen extends StatefulWidget {
  final Kiosk kiosk;

  const KioskManageScreen({super.key, required this.kiosk});

  @override
  State<KioskManageScreen> createState() => _KioskManageScreenState();
}

class _KioskManageScreenState extends State<KioskManageScreen> {
  final KioskClientService _client = KioskClientService();

  late Kiosk _kiosk;
  Map<String, dynamic>? _diag;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _kiosk = widget.kiosk;
    _loadDiagnostics();
  }

  Future<void> _loadDiagnostics() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final diag = await _client.fetchDiagnostics(
      _kiosk.ip,
      _kiosk.port,
      _kiosk.pin,
    );
    if (!mounted) return;
    if (diag == null) {
      setState(() {
        _loading = false;
        _error = '无法连接收银机诊断接口（${_kiosk.ip}:${_kiosk.port}），请确认终端在线且已升级至最新版 Kiosk。';
      });
      return;
    }
    setState(() {
      _diag = diag;
      _loading = false;
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _runCommand(
    String command, {
    Map<String, dynamic>? params,
    String? successHint,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final res = await _client.sendAdminCommand(
      _kiosk.ip,
      _kiosk.port,
      _kiosk.pin,
      command,
      params: params,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (res.success) {
      _toast(successHint ?? res.message ?? '指令已下发');
      await _loadDiagnostics();
    } else {
      _toast('执行失败：${res.message ?? "未知错误"}');
    }
  }

  Future<void> _syncProducts() async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await _client.bidirectionalSync(
      _kiosk.ip,
      _kiosk.port,
      _kiosk.pin,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(ok ? '双向商品同步已完成' : '同步失败，请检查网络');
    if (ok) await _loadDiagnostics();
  }

  Future<void> _changePinDialog() async {
    final newPinCtrl = TextEditingController();
    final confirmPinCtrl = TextEditingController();
    String? formError;

    final confirmedPin = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('远程修改收银机 PIN 码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '修改后将同步更新收银机鉴权与本机已保存的配对 PIN 码。',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: newPinCtrl,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: '新 PIN 码（4–6 位数字）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: confirmPinCtrl,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: '确认新 PIN 码',
                  border: OutlineInputBorder(),
                ),
              ),
              if (formError != null) ...[
                const SizedBox(height: 6),
                Text(
                  formError!,
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final p1 = newPinCtrl.text.trim();
                final p2 = confirmPinCtrl.text.trim();
                if (!RegExp(r'^[0-9]{4,6}$').hasMatch(p1)) {
                  setDialogState(() => formError = 'PIN 码必须为 4–6 位纯数字');
                  return;
                }
                if (p1 != p2) {
                  setDialogState(() => formError = '两次输入的 PIN 码不一致');
                  return;
                }
                Navigator.pop(ctx, p1);
              },
              child: const Text('确认修改'),
            ),
          ],
        ),
      ),
    );

    if (confirmedPin == null || !mounted) return;
    setState(() => _busy = true);
    final res = await _client.updateAdminPin(
      _kiosk.ip,
      _kiosk.port,
      _kiosk.pin,
      confirmedPin,
    );
    if (!mounted) return;

    if (res.success) {
      final updatedKiosk = Kiosk(
        id: _kiosk.id,
        deviceId: _kiosk.deviceId,
        ip: _kiosk.ip,
        port: _kiosk.port,
        pin: confirmedPin,
        name: _kiosk.name,
        lastSynced: DateTime.now().millisecondsSinceEpoch,
      );
      if (_kiosk.id != null) {
        await DatabaseHelper.instance.updateKiosk(updatedKiosk);
      }
      _kiosk = updatedKiosk;
      await KioskConnectionService().refresh();
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('收银机 PIN 码已更新，Manager 配对信息已自动同步');
      await _loadDiagnostics();
    } else {
      setState(() => _busy = false);
      _toast('修改失败：${res.message ?? ""}');
    }
  }

  Future<void> _pickRemoteHomeApp() async {
    if (_busy) return;
    setState(() => _busy = true);
    final res = await _client.sendAdminCommand(
      _kiosk.ip,
      _kiosk.port,
      _kiosk.pin,
      'list_apps',
    );
    if (!mounted) return;
    setState(() => _busy = false);

    if (!res.success) {
      _toast('获取终端应用列表失败：${res.message ?? ""}');
      return;
    }

    final rawApps = (res.data['apps'] as List?) ?? const [];
    final apps = rawApps
        .whereType<Map>()
        .map((e) => Map<String, String>.from(
              e.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')),
            ))
        .toList();

    final cfg = _diag?['config'] is Map
        ? Map<String, dynamic>.from(_diag!['config'] as Map)
        : const <String, dynamic>{};
    final currentPkg = cfg['homeAppPackage']?.toString();

    final picked = await showDialog<Map<String, String>?>(
      context: context,
      builder: (ctx) {
        var query = '';
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final filtered = query.isEmpty
                ? apps
                : apps.where((a) {
                    final q = query.toLowerCase();
                    return (a['label'] ?? '').toLowerCase().contains(q) ||
                        (a['packageName'] ?? '').toLowerCase().contains(q);
                  }).toList();

            return AlertDialog(
              title: const Text('选择收银机退出后的首页应用'),
              content: SizedBox(
                width: 400,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        hintText: '搜索应用名称或包名',
                        prefixIcon: Icon(Icons.search),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setDialogState(() => query = v.trim()),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length + 1,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return ListTile(
                              leading: const Icon(Icons.home_outlined),
                              title: const Text('系统默认桌面启动器'),
                              trailing: currentPkg == null || currentPkg.isEmpty
                                  ? const Icon(Icons.check)
                                  : null,
                              onTap: () => Navigator.pop(
                                ctx,
                                {'packageName': '', 'label': ''},
                              ),
                            );
                          }
                          final app = filtered[index - 1];
                          final pkg = app['packageName'] ?? '';
                          final label = app['label'] ?? pkg;
                          return ListTile(
                            title: Text(label),
                            subtitle: Text(pkg, style: const TextStyle(fontSize: 12)),
                            trailing: currentPkg == pkg
                                ? const Icon(Icons.check)
                                : null,
                            onTap: () => Navigator.pop(
                              ctx,
                              {'packageName': pkg, 'label': label},
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
              ],
            );
          },
        );
      },
    );

    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    final saveRes = await _client.updateStoreConfig(
      _kiosk.ip,
      _kiosk.port,
      _kiosk.pin,
      {
        'homeAppPackage': picked['packageName'] ?? '',
        'homeAppLabel': picked['label'] ?? '',
      },
    );
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(saveRes.success ? '首页应用目标已下发至收银机' : '下发失败：${saveRes.message ?? ""}');
    if (saveRes.success) await _loadDiagnostics();
  }

  Future<void> _openNotificationDiagnosticsDialog() async {
    Map<String, dynamic>? snapshot;
    var loading = true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> load() async {
            setDialogState(() => loading = true);
            final data = await _client.fetchNotificationDiagnostics(
              _kiosk.ip,
              _kiosk.port,
              _kiosk.pin,
            );
            if (ctx.mounted) {
              setDialogState(() {
                snapshot = data;
                loading = false;
              });
            }
          }

          if (loading && snapshot == null) {
            Future.microtask(load);
          }

          Widget buildProviderSection(
            String title,
            Color accent,
            Map<String, dynamic>? state,
            Map<String, dynamic>? latest,
            Map<String, dynamic>? paymentLatest,
          ) {
            final enabled = state?['enabled'] == true;
            String formatTs(dynamic ms) {
              if (ms is num && ms > 0) {
                return DateFormat('MM-dd HH:mm:ss')
                    .format(DateTime.fromMillisecondsSinceEpoch(ms.toInt()));
              }
              return '暂无记录';
            }

            String maskSensitive(String raw) {
              if (raw.isEmpty) return raw;
              if (raw.length <= 4) return '****';
              return '${raw.substring(0, 2)}***${raw.substring(raw.length - 2)}';
            }

            String describeNotif(Map<String, dynamic>? n) {
              if (n == null) return '暂无捕获记录';
              final titleText = (n['title'] ?? '').toString().trim();
              final bodyText = (n['text'] ?? n['bigText'] ?? '').toString().trim();
              final amount = n['amount'] ?? n['parsedAmount'];
              final ts = formatTs(n['postTime'] ?? n['timestampMs'] ?? n['receivedAtMs']);
              final parts = <String>[
                if (titleText.isNotEmpty) '标题：${maskSensitive(titleText)}',
                if (bodyText.isNotEmpty) '内容：${maskSensitive(bodyText)}（已脱敏）',
                if (amount != null) '解析金额：¥$amount',
                '时间：$ts',
              ];
              return parts.join('\n');
            }

            return Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: accent.withValues(alpha: 0.35)),
                color: accent.withValues(alpha: 0.05),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        enabled ? Icons.check_circle : Icons.error_outline,
                        color: enabled ? Colors.green : Colors.orange,
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const Spacer(),
                      Text(
                        enabled ? '监听已开启' : '未授权监听',
                        style: TextStyle(
                          fontSize: 12,
                          color: enabled ? Colors.green.shade700 : Colors.orange.shade800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '最近一条收款解析通知：',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    describeNotif(paymentLatest),
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '最近一条原始通知：',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    describeNotif(latest),
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            );
          }

          return AlertDialog(
            title: const Text('收款到账监听实时诊断'),
            content: SizedBox(
              width: 460,
              child: loading && snapshot == null
                  ? const SizedBox(
                      height: 120,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '可向收银机收款码转账 ¥0.01，然后点击下方“刷新测试”，即可核对支付宝 / 微信收款通知是否正常到达与解析。',
                            style: TextStyle(fontSize: 12, color: Colors.black54),
                          ),
                          const SizedBox(height: 12),
                          buildProviderSection(
                            '支付宝收款监听',
                            const Color(0xFF1677FF),
                            snapshot?['alipayState'] as Map<String, dynamic>?,
                            snapshot?['alipayLatest'] as Map<String, dynamic>?,
                            snapshot?['alipayPaymentLatest'] as Map<String, dynamic>?,
                          ),
                          const SizedBox(height: 10),
                          buildProviderSection(
                            '微信收款监听',
                            const Color(0xFF07C160),
                            snapshot?['wechatState'] as Map<String, dynamic>?,
                            snapshot?['wechatLatest'] as Map<String, dynamic>?,
                            snapshot?['wechatPaymentLatest'] as Map<String, dynamic>?,
                          ),
                        ],
                      ),
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await _runCommand(
                    'open_notification_settings',
                    successHint: '已在收银机端打开系统通知监听权限页',
                  );
                },
                icon: const Icon(Icons.notifications_active_outlined, size: 16),
                label: const Text('打开终端权限页'),
              ),
              FilledButton.icon(
                onPressed: loading ? null : load,
                icon: loading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 16),
                label: const Text('刷新测试'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmRemoteOpenLauncher() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认远程切回桌面？'),
        content: const Text('收银机将退出前台收银界面并暂停 Watchdog 守护 15 分钟以便运维。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('确认切回桌面'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _runCommand(
        'open_launcher',
        successHint: '已指令收银机切回桌面并暂停守护 15 分钟',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final currency = NumberFormat.currency(symbol: '¥');
    final device = (_diag?['device'] as Map?) ?? const {};
    final inventory = (_diag?['inventory'] as Map?) ?? const {};
    final today = (_diag?['today'] as Map?) ?? const {};
    final payment = (_diag?['payment'] as Map?) ?? const {};
    final notifications = (_diag?['notifications'] as Map?) ?? const {};
    final network = (_diag?['network'] as Map?) ?? const {};
    final ota = (_diag?['ota'] as Map?) ?? const {};
    final supOta = (ota['supervisor'] as Map?) ?? const {};
    final ownVer = (ota['kioskOwnVersion'] as Map?) ?? const {};
    final sysOta = (supOta['systemOta'] as Map?) ??
        (ota['systemOta'] as Map?) ??
        const {};
    final config = (_diag?['config'] as Map?) ?? const {};

    final storeName = (device['store_name'] ?? _kiosk.name ?? _kiosk.ip).toString();
    final kioskId = (device['kiosk_id'] ?? '-').toString();
    final apiVer = (_diag?['api_version'] ?? '-').toString();
    final skuCount = (inventory['sku_count'] as num?)?.toInt() ?? 0;
    final nbCount = (inventory['no_barcode_count'] as num?)?.toInt() ?? 0;
    final todayOrders = (today['paid_order_count'] as num?)?.toInt() ?? 0;
    final todayRevenue = (today['revenue'] as num?)?.toDouble() ?? 0.0;
    final qrProviders =
        ((payment['configured_providers'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList();
    final hasPendingPay = payment['has_pending_payment'] == true;
    final notifEnabled = notifications['listener_enabled'] == true;
    final themeMode = (config['themeMode'] ?? 'light').toString();
    final scanMode = (config['scanMode'] ?? 'usb_hid').toString();
    final standbyDim = config['standbyDimEnabled'] != false;
    final homeAppLabel =
        config['homeAppLabel']?.toString().trim().isNotEmpty == true
            ? config['homeAppLabel'].toString()
            : (config['homeAppPackage']?.toString().trim().isNotEmpty == true
                ? config['homeAppPackage'].toString()
                : '系统默认桌面');

    final verName = ownVer['versionName'] ?? supOta['kioskVersionName'];
    final verCode = ownVer['versionCode'] ?? supOta['kioskVersionCode'];
    final kioskVer = verName != null ? 'v$verName (${verCode ?? '-'})' : '-';
    final romInc = sysOta['currentIncremental']?.toString().trim() ?? '';
    final romVer = romInc.isNotEmpty
        ? romInc
        : (sysOta['currentRomVersion'] ?? '-').toString();
    final sysOtaReady = sysOta['state'] == 'ready_for_install';

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('终端控制中心 · $storeName', style: const TextStyle(fontSize: 16)),
            Text(
              'UNIT $kioskId · ${_kiosk.ip}:${_kiosk.port} · API v$apiVer',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading || _busy ? null : _loadDiagnostics,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off, size: 48, color: Colors.orange),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _loadDiagnostics,
                          child: const Text('重新连接'),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadDiagnostics,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 880),
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                    children: [
                      if (_busy) const LinearProgressIndicator(),

                      // Live Telemetry Card
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '实时运行状态',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Chip(
                                    visualDensity: VisualDensity.compact,
                                    avatar: const Icon(
                                      Icons.circle,
                                      size: 10,
                                      color: Colors.green,
                                    ),
                                    label: const Text('在线'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceAround,
                                children: [
                                  _metricCol('本地商品', '$skuCount', sub: '无条码 $nbCount'),
                                  _metricCol('今日核销', '$todayOrders 笔', sub: currency.format(todayRevenue)),
                                  _metricCol(
                                    '收款渠道',
                                    qrProviders.isEmpty ? '未配置' : '${qrProviders.length} 个',
                                    sub: qrProviders.isEmpty ? '需上传' : qrProviders.join('/'),
                                  ),
                                ],
                              ),
                              const Divider(height: 24),
                              _infoLine(
                                '自动收款通知监听',
                                notifEnabled ? '已授权运行' : '未授权（无法自动核销）',
                                valueColor: notifEnabled ? Colors.green : Colors.orange.shade800,
                                actionLabel: notifEnabled ? null : '去收银机授权',
                                onAction: notifEnabled
                                    ? null
                                    : () => _runCommand(
                                          'open_notification_settings',
                                          successHint: '已在收银机屏幕上打开通知授权设置页',
                                        ),
                              ),
                              const SizedBox(height: 6),
                              _infoLine(
                                '显示与扫码',
                                '${themeMode == 'dark' ? '深色' : themeMode == 'system' ? '跟随系统' : '亮白'} · '
                                    '${standbyDim ? '待机降亮度开' : '待机降亮度关'} · '
                                    '${scanMode == 'camera' ? '外接摄像头' : scanMode == 'manual_only' ? '仅触屏' : 'USB扫码枪'}',
                              ),
                              const SizedBox(height: 6),
                              _infoLine(
                                '网络与版本',
                                'Kiosk $kioskVer · ROM $romVer'
                                    '${network['hotspot_enabled'] == true ? ' · 热点已开' : ''}',
                              ),
                              if (sysOtaReady) ...[
                                const SizedBox(height: 10),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.green.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: Colors.green),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.system_update, color: Colors.green, size: 18),
                                      const SizedBox(width: 8),
                                      const Expanded(
                                        child: Text(
                                          '系统固件已下载并校验通过，可前往 OTA 页面确认升级',
                                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () => Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => KioskOtaScreen(kiosk: _kiosk),
                                          ),
                                        ).then((_) => _loadDiagnostics()),
                                        child: const Text('去升级'),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Remote Configuration & Business Operations
                      Card(
                        child: Column(
                          children: [
                            ListTile(
                              leading: const Icon(Icons.storefront_outlined),
                              title: const Text('门店、显示与收银配置'),
                              subtitle: const Text('店名、主题（亮白/深色）、待机降亮度、扫码方式、购物袋'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () async {
                                final changed = await Navigator.push<bool>(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => KioskStoreConfigScreen(kiosk: _kiosk),
                                  ),
                                );
                                if (changed == true) _loadDiagnostics();
                              },
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.qr_code_2),
                              title: const Text('微信 / 支付宝收款码管理'),
                              subtitle: Text(
                                qrProviders.isEmpty
                                    ? '尚未上传收款码'
                                    : '已配置：${qrProviders.join(" / ")}',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => QrUploadScreen(kiosk: _kiosk),
                                ),
                              ).then((_) => _loadDiagnostics()),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.sync),
                              title: const Text('立即双向同步商品库'),
                              subtitle: const Text('将手机端商品与价格同步至收银机'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _busy ? null : _syncProducts,
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.backup_outlined),
                              title: const Text('数据备份与恢复'),
                              subtitle: const Text('导出或恢复 SQLite 商品、配置与收款码（保留订单）'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskBackupScreen(kiosk: _kiosk),
                                ),
                              ).then((_) => _loadDiagnostics()),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.system_update_alt),
                              title: const Text('OTA 升级与双端守护'),
                              subtitle: const Text('OTA 源配置、立即检查、局域网推包与系统重启升级'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskOtaScreen(kiosk: _kiosk),
                                ),
                              ).then((_) => _loadDiagnostics()),
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.receipt_long_outlined),
                              title: const Text('订单流水与经营报表'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskHistoryScreen(kiosk: _kiosk),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Remote Security & Maintenance Commands
                      Card(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
                              child: Text(
                                '远程安全与运维指令',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            ListTile(
                              leading: const Icon(Icons.pin_outlined),
                              title: const Text('修改收银机管理员 PIN 码'),
                              subtitle: const Text('远端下发新 PIN 并自动同步更新本机配对信息'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _busy ? null : _changePinDialog,
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const Icon(Icons.apps_outlined),
                              title: const Text('收银机退出后的首页应用'),
                              subtitle: Text('当前目标：$homeAppLabel'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _busy ? null : _pickRemoteHomeApp,
                            ),
                            const Divider(height: 1),
                            Padding(
                              padding: const EdgeInsets.all(14),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: _busy ? null : _openNotificationDiagnosticsDialog,
                                    icon: const Icon(Icons.notifications_active_outlined, size: 18),
                                    label: const Text('收款监听诊断'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _busy
                                        ? null
                                        : () => _runCommand(
                                              'wake_supervisor',
                                              successHint: '已唤醒 Supervisor 守护',
                                            ),
                                    icon: const Icon(Icons.shield_outlined, size: 18),
                                    label: const Text('唤醒守护'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _busy
                                        ? null
                                        : () => _runCommand(
                                              'pause_watchdog',
                                              params: {'minutes': 15},
                                              successHint: '已暂停守护 15 分钟',
                                            ),
                                    icon: const Icon(Icons.pause_circle_outline, size: 18),
                                    label: const Text('暂停守护 15 分钟'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _busy
                                        ? null
                                        : () => _runCommand(
                                              'resume_watchdog',
                                              successHint: '已恢复守护',
                                            ),
                                    icon: const Icon(Icons.play_circle_outline, size: 18),
                                    label: const Text('恢复守护'),
                                  ),
                                  if (hasPendingPay)
                                    OutlinedButton.icon(
                                      onPressed: _busy
                                          ? null
                                          : () => _runCommand(
                                                'clear_pending_payment',
                                                successHint: '已清除异常挂起的待支付状态',
                                              ),
                                      icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                                      label: const Text('清除挂起支付'),
                                    ),
                                  OutlinedButton.icon(
                                    onPressed: _busy ? null : _confirmRemoteOpenLauncher,
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.red,
                                    ),
                                    icon: const Icon(Icons.exit_to_app, size: 18),
                                    label: const Text('远程切回桌面'),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _metricCol(String label, String value, {String? sub}) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        if (sub != null)
          Text(sub, style: const TextStyle(fontSize: 11, color: Colors.grey)),
      ],
    );
  }

  Widget _infoLine(
    String label,
    String value, {
    Color? valueColor,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Row(
      children: [
        Text(
          '$label：',
          style: const TextStyle(fontSize: 13, color: Colors.grey),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: valueColor,
            ),
          ),
        ),
        if (actionLabel != null && onAction != null)
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: Text(actionLabel),
          ),
      ],
    );
  }
}
