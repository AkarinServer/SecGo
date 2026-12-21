import 'package:intl/intl.dart';
import 'package:manager/config/store_config.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/screens/cloud_console_screen.dart';
import 'package:manager/screens/kiosk_backup_screen.dart';
import 'package:manager/screens/kiosk_history_screen.dart';
import 'package:manager/screens/kiosk_manage_screen.dart';
import 'package:manager/screens/kiosk_ota_screen.dart';
import 'package:manager/screens/kiosk_store_config_screen.dart';
import 'package:manager/screens/product_list_screen.dart';
import 'package:manager/screens/qr_upload_screen.dart';
import 'package:manager/screens/sync_kiosk_screen.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/cloud_local_sync_service.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:manager/widgets/kiosk_drawer.dart';
import 'package:material_ui/material_ui.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final KioskConnectionService _connectionService = KioskConnectionService();
  final KioskClientService _kioskClient = KioskClientService();

  int _productCount = 0;
  int _lowStockCount = 0;
  int _todayOrderCount = 0;
  double _todayRevenue = 0;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _connectionService.startMonitoring();
    _connectionService.addListener(_onConnectionChanged);
    CloudAuthService.instance.addListener(_onConnectionChanged);
    _loadSummary();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChanged);
    CloudAuthService.instance.removeListener(_onConnectionChanged);
    _connectionService.stopMonitoring();
    super.dispose();
  }

  void _onConnectionChanged() {
    if (mounted) {
      _loadSummary();
    }
  }

  Future<void> _loadSummary() async {
    try {
      final products = await DatabaseHelper.instance.getAllProducts();
      final lowStock = products.where((p) => p.stock != null && p.stock! <= 5).length;

      final connected = _connectionService.connectedKiosk;
      if (connected != null) {
        final remoteOrders = await _kioskClient.fetchOrders(
          connected.ip,
          connected.port,
          connected.pin,
        );
        if (remoteOrders != null) {
          final key = (connected.deviceId != null && connected.deviceId!.isNotEmpty)
              ? connected.deviceId!
              : (connected.id != null ? 'kiosk_${connected.id}' : connected.ip);
          await DatabaseHelper.instance.cacheOrdersForKiosk(key, remoteOrders);
        }
      } else if (CloudAuthService.instance.isSignedIn) {
        await CloudLocalSyncService.instance.syncOrdersFromCloud();
      }

      final cachedOrders = await DatabaseHelper.instance.getCachedOrders();
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);
      final todayPaid = cachedOrders.where((o) {
        if (!o.isPaid) return false;
        final dt = DateTime.fromMillisecondsSinceEpoch(o.timestamp);
        return !dt.isBefore(todayStart);
      }).toList();

      if (!mounted) return;
      setState(() {
        _productCount = products.length;
        _lowStockCount = lowStock;
        _todayOrderCount = todayPaid.length;
        _todayRevenue = todayPaid.fold<double>(0, (s, o) => s + o.totalAmount);
      });
    } catch (e) {
      debugPrint('HomeScreen _loadSummary failed: $e');
    }
  }

  Future<void> _syncNow() async {
    final kiosk = _connectionService.connectedKiosk;
    final cloudSignedIn = CloudAuthService.instance.isSignedIn;
    if ((kiosk == null && !cloudSignedIn) || _syncing) return;
    setState(() => _syncing = true);
    var lanOk = false;
    var cloudOk = false;
    try {
      if (kiosk != null) {
        lanOk = await _kioskClient.bidirectionalSync(kiosk.ip, kiosk.port, kiosk.pin);
      }
      if (cloudSignedIn) {
        cloudOk = await CloudLocalSyncService.instance.syncCatalogWithCloud();
        await CloudLocalSyncService.instance.syncOrdersFromCloud();
      }
      await _loadSummary();
    } catch (e) {
      debugPrint('HomeScreen _syncNow failed: $e');
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
      }
    }
    if (!mounted) return;
    final parts = <String>[];
    if (kiosk != null) parts.add(lanOk ? '局域网收银机同步成功' : '局域网同步失败');
    if (cloudSignedIn) parts.add(cloudOk ? '云端同步成功' : '云端同步失败');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(parts.join(' · '))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currencyFormat = NumberFormat.currency(symbol: '¥');

    return AnimatedBuilder(
      animation: Listenable.merge([_connectionService, CloudAuthService.instance]),
      builder: (context, _) {
        final l10n = AppLocalizations.of(context)!;
        final connectedKiosk = _connectionService.connectedKiosk;
        final isConnected = connectedKiosk != null;
        final isCloudSignedIn = CloudAuthService.instance.isSignedIn;
        final storeName = (connectedKiosk?.name?.trim().isNotEmpty == true)
            ? connectedKiosk!.name!.trim()
            : StoreConfig.storeName;
        final theme = Theme.of(context);

        final isWideDesktop = MediaQuery.sizeOf(context).width >= 860;

        final workbenchBody = RefreshIndicator(
          onRefresh: () async {
            await _connectionService.refresh();
            await _loadSummary();
          },
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: ListView(
                padding: EdgeInsets.all(isWideDesktop ? 24 : 16),
                children: [
                  // Connection & Today Summary Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                isConnected
                                    ? Icons.check_circle
                                    : (isCloudSignedIn ? Icons.cloud_done : Icons.cloud_off),
                                color: isConnected
                                    ? Colors.green
                                    : (isCloudSignedIn ? Colors.blue : Colors.orange),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  isConnected
                                      ? '局域网终端：${connectedKiosk.name ?? connectedKiosk.ip}:${connectedKiosk.port}'
                                          '${isCloudSignedIn ? " · 云端已登录 (${CloudAuthService.instance.storeId})" : ""}'
                                      : (isCloudSignedIn
                                          ? '云端在线：${CloudAuthService.instance.storeId}（外出也可扫码录入并实时同步门店）'
                                          : '未连接收银机（离线模式下仍可管理商品与查看缓存账单）'),
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                              if (isConnected) ...[
                                OutlinedButton.icon(
                                  onPressed: () async {
                                    await Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => KioskStoreConfigScreen(
                                          kiosk: connectedKiosk,
                                        ),
                                      ),
                                    );
                                    await _connectionService.refresh();
                                    await _loadSummary();
                                  },
                                  icon: const Icon(Icons.storefront_outlined, size: 17),
                                  label: const Text('门店配置'),
                                ),
                                const SizedBox(width: 8),
                              ],
                              if (isConnected || isCloudSignedIn)
                                FilledButton.tonalIcon(
                                  onPressed: _syncing ? null : _syncNow,
                                  icon: _syncing
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.sync, size: 18),
                                  label: Text(isConnected ? '同步' : '云端同步'),
                                )
                              else
                                FilledButton.tonal(
                                  onPressed: () async {
                                    await Navigator.push(
                                      context,
                                      MaterialPageRoute(builder: (_) => const SyncKioskScreen()),
                                    );
                                    await _connectionService.refresh();
                                    await _loadSummary();
                                  },
                                  child: const Text('局域网配对'),
                                ),
                            ],
                          ),
                          const Divider(height: 20),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              _StatBadge(
                                label: '今日实收',
                                value: currencyFormat.format(_todayRevenue),
                                color: Colors.green,
                              ),
                              _StatBadge(
                                label: '今日有效单',
                                value: '$_todayOrderCount 笔',
                                color: Colors.blue,
                              ),
                              _StatBadge(
                                label: '在售商品',
                                value: '$_productCount 件',
                                color: Colors.deepPurple,
                              ),
                              if (_lowStockCount > 0)
                                _StatBadge(
                                  label: '低库存预警',
                                  value: '$_lowStockCount',
                                  color: Colors.orange,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  GridView.count(
                    crossAxisCount: isWideDesktop ? 3 : 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: isWideDesktop ? 1.65 : 1.45,
                    children: [
                    _WorkbenchTile(
                      icon: Icons.inventory_2_outlined,
                      label: l10n.addProduct,
                      subtitle: '支持离线增删改与分类',
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => const ProductListScreen()),
                        );
                        _loadSummary();
                      },
                    ),
                    _WorkbenchTile(
                      icon: Icons.bar_chart_outlined,
                      label: '经营报表与账单',
                      subtitle: '日/周/月汇总与 CSV',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => KioskHistoryScreen(kiosk: connectedKiosk),
                        ),
                      ),
                    ),
                    _WorkbenchTile(
                      icon: Icons.qr_code_2,
                      label: l10n.uploadQr,
                      subtitle: isConnected ? '更新微信/支付宝收款码' : '需连接收银机',
                      onTap: isConnected
                          ? () => Navigator.push(
                                context,
                                MaterialPageRoute(builder: (_) => const QrUploadScreen()),
                              )
                          : null,
                    ),
                    _WorkbenchTile(
                      icon: Icons.dashboard_customize_outlined,
                      label: '终端控制中心',
                      subtitle: isConnected ? '诊断/改PIN/主题/远程运维' : '需连接收银机',
                      onTap: isConnected
                          ? () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskManageScreen(kiosk: connectedKiosk),
                                ),
                              ).then((_) async {
                                await _connectionService.refresh();
                                await _loadSummary();
                              })
                          : null,
                    ),
                    _WorkbenchTile(
                      icon: Icons.backup_outlined,
                      label: l10n.backupRestore,
                      subtitle: isConnected ? '备份/导入恢复/导出 .db' : '需连接收银机',
                      onTap: isConnected
                          ? () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskBackupScreen(kiosk: connectedKiosk),
                                ),
                              ).then((_) => _loadSummary())
                          : null,
                    ),
                    _WorkbenchTile(
                      icon: Icons.cloud_outlined,
                      label: 'Cloudflare 云端后台',
                      subtitle: CloudAuthService.instance.isSignedIn
                          ? '已登录 · ${CloudAuthService.instance.storeId}'
                          : '远程监控/重启/多门店管理',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => CloudConsoleScreen(
                            connectedLanDeviceId: connectedKiosk?.deviceId,
                            connectedLanLabel: connectedKiosk?.name,
                            onProvisionLanKiosk: connectedKiosk == null
                                ? null
                                : ({
                                    required baseUrl,
                                    required storeId,
                                    required deviceId,
                                    required deviceToken,
                                  }) => _kioskClient.configureCloudPairing(
                                    ip: connectedKiosk.ip,
                                    port: connectedKiosk.port,
                                    pin: connectedKiosk.pin,
                                    enabled: true,
                                    baseUrl: baseUrl,
                                    storeId: storeId,
                                    deviceToken: deviceToken,
                                  ),
                          ),
                        ),
                      ).then((_) => _loadSummary()),
                    ),
                    _WorkbenchTile(
                      icon: Icons.system_update,
                      label: 'OTA 升级管理',
                      subtitle: isConnected ? '选本地包直推与远端检查' : '需连接收银机',
                      onTap: isConnected
                          ? () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskOtaScreen(kiosk: connectedKiosk),
                                ),
                              )
                          : null,
                    ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.appTitle, style: theme.textTheme.titleMedium),
                Text(
                  storeName,
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: '刷新工作台数据',
                onPressed: () {
                  _connectionService.refresh();
                  _loadSummary();
                },
              ),
            ],
          ),
          drawer: isWideDesktop ? null : const KioskDrawer(),
          body: isWideDesktop
              ? Row(
                  children: [
                    const SizedBox(
                      width: 280,
                      child: KioskDrawer(embedded: true),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: workbenchBody),
                  ],
                )
              : workbenchBody,
        );
      },
    );
  }
}

class _StatBadge extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatBadge({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color),
        ),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ],
    );
  }
}

class _WorkbenchTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final VoidCallback? onTap;

  const _WorkbenchTile({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 32,
                color: enabled ? colors.primary : colors.onSurface.withValues(alpha: 0.35),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: enabled ? colors.onSurface : colors.onSurface.withValues(alpha: 0.4),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: colors.onSurfaceVariant.withValues(alpha: enabled ? 0.9 : 0.45),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
