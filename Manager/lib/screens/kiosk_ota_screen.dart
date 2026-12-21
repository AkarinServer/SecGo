import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class KioskOtaScreen extends StatefulWidget {
  final Kiosk kiosk;

  const KioskOtaScreen({super.key, required this.kiosk});

  @override
  State<KioskOtaScreen> createState() => _KioskOtaScreenState();
}

class _KioskOtaScreenState extends State<KioskOtaScreen> {
  final KioskClientService _client = KioskClientService();

  Map<String, dynamic>? _status;
  List<File> _localPackages = [];
  bool _isLoading = true;
  bool _isBusy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refreshAll();
  }

  Future<void> _refreshAll() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    final status = await _client.fetchOtaStatus(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
    );
    final packages = await _scanLocalOtaPackages();

    if (!mounted) return;
    setState(() {
      _status = status;
      _localPackages = packages;
      _isLoading = false;
      if (status == null) {
        _error = '无法获取终端 OTA 状态，请确认 Kiosk 在线且已打开连接服务。';
      }
    });
  }

  Future<List<File>> _scanLocalOtaPackages() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final otaDir = Directory(p.join(dir.path, 'ota_packages'));
      if (!await otaDir.exists()) {
        await otaDir.create(recursive: true);
      }
      final files = otaDir
          .listSync()
          .whereType<File>()
          .where((f) {
            final lower = f.path.toLowerCase();
            return lower.endsWith('.apk') || lower.endsWith('.zip');
          })
          .toList();
      files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
      return files;
    } catch (_) {
      return [];
    }
  }

  Future<void> _triggerCheck() async {
    setState(() => _isBusy = true);
    final res = await _client.triggerOtaCheck(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
    );
    if (!mounted) return;
    setState(() => _isBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.success ? '已触发终端检查远端更新' : '触发失败：${res.message ?? ""}'),
      ),
    );
    await Future.delayed(const Duration(seconds: 1));
    if (mounted) await _refreshAll();
  }

  Future<void> _editConfig() async {
    final sup = (_status?['supervisor'] is Map)
        ? Map<String, dynamic>.from(_status!['supervisor'] as Map)
        : <String, dynamic>{};
    final cfg = (sup['config'] is Map)
        ? Map<String, dynamic>.from(sup['config'] as Map)
        : <String, dynamic>{};

    final manifestCtrl = TextEditingController(
      text: (cfg['manifestUrl'] ??
              'https://github.com/AkarinServer/SecGo/releases/latest/download/ota-manifest.json')
          .toString(),
    );
    final mirrorCtrl = TextEditingController(
      text: (cfg['mirrorPrefix'] ?? '').toString(),
    );
    var autoApp = cfg['autoAppUpdateEnabled'] as bool? ?? true;
    var autoSysDown = cfg['autoSystemDownloadEnabled'] as bool? ?? true;
    var watchdog = cfg['watchdogEnabled'] as bool? ?? true;
    var nightlyBackup = cfg['nightlyBackupEnabled'] as bool? ?? true;
    var nightlyReboot = cfg['nightlyRebootEnabled'] as bool? ?? false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('远程配置终端 OTA'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: manifestCtrl,
                  decoration: const InputDecoration(labelText: 'Manifest URL'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: mirrorCtrl,
                  decoration: const InputDecoration(labelText: 'GitHub 镜像前缀（可选）'),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('应用全自动静默 OTA'),
                  value: autoApp,
                  onChanged: (v) => setDialogState(() => autoApp = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('系统 OTA 后台下载（半自动安装）'),
                  value: autoSysDown,
                  onChanged: (v) => setDialogState(() => autoSysDown = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('双应用互相守护拉起'),
                  value: watchdog,
                  onChanged: (v) => setDialogState(() => watchdog = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('凌晨 04:00 自动冷备数据库'),
                  subtitle: const Text('终端本地滚动保留最近 7 份完整快照'),
                  value: nightlyBackup,
                  onChanged: (v) => setDialogState(() => nightlyBackup = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('凌晨 04:00 空闲自动重启'),
                  subtitle: const Text('仅在无购物车且无待支付时执行，防长时间内存老化'),
                  value: nightlyReboot,
                  onChanged: (v) => setDialogState(() => nightlyReboot = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('下发配置'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() => _isBusy = true);
    final res = await _client.updateOtaConfig(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
      {
        'manifestUrl': manifestCtrl.text.trim(),
        'mirrorPrefix': mirrorCtrl.text.trim(),
        'autoAppUpdateEnabled': autoApp,
        'autoSystemDownloadEnabled': autoSysDown,
        'watchdogEnabled': watchdog,
        'nightlyBackupEnabled': nightlyBackup,
        'nightlyRebootEnabled': nightlyReboot,
      },
    );
    if (!mounted) return;
    setState(() => _isBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.success ? 'OTA 配置已下发' : '下发失败：${res.message ?? ""}'),
      ),
    );
    await _refreshAll();
  }

  Future<void> _pickAndPushPackage() async {
    const typeGroup = XTypeGroup(
      label: 'SecGo 升级包 (APK / 系统 ZIP)',
      extensions: ['apk', 'zip'],
    );
    final picked = await openFile(acceptedTypeGroups: [typeGroup]);
    if (picked == null || !mounted) return;
    await _pushPackage(File(picked.path));
  }

  Future<void> _pushPackage(File file) async {
    final name = p.basename(file.path).toLowerCase();
    var target = name.endsWith('.zip')
        ? 'system'
        : (name.contains('supervisor') ? 'supervisor' : 'kiosk');
    final shaCtrl = TextEditingController();
    final romVerCtrl = TextEditingController(
      text: target == 'system' ? p.basenameWithoutExtension(file.path) : '',
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('局域网推送升级包'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('文件：${p.basename(file.path)}'),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: target,
                  decoration: const InputDecoration(labelText: '升级目标'),
                  items: const [
                    DropdownMenuItem(value: 'kiosk', child: Text('SecGo Kiosk APK（全自动安装）')),
                    DropdownMenuItem(
                      value: 'supervisor',
                      child: Text('SecGo Supervisor APK（互升守护）'),
                    ),
                    DropdownMenuItem(
                      value: 'system',
                      child: Text('Android 10 系统 OTA ZIP（半自动，需人工确认）'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => target = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: shaCtrl,
                  decoration: const InputDecoration(
                    labelText: '预期 SHA-256（可选，强烈建议填写）',
                  ),
                ),
                if (target == 'system') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: romVerCtrl,
                    decoration: const InputDecoration(labelText: '固件版本标签'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('开始推送'),
            ),
          ],
        ),
      ),
    );

    if (ok != true || !mounted) return;
    setState(() => _isBusy = true);
    final res = await _client.pushOtaPackage(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
      target: target,
      file: file,
      expectedSha256: shaCtrl.text.trim().isEmpty ? null : shaCtrl.text.trim(),
      romVersion: romVerCtrl.text.trim().isEmpty ? null : romVerCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() => _isBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.success ? '推送成功，已移交 Supervisor 校验处理' : '推送失败：${res.message ?? ""}'),
      ),
    );
    await _refreshAll();
  }

  Future<void> _confirmSystemOta(Map<String, dynamic> sysOta) async {
    final targetVer = (sysOta['stagedRomVersion'] ?? '-').toString();
    final isCharging = sysOta['isCharging'] == true;
    final battery = sysOta['batteryPercent'] ?? -1;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认远程触发系统更新'),
        content: Text(
          '目标固件：$targetVer\n'
          '电源状态：${isCharging ? "充电中" : "未接电源"}（电量 $battery%）\n\n'
          '终端将先自动备份数据库，然后重启进入 Recovery 执行系统更新。请确认收银机空闲且接通电源。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('确认重启升级'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() => _isBusy = true);
    final res = await _client.confirmSystemOta(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
    );
    if (!mounted) return;
    setState(() => _isBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.success ? '已确认触发系统更新' : '触发失败：${res.message ?? ""}'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sup = (_status?['supervisor'] is Map)
        ? Map<String, dynamic>.from(_status!['supervisor'] as Map)
        : <String, dynamic>{};
    final sysOta = (sup['systemOta'] is Map)
        ? Map<String, dynamic>.from(sup['systemOta'] as Map)
        : <String, dynamic>{};
    final sysState = (sysOta['state'] ?? 'idle').toString();

    return Scaffold(
      appBar: AppBar(
        title: Text('OTA 管理 (${widget.kiosk.name ?? widget.kiosk.ip})'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _isBusy ? null : _refreshAll,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off, size: 48, color: Colors.red),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        ElevatedButton(onPressed: _refreshAll, child: const Text('重试')),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_isBusy) const LinearProgressIndicator(),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '应用层全自动 OTA 与守护状态',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 8),
                            Text('Supervisor 安装：${_status?['supervisorInstalled'] == true ? "已安装" : "未安装"}'),
                            Text('Supervisor 在线：${_status?['supervisorOnline'] == true ? "在线" : "离线"}'),
                            Text(
                              'Kiosk 版本：${sup['kioskVersionName'] ?? '-'} (${sup['kioskVersionCode'] ?? '-'})',
                            ),
                            Text(
                              'Supervisor 版本：${sup['supervisorVersionName'] ?? '-'} (${sup['supervisorVersionCode'] ?? '-'})',
                            ),
                            Text(
                              '系统特权：DeviceOwner=${sup['isDeviceOwner'] == true ? "是" : "否"} · 静默安装=${sup['hasSilentInstallPrivilege'] == true ? "是" : "否"} · 系统设置自动授权=${sup['hasSecureSettingsPrivilege'] == true ? "是" : "否"}',
                            ),
                            if ((sup['lastNightlyBackupDay'] as num? ?? 0) > 0)
                              Text('最近凌晨自动冷备日期：${sup['lastNightlyBackupDay']}'),
                            Text('应用 OTA 状态：${sup['appOtaState'] ?? 'idle'}'),
                            if ((sup['appOtaDetail'] ?? '').toString().isNotEmpty)
                              Text('详情：${sup['appOtaDetail']}'),
                            if (sup['lastError'] != null)
                              Text(
                                '错误：${sup['lastError']}',
                                style: const TextStyle(color: Colors.red),
                              ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                ElevatedButton.icon(
                                  onPressed: _isBusy ? null : _triggerCheck,
                                  icon: const Icon(Icons.system_update_alt),
                                  label: const Text('检查远端更新'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _isBusy ? null : _editConfig,
                                  icon: const Icon(Icons.tune),
                                  label: const Text('远程 OTA 配置'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Android 10 系统半自动 OTA',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 8),
                            Text('当前固件：${sysOta['currentRomVersion'] ?? '-'}'),
                            Text('状态：$sysState'),
                            if ((sysOta['stagedRomVersion'] ?? '').toString().isNotEmpty)
                              Text('待安装版本：${sysOta['stagedRomVersion']}'),
                            Text(
                              '电源：${sysOta['isCharging'] == true ? "已接电源" : "未接电源"}（电量 ${sysOta['batteryPercent'] ?? '-'}%）',
                            ),
                            if (sysOta['lastError'] != null)
                              Text(
                                '系统 OTA 错误：${sysOta['lastError']}',
                                style: const TextStyle(color: Colors.red),
                              ),
                            if (sysState == 'ready_for_install') ...[
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  ElevatedButton.icon(
                                    onPressed: _isBusy ? null : () => _confirmSystemOta(sysOta),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.green,
                                      foregroundColor: Colors.white,
                                    ),
                                    icon: const Icon(Icons.restart_alt),
                                    label: const Text('确认重启升级系统'),
                                  ),
                                  const SizedBox(width: 8),
                                  TextButton(
                                    onPressed: _isBusy
                                        ? null
                                        : () async {
                                            await _client.cancelSystemOta(
                                              widget.kiosk.ip,
                                              widget.kiosk.port,
                                              widget.kiosk.pin,
                                            );
                                            await _refreshAll();
                                          },
                                    child: const Text('取消暂存'),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '局域网直推升级包（APK / 系统 ZIP）',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              '可直接选择本机任意 .apk 或系统 .zip 升级包推送，或放入应用目录 ota_packages/ 后快速复用。终端 Supervisor 将自动完成 SHA-256 与签名校验。',
                              style: TextStyle(color: Colors.grey, fontSize: 12),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: _isBusy ? null : _pickAndPushPackage,
                              icon: const Icon(Icons.folder_open),
                              label: const Text('选择本地 APK / ZIP 文件并推送'),
                            ),
                            const SizedBox(height: 12),
                            if (_localPackages.isEmpty)
                              const Text(
                                'ota_packages 缓存目录暂无历史安装包',
                                style: TextStyle(color: Colors.grey, fontSize: 12),
                              )
                            else
                              ..._localPackages.map(
                                (file) => ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    file.path.toLowerCase().endsWith('.zip')
                                        ? Icons.archive
                                        : Icons.android,
                                  ),
                                  title: Text(p.basename(file.path)),
                                  subtitle: Text(
                                    '${(file.lengthSync() / (1024 * 1024)).toStringAsFixed(2)} MB',
                                  ),
                                  trailing: ElevatedButton(
                                    onPressed: _isBusy ? null : () => _pushPackage(file),
                                    child: const Text('推送'),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
