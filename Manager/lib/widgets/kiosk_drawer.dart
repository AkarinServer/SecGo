import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/screens/sync_kiosk_screen.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:manager/screens/kiosk_backup_screen.dart';
import 'package:manager/screens/kiosk_manage_screen.dart';
import 'package:manager/screens/kiosk_ota_screen.dart';
import 'package:manager/screens/kiosk_store_config_screen.dart';
import 'package:manager/screens/kiosk_history_screen.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/theme/manager_theme.dart';
import 'package:manager/widgets/manager_ui.dart';

class KioskDrawer extends StatefulWidget {
  final bool embedded;

  const KioskDrawer({super.key, this.embedded = false});

  @override
  State<KioskDrawer> createState() => _KioskDrawerState();
}

class _KioskDrawerState extends State<KioskDrawer> {
  final KioskConnectionService _connectionService = KioskConnectionService();

  @override
  void initState() {
    super.initState();
    _connectionService.addListener(_onConnectionChange);
    // Initial fetch handled by service startMonitoring usually, but we can trigger refresh
    _connectionService.refresh();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChange);
    super.dispose();
  }

  void _onConnectionChange() {
    if (mounted) setState(() {});
  }

  // ... (remove _loadKiosks, _startConnectionMonitor, _refreshConnections methods as they are now in service)


  Future<void> _openBackupRestore(Kiosk kiosk) async {
    _showBackupOptions(kiosk);
  }

  void _closeDrawerIfOverlay() {
    if (!widget.embedded) {
      Navigator.pop(context);
    }
  }

  void _showBackupOptions(Kiosk kiosk) {
    _closeDrawerIfOverlay();
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => KioskBackupScreen(kiosk: kiosk)),
    );
  }

  Future<void> _deleteKiosk(int id) async {
    await DatabaseHelper.instance.deleteKiosk(id);
    _connectionService.refresh();
  }

  Future<void> _confirmDeleteKiosk(Kiosk kiosk) async {
    final l10n = AppLocalizations.of(context)!;
    final kioskId = kiosk.id;
    final kioskLabel = kiosk.name ??
        (kioskId != null ? l10n.kioskWithId(kioskId) : l10n.kioskLabel);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.removeKioskTitle),
        content: Text(l10n.removeKioskMessage(kioskLabel)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.remove),
          ),
        ],
      ),
    );

    if (confirmed == true && kiosk.id != null) {
      await _deleteKiosk(kiosk.id!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final p = ManagerPalette.of(context);
    final kiosks = _connectionService.kiosks;
    final content = Column(
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.fromLTRB(
            16,
            widget.embedded ? 16 : MediaQuery.paddingOf(context).top + 18,
            16,
            14,
          ),
          decoration: BoxDecoration(
            color: p.card,
            border: Border(bottom: BorderSide(color: p.line)),
          ),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: p.brandTint,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.brandBorder),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.devices_other_rounded, size: 18, color: p.brand),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.pairedKiosks,
                      style: TextStyle(
                        color: p.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${kiosks.length} 台局域网设备',
                      style: TextStyle(color: p.ink3, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: kiosks.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: ManagerEmptyState(
                      icon: Icons.point_of_sale_outlined,
                      title: l10n.noKiosksPaired,
                      subtitle: '点击下方添加局域网收银机，或直接进入云端控制台远程管理。',
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                  itemCount: kiosks.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final kiosk = kiosks[index];
                    final isConnected =
                        _connectionService.isKioskConnected(kiosk.id!);
                    final isActive = _connectionService.isActiveKiosk(kiosk.id!);
                    final kioskId = kiosk.id;
                    final kioskLabel = kiosk.name ??
                        (kioskId != null
                            ? l10n.kioskWithId(kioskId)
                            : l10n.kioskLabel);
                    return ManagerSurfaceCard(
                      padding: EdgeInsets.zero,
                      borderColor: isActive && isConnected ? p.brand : p.line,
                      borderWidth: isActive && isConnected ? 1.5 : 1,
                      child: ListTile(
                        dense: true,
                        leading: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: isConnected ? p.okTint : p.subtle,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.tablet_android_rounded,
                            size: 18,
                            color: isConnected ? p.ok : p.ink3,
                          ),
                        ),
                        title: Text(
                          kioskLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${kiosk.ip}:${kiosk.port}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: p.ink3,
                            fontFamily: 'monospace',
                          ),
                        ),
                        onTap: () {
                          if (isConnected) {
                            if (kiosk.id != null) {
                              _connectionService.selectKiosk(kiosk.id!);
                            }
                            if (!widget.embedded || isActive) {
                              _closeDrawerIfOverlay();
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KioskManageScreen(kiosk: kiosk),
                                ),
                              );
                            }
                          } else {
                            _openBackupRestore(kiosk);
                          }
                        },
                        onLongPress: () => _confirmDeleteKiosk(kiosk),
                        trailing: isConnected
                            ? (widget.embedded
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: p.ok,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                          Icons.dashboard_customize_outlined,
                                          size: 18,
                                        ),
                                        tooltip: '打开终端控制中心',
                                        onPressed: () {
                                          if (kiosk.id != null) {
                                            _connectionService.selectKiosk(kiosk.id!);
                                          }
                                          Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  KioskManageScreen(kiosk: kiosk),
                                            ),
                                          );
                                        },
                                      ),
                                    ],
                                  )
                                : Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: Icon(Icons.tune, color: p.brand, size: 19),
                                        tooltip: '门店与收银配置',
                                        onPressed: () {
                                          _closeDrawerIfOverlay();
                                          Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) => KioskStoreConfigScreen(
                                                kiosk: kiosk,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.system_update, color: p.ok, size: 19),
                                        tooltip: 'OTA 管理',
                                        onPressed: () {
                                          _closeDrawerIfOverlay();
                                          Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  KioskOtaScreen(kiosk: kiosk),
                                            ),
                                          );
                                        },
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.history, color: p.info, size: 19),
                                        tooltip: l10n.viewOrderHistory,
                                        onPressed: () {
                                          _closeDrawerIfOverlay();
                                          Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) => KioskHistoryScreen(
                                                kiosk: kiosk,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ],
                                  ))
                            : ManagerStatusPill(
                                label: '离线',
                                color: p.ink3,
                                backgroundColor: p.subtle,
                              ),
                      ),
                    );
                  },
                ),
        ),
        Divider(height: 1, color: p.line),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.add_link, size: 18),
                label: Text(l10n.pairNewKiosk),
                onPressed: () async {
                  _closeDrawerIfOverlay();
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SyncKioskScreen()),
                  );
                  _connectionService.refresh();
                },
              ),
            ),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return Material(color: p.canvas, child: content);
    }
    return Drawer(backgroundColor: p.canvas, child: content);
  }
}
