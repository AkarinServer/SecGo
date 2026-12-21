import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:path/path.dart' as path;
import 'package:manager/l10n/app_localizations.dart';

class KioskBackupScreen extends StatefulWidget {
  final Kiosk kiosk;

  const KioskBackupScreen({super.key, required this.kiosk});

  @override
  State<KioskBackupScreen> createState() => _KioskBackupScreenState();
}

class _KioskBackupScreenState extends State<KioskBackupScreen> {
  final KioskClientService _kioskService = KioskClientService();
  final KioskConnectionService _connectionService = KioskConnectionService();
  List<_BackupEntry> _backups = [];
  bool _showAllKiosks = false;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _connectionService.addListener(_onConnectionChange);
    _loadBackups();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChange);
    super.dispose();
  }

  void _onConnectionChange() {
    if (mounted) setState(() {});
  }

  bool get _isConnected {
    final kioskId = widget.kiosk.id;
    if (kioskId == null) return _connectionService.hasConnectedKiosk;
    return _connectionService.isKioskConnected(kioskId);
  }

  Future<void> _loadBackups() async {
    final dir = await getApplicationSupportDirectory();
    final root = Directory(path.join(dir.path, 'backups'));
    if (!await root.exists()) {
      if (mounted) setState(() => _backups = []);
      return;
    }

    final entries = <_BackupEntry>[];
    if (_showAllKiosks) {
      final children = root.listSync();
      for (final entity in children) {
        if (entity is! Directory) continue;
        final name = path.basename(entity.path);
        final sourceId = _parseKioskIdFromDirName(name);
        final dbFiles = entity
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.db'))
            .toList();
        for (final f in dbFiles) {
          entries.add(
            _BackupEntry(
              file: f,
              sourceKioskId: sourceId,
              sourceKey: name,
              modified: f.statSync().modified,
            ),
          );
        }
      }
    } else {
      final kioskKey = _kioskBackupKey();
      final backupDir = Directory(path.join(root.path, kioskKey));
      if (await backupDir.exists()) {
        final dbFiles = backupDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.db'))
            .toList();
        for (final f in dbFiles) {
          entries.add(
            _BackupEntry(
              file: f,
              sourceKioskId: widget.kiosk.id,
              sourceKey: kioskKey,
              modified: f.statSync().modified,
            ),
          );
        }
      }
    }

    entries.sort((a, b) => b.modified.compareTo(a.modified));
    if (mounted) setState(() => _backups = entries);
  }

  String _kioskBackupKey() {
    final id = widget.kiosk.id;
    if (id != null) return 'kiosk_$id';
    final deviceId = widget.kiosk.deviceId;
    if (deviceId != null && deviceId.isNotEmpty) return 'kiosk_$deviceId';
    return 'kiosk_${widget.kiosk.ip}';
  }

  int? _parseKioskIdFromDirName(String name) {
    final match = RegExp(r'^kiosk_(\d+)$').firstMatch(name);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  Future<void> _createBackup() async {
    final l10n = AppLocalizations.of(context)!;
    if (!_isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.kioskNotConnected)),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final dir = await getApplicationSupportDirectory();
      final backupDir = Directory(path.join(dir.path, 'backups', _kioskBackupKey()));
      if (!await backupDir.exists()) {
        await backupDir.create(recursive: true);
      }

      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final filePath = path.join(backupDir.path, 'backup_$timestamp.db');

      final result = await _kioskService.downloadBackup(
        widget.kiosk.ip, 
        widget.kiosk.port, 
        widget.kiosk.pin, 
        filePath
      );

      if (result.success) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l10n.backupCreated)),
          );
        }
        await _loadBackups();
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n.backupCreateFailedWithReason(result.message ?? l10n.backupCreateFailed),
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.errorWithMessage(e))),
        );
      }
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _importAndRestoreLocalDb() async {
    final l10n = AppLocalizations.of(context)!;
    if (!_isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.kioskNotConnected)),
      );
      return;
    }
    const typeGroup = XTypeGroup(
      label: 'SQLite 备份文件 (.db)',
      extensions: ['db', 'sqlite', 'sqlite3'],
    );
    final picked = await openFile(acceptedTypeGroups: [typeGroup]);
    if (picked == null || !mounted) return;
    await _restoreBackup(
      File(picked.path),
      sourceLabel: '外部本地文件 (${path.basename(picked.path)})',
      isCrossKiosk: true,
    );
  }

  Future<void> _exportBackupFile(File file) async {
    final suggestedName = path.basename(file.path);
    final saveLocation = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'SQLite 备份 (.db)', extensions: ['db']),
      ],
    );
    if (saveLocation == null || !mounted) return;
    try {
      await file.copy(saveLocation.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导出备份到：${saveLocation.path}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
    }
  }

  Future<void> _restoreBackup(
    File file, {
    String? sourceLabel,
    bool isCrossKiosk = false,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    if (!_isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.kioskNotConnected)),
      );
      return;
    }

    final targetName = (widget.kiosk.name ?? '').trim().isNotEmpty
        ? widget.kiosk.name!.trim()
        : widget.kiosk.ip;
    final targetDev = (widget.kiosk.deviceId ?? '').trim();
    final targetIdentity = targetDev.isNotEmpty
        ? '$targetName (设备 $targetDev)'
        : '$targetName (${widget.kiosk.ip})';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.confirmRestore),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('目标终端：$targetIdentity',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            if (sourceLabel != null) ...[
              const SizedBox(height: 4),
              Text('备份来源：$sourceLabel'),
            ],
            const SizedBox(height: 10),
            if (isCrossKiosk) ...[
              Container(
                padding: const EdgeInsets.all(8),
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  '警告：该备份来自其他终端或外部文件，恢复后会把该备份中的收款码和门店配置写入当前收银机，请务必核对！',
                  style: TextStyle(color: Colors.red, fontSize: 12),
                ),
              ),
            ],
            const Text(
              '此操作将覆盖目标终端的商品目录、门店配置与收款码（本地订单历史与管理员 PIN 码将保留）。恢复前终端会自动留存本地快照，是否继续？',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.restore),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _isLoading = true);
    try {
      final result = await _kioskService.restoreBackup(
        widget.kiosk.ip,
        widget.kiosk.port,
        widget.kiosk.pin,
        file,
      );

      if (result.success && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.restoreCompleted)),
        );
        await _connectionService.refresh();
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.restoreFailedWithReason(result.message ?? l10n.restoreFailed),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.errorWithMessage(e))),
        );
      }
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isConnected = _isConnected;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.backupRestore)),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: isConnected ? _createBackup : null,
                          icon: const Icon(Icons.save),
                          label: Text(l10n.createNewBackup),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 48),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: isConnected ? _importAndRestoreLocalDb : null,
                          icon: const Icon(Icons.upload_file),
                          label: const Text('选择本地 .db 恢复'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          Localizations.localeOf(context).languageCode == 'zh'
                              ? '显示全部终端备份'
                              : 'Show backups from all kiosks',
                        ),
                      ),
                      Switch(
                        value: _showAllKiosks,
                        onChanged: (v) async {
                          setState(() => _showAllKiosks = v);
                          await _loadBackups();
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(),
                Expanded(
                  child: _backups.isEmpty
                      ? Center(child: Text(l10n.noBackupsFound))
                      : ListView.builder(
                          itemCount: _backups.length,
                          itemBuilder: (context, index) {
                            final entry = _backups[index];
                            final file = entry.file;
                            final name = path.basename(file.path);
                            final date = DateFormat('yyyy-MM-dd HH:mm').format(entry.modified);
                            final sourceLabel = entry.sourceKioskId == null
                                ? (Localizations.localeOf(context).languageCode == 'zh'
                                    ? '来源：未知终端'
                                    : 'Source: unknown kiosk')
                                : (Localizations.localeOf(context).languageCode == 'zh'
                                    ? '来源：终端 ${entry.sourceKioskId}'
                                    : 'Source: kiosk ${entry.sourceKioskId}');

                            return ListTile(
                              leading: const Icon(Icons.backup),
                              title: Text(name),
                              subtitle: Text('$date • $sourceLabel'),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (Platform.isMacOS ||
                                      Platform.isWindows ||
                                      Platform.isLinux)
                                    IconButton(
                                      tooltip: '导出到指定位置',
                                      icon: const Icon(Icons.download_outlined),
                                      onPressed: () => _exportBackupFile(file),
                                    ),
                                  ElevatedButton(
                                    onPressed: isConnected
                                        ? () => _restoreBackup(
                                              file,
                                              sourceLabel: sourceLabel,
                                              isCrossKiosk:
                                                  entry.sourceKey != _kioskBackupKey(),
                                            )
                                        : null,
                                    child: Text(l10n.restore),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

class _BackupEntry {
  final File file;
  final int? sourceKioskId;
  final String sourceKey;
  final DateTime modified;

  const _BackupEntry({
    required this.file,
    required this.sourceKioskId,
    required this.sourceKey,
    required this.modified,
  });
}
