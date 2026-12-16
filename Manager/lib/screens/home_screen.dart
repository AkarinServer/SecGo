import 'package:intl/intl.dart';
import 'package:manager/config/store_config.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/screens/kiosk_backup_screen.dart';
import 'package:manager/screens/kiosk_history_screen.dart';
import 'package:manager/screens/kiosk_ota_screen.dart';
import 'package:manager/screens/kiosk_store_config_screen.dart';
import 'package:manager/screens/product_list_screen.dart';
import 'package:manager/screens/qr_upload_screen.dart';
import 'package:manager/screens/sync_kiosk_screen.dart';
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
    _loadSummary();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChanged);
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
    } catch (_) {}
  }

  Future<void> _syncNow() async {
    final kiosk = _connectionService.connectedKiosk;
    if (kiosk == null || _syncing) return;
    setState(() => _syncing = true);
    final ok = await _kioskClient.bidirectionalSync(kiosk.ip, kiosk.port, kiosk.pin);
    await _loadSummary();
    if (!mounted) return;
    setState(() => _syncing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '已与收银机完成双向同步' : '同步失败，请检查网络连接')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currencyFormat = NumberFormat.currency(symbol: '¥');

    return AnimatedBuilder(
      animation: _connectionService,
      builder: (context, _) {
        final l10n = AppLocalizations.of(context)!;
        final connectedKiosk = _connectionService.connectedKiosk;
        final isConnected = connectedKiosk != null;
        final storeName = StoreConfig.storeName;
        final theme = Theme.of(context);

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
          drawer: const KioskDrawer(),
          body: RefreshIndicator(
            onRefresh: () async {
              await _connectionService.refresh();
              await _loadSummary();
            },
            child: ListView(
              padding: const EdgeInsets.all(16),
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
                              isConnected ? Icons.check_circle : Icons.cloud_off,
                              color: isConnected ? Colors.green : Colors.orange,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                isConnected
                                    ? '已连接终端：${connectedKiosk.name ?? connectedKiosk.ip}:${connectedKiosk.port}'
                                    : '未连接收银机（离线模式下仍可管理商品与查看缓存账单）',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (isConnected)
                              FilledButton.tonalIcon(
                                onPressed: _syncing ? null : _syncNow,
                                icon: _syncing
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.sync, size: 18),
                                label: const Text('同步'),
                              )
                            else
                              TextButton(
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => const SyncKioskScreen()),
                                ),
                                child: const Text('去配对'),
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
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.45,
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
                      icon: Icons.storefront_outlined,
                      label: '门店与收银配置',
                      subtitle: isConnected ? '店名/扫码方式/语音/购物袋' : '需连接收银机',
                      onTap: isConnected
                          ? () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskStoreConfigScreen(kiosk: connectedKiosk),
                                ),
                              )
                          : null,
                    ),
                    _WorkbenchTile(
                      icon: Icons.backup_outlined,
                      label: l10n.backupRestore,
                      subtitle: isConnected ? '含商品/收款码/门店配置' : '需连接收银机',
                      onTap: isConnected
                          ? () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskBackupScreen(kiosk: connectedKiosk),
                                ),
                              )
                          : null,
                    ),
                    _WorkbenchTile(
                      icon: Icons.system_update,
                      label: 'OTA 升级管理',
                      subtitle: isConnected ? '局域网直推与系统更新' : '需连接收银机',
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
