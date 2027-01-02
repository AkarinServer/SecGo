import 'package:intl/intl.dart';
import 'package:manager/config/store_config.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/screens/cloud_console_screen.dart';
import 'package:manager/screens/kiosk_backup_screen.dart';
import 'package:manager/screens/kiosk_history_screen.dart';
import 'package:manager/screens/kiosk_manage_screen.dart';
import 'package:manager/screens/kiosk_ota_screen.dart';
import 'package:manager/screens/kiosk_store_config_screen.dart';
import 'package:manager/screens/product_list_screen.dart';
import 'package:manager/screens/qr_upload_screen.dart';
import 'package:manager/screens/settings_screen.dart';
import 'package:manager/screens/sync_kiosk_screen.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/cloud_local_sync_service.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:manager/theme/manager_theme.dart';
import 'package:manager/widgets/kiosk_drawer.dart';
import 'package:manager/widgets/manager_ui.dart';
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
        final connectedKiosk = _connectionService.connectedKiosk;
        final isConnected = connectedKiosk != null;
        final isCloudSignedIn = CloudAuthService.instance.isSignedIn;
        final storeName = (connectedKiosk?.name?.trim().isNotEmpty == true)
            ? connectedKiosk!.name!.trim()
            : StoreConfig.storeName;
        final p = ManagerPalette.of(context);

        final isWideDesktop = MediaQuery.sizeOf(context).width >= 860;

        final workbenchBody = RefreshIndicator(
          onRefresh: () async {
            await _connectionService.refresh();
            await _loadSummary();
          },
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040),
              child: ListView(
                padding: EdgeInsets.all(isWideDesktop ? 24 : 16),
                children: [
                  // Dual-Mode Connection Status Strip (Zero explanatory prose)
                  ManagerSurfaceCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    child: Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ManagerStatusPill(
                                label: isConnected
                                    ? 'LAN · ${connectedKiosk.name ?? connectedKiosk.ip}'
                                    : 'LAN 离线',
                                color: isConnected ? p.ok : p.ink3,
                                backgroundColor: isConnected ? p.okTint : p.subtle,
                                showDot: true,
                              ),
                              ManagerStatusPill(
                                label: isCloudSignedIn
                                    ? '云端 · ${CloudAuthService.instance.storeId}'
                                    : '云端未登',
                                color: isCloudSignedIn ? p.brand : p.ink3,
                                backgroundColor: isCloudSignedIn ? p.brandTint : p.subtle,
                                showDot: true,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (isConnected || isCloudSignedIn)
                          FilledButton(
                            onPressed: _syncing ? null : _syncNow,
                            child: _syncing
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text('同步'),
                          )
                        else
                          OutlinedButton(
                            onPressed: () async {
                              await Navigator.push(
                                context,
                                MaterialPageRoute(builder: (_) => const SyncKioskScreen()),
                              );
                              await _connectionService.refresh();
                              await _loadSummary();
                            },
                            child: const Text('配对'),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Unified KPI Strip
                  GridView.count(
                    crossAxisCount: isWideDesktop
                        ? (_lowStockCount > 0 ? 4 : 3)
                        : 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: isWideDesktop ? 2.5 : 2.0,
                    children: [
                      ManagerKpiTile(
                        label: '今日实收',
                        value: currencyFormat.format(_todayRevenue),
                        accent: p.ok,
                        accentValue: true,
                      ),
                      ManagerKpiTile(
                        label: '有效单',
                        value: '$_todayOrderCount',
                        accent: p.info,
                      ),
                      ManagerKpiTile(
                        label: '商品',
                        value: '$_productCount',
                        accent: p.brand,
                      ),
                      if (_lowStockCount > 0)
                        ManagerKpiTile(
                          label: '低库存',
                          value: '$_lowStockCount',
                          accent: p.warn,
                          accentValue: true,
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Minimalist Action Grid (Icon + concise title only)
                  GridView.count(
                    crossAxisCount: isWideDesktop ? 4 : 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: isWideDesktop ? 2.1 : 1.75,
                    children: [
                      ManagerActionTile(
                        icon: Icons.cloud_outlined,
                        label: '云端控制台',
                        accent: p.brand,
                        badge: isCloudSignedIn ? CloudAuthService.instance.storeId : null,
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
                      ManagerActionTile(
                        icon: Icons.inventory_2_outlined,
                        label: '商品库',
                        accent: p.info,
                        onTap: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const ProductListScreen()),
                          );
                          _loadSummary();
                        },
                      ),
                      ManagerActionTile(
                        icon: Icons.bar_chart_outlined,
                        label: '营收账单',
                        accent: p.ok,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => KioskHistoryScreen(kiosk: connectedKiosk),
                          ),
                        ),
                      ),
                      ManagerActionTile(
                        icon: Icons.qr_code_2_rounded,
                        label: '收款码',
                        accent: p.wechat,
                        onTap: isConnected
                            ? () => Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => const QrUploadScreen()),
                                )
                            : null,
                      ),
                      ManagerActionTile(
                        icon: Icons.tune_rounded,
                        label: '门店配置',
                        accent: p.alipay,
                        onTap: isConnected
                            ? () async {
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
                              }
                            : null,
                      ),
                      ManagerActionTile(
                        icon: Icons.dashboard_customize_outlined,
                        label: '终端控制',
                        accent: p.brand,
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
                      ManagerActionTile(
                        icon: Icons.backup_outlined,
                        label: '备份恢复',
                        accent: p.warn,
                        onTap: isConnected
                            ? () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => KioskBackupScreen(kiosk: connectedKiosk),
                                  ),
                                ).then((_) => _loadSummary())
                            : null,
                      ),
                      ManagerActionTile(
                        icon: Icons.system_update_rounded,
                        label: 'OTA 更新',
                        accent: p.ink2,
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
            title: ManagerBrandMark(title: storeName),
            actions: [
              const ManagerThemeToggleButton(),
              IconButton(
                icon: const Icon(Icons.settings_outlined, size: 20),
                tooltip: '设置',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh_rounded, size: 20),
                tooltip: '刷新',
                onPressed: () {
                  _connectionService.refresh();
                  _loadSummary();
                },
              ),
              const SizedBox(width: 4),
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
