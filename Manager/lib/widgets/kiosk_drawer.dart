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
    final kiosks = _connectionService.kiosks;
    final content = Column(
      children: [
        if (widget.embedded)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              border: Border(
                bottom: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.devices_other,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Text(
                  l10n.pairedKiosks,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          )
        else
          DrawerHeader(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
            ),
            child: Center(
              child: Text(
                l10n.pairedKiosks,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                ),
              ),
            ),
          ),
        Expanded(
          child: kiosks.isEmpty
              ? Center(child: Text(l10n.noKiosksPaired))
              : ListView.builder(
                  itemCount: kiosks.length,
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
                    return ListTile(
                      selected: isActive && isConnected,
                      selectedTileColor: Theme.of(context)
                          .colorScheme
                          .primaryContainer
                          .withValues(alpha: 0.35),
                      leading: Icon(
                        Icons.tablet_android,
                        color: isConnected ? Colors.green : null,
                      ),
                      title: Text(
                        kioskLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text('${kiosk.ip}:${kiosk.port}'),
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
                                    if (isActive)
                                      const Icon(
                                        Icons.check_circle,
                                        color: Colors.green,
                                        size: 18,
                                      )
                                    else
                                      const Icon(
                                        Icons.circle,
                                        color: Colors.green,
                                        size: 10,
                                      ),
                                    IconButton(
                                      icon: const Icon(Icons.dashboard_customize_outlined, size: 18),
                                      tooltip: '打开终端控制中心',
                                      onPressed: () {
                                        if (kiosk.id != null) {
                                          _connectionService.selectKiosk(kiosk.id!);
                                        }
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => KioskManageScreen(kiosk: kiosk),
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
                                      icon: const Icon(
                                        Icons.tune,
                                        color: Colors.deepPurple,
                                      ),
                                      tooltip: '门店与收银配置',
                                      onPressed: () {
                                        _closeDrawerIfOverlay();
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                KioskStoreConfigScreen(
                                              kiosk: kiosk,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.system_update,
                                        color: Colors.teal,
                                      ),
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
                                      icon: const Icon(
                                        Icons.history,
                                        color: Colors.blue,
                                      ),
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
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.check_circle,
                                      color: Colors.green,
                                      semanticLabel: l10n.connected,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(l10n.connected),
                                  ],
                                ))
                          : null,
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.add_link),
          title: Text(l10n.pairNewKiosk),
          onTap: () async {
            _closeDrawerIfOverlay();
            await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SyncKioskScreen()),
            );
            _connectionService.refresh();
          },
        ),
      ],
    );

    if (widget.embedded) {
      return Material(
        color: Theme.of(context).colorScheme.surface,
        child: content,
      );
    }
    return Drawer(child: content);
  }
}
