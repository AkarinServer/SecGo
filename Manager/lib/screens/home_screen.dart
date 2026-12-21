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
        final l10n = AppLocalizations.of(context)!;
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
                  // Dual-Mode Connection Status Banner (LAN + Cloud)
                  ManagerSurfaceCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  ManagerStatusPill(
                                    label: isConnected
                                        ? '局域网 · ${connectedKiosk.name ?? connectedKiosk.ip}'
                                        : '局域网未连接',
                                    color: isConnected ? p.ok : p.ink3,
                                    backgroundColor: isConnected ? p.okTint : p.subtle,
                                    showDot: true,
                                  ),
                                  ManagerStatusPill(
                                    label: isCloudSignedIn
                                        ? '云端在线 · ${CloudAuthService.instance.storeId}'
                                        : '云端未登录',
                                    color: isCloudSignedIn ? p.brand : p.ink3,
                                    backgroundColor: isCloudSignedIn ? p.brandTint : p.subtle,
                                    showDot: true,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (isConnected)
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
                                if (isConnected || isCloudSignedIn)
                                  FilledButton.icon(
                                    onPressed: _syncing ? null : _syncNow,
                                    icon: _syncing
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(Icons.sync_rounded, size: 18),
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
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          isConnected
                              ? '直连终端 ${connectedKiosk.ip}:${connectedKiosk.port}，店内修改将自动向上同步至云端。'
                              : (isCloudSignedIn
                                  ? '外出模式：扫码建档、调价和查账将通过云端实时同步至门店终端。'
                                  : '离线模式：仍可在本地管理商品与查看缓存账单，连网或配对后一键同步。'),
                          style: TextStyle(color: p.ink2, fontSize: 12.5),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Unified KPI Strip (same ManagerKpiTile as Web Console)
                  GridView.count(
                    crossAxisCount: isWideDesktop
                        ? (_lowStockCount > 0 ? 4 : 3)
                        : 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: isWideDesktop ? 2.5 : 2.05,
                    children: [
                      ManagerKpiTile(
                        label: '今日实收',
                        value: currencyFormat.format(_todayRevenue),
                        accent: p.ok,
                        icon: Icons.payments_outlined,
                      ),
                      ManagerKpiTile(
                        label: '今日有效单',
                        value: '$_todayOrderCount 笔',
                        accent: p.info,
                        icon: Icons.receipt_long_outlined,
                      ),
                      ManagerKpiTile(
                        label: '在售商品',
                        value: '$_productCount 件',
                        accent: p.brand,
                        icon: Icons.inventory_2_outlined,
                      ),
                      if (_lowStockCount > 0)
                        ManagerKpiTile(
                          label: '低库存预警',
                          value: '$_lowStockCount 件',
                          accent: p.warn,
                          icon: Icons.warning_amber_rounded,
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  const ManagerSectionHeader(
                    title: '门店工作台',
                    subtitle: '支持离线本地、局域网直连与云端远程三种管理模式',
                  ),
                  const SizedBox(height: 12),

                  GridView.count(
                    crossAxisCount: isWideDesktop ? 3 : 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: isWideDesktop ? 1.75 : 1.38,
                    children: [
                      ManagerActionTile(
                        icon: Icons.cloud_outlined,
                        label: '云端控制台',
                        subtitle: isCloudSignedIn
                            ? '远程监控 · 多门店 · 30天时光机'
                            : '登录 Google / Microsoft 远程管店',
                        accent: p.brand,
                        badge: isCloudSignedIn ? CloudAuthService.instance.storeId : '云端',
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
                        label: l10n.addProduct,
                        subtitle: '扫码录入 · 调价 · CSV 批量导入',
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
                        label: '经营报表与账单',
                        subtitle: '日/周/月营收汇总与 CSV',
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
                        label: l10n.uploadQr,
                        subtitle: isConnected ? '更新微信/支付宝收款码' : '需局域网连接或走云端',
                        accent: p.wechat,
                        onTap: isConnected
                            ? () => Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => const QrUploadScreen()),
                                )
                            : null,
                      ),
                      ManagerActionTile(
                        icon: Icons.dashboard_customize_outlined,
                        label: '局域网终端控制',
                        subtitle: isConnected ? '诊断 · 改PIN · 主题 · 远程运维' : '需连接局域网终端',
                        accent: p.alipay,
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
                        label: l10n.backupRestore,
                        subtitle: isConnected ? '本地导出/导入恢复 .db' : '需连接局域网终端',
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
                        label: '局域网 OTA 直推',
                        subtitle: isConnected ? '本地 APK/ROM 包直推与检查' : '需连接局域网终端',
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
            title: ManagerBrandMark(
              title: storeName,
              badge: isWideDesktop ? 'Manager' : null,
            ),
            actions: [
              const ManagerThemeToggleButton(),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: '刷新工作台数据',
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
