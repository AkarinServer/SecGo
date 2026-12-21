import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:material_ui/material_ui.dart';

class QrUploadScreen extends StatefulWidget {
  final Kiosk? kiosk;

  const QrUploadScreen({super.key, this.kiosk});

  @override
  State<QrUploadScreen> createState() => _QrUploadScreenState();
}

class _QrUploadScreenState extends State<QrUploadScreen> {
  final KioskClientService _kioskService = KioskClientService();
  final KioskConnectionService _connectionService = KioskConnectionService();
  final ImagePicker _picker = ImagePicker();

  final Map<String, Uint8List> _remoteQrs = {};
  final Map<String, File> _pendingFiles = {};
  String? _loadedKioskKey;
  bool _isLoadingRemote = false;
  bool _isUploading = false;
  String? _loadError;

  bool get _isDesktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  Kiosk? get _targetKiosk => widget.kiosk ?? _connectionService.connectedKiosk;

  bool get _isTargetConnected {
    final target = _targetKiosk;
    if (target == null) return false;
    if (widget.kiosk != null && target.id != null) {
      return _connectionService.isKioskConnected(target.id!);
    }
    return _connectionService.hasConnectedKiosk;
  }

  String? _identityKey(Kiosk? kiosk) {
    if (kiosk == null) return null;
    final dev = kiosk.deviceId?.trim() ?? '';
    if (dev.isNotEmpty) return 'dev:$dev';
    if (kiosk.id != null) return 'id:${kiosk.id}';
    return 'addr:${kiosk.ip}:${kiosk.port}';
  }

  String _kioskDisplayLabel(Kiosk kiosk) {
    final name = (kiosk.name ?? '').trim();
    final idPart = (kiosk.deviceId ?? '').trim().isNotEmpty
        ? kiosk.deviceId!.trim()
        : '${kiosk.ip}:${kiosk.port}';
    return name.isNotEmpty ? '$name ($idPart)' : idPart;
  }

  @override
  void initState() {
    super.initState();
    _connectionService.addListener(_onConnectionChange);
    _loadedKioskKey = _identityKey(_targetKiosk);
    _loadExistingQrs();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChange);
    super.dispose();
  }

  void _onConnectionChange() {
    if (!mounted) return;
    final currentKey = _identityKey(_targetKiosk);
    if (currentKey != _loadedKioskKey) {
      setState(() {
        _loadedKioskKey = currentKey;
        _remoteQrs.clear();
        _pendingFiles.clear();
        _loadError = null;
      });
      if (_isTargetConnected) {
        _loadExistingQrs();
      }
      return;
    }
    setState(() {});
    if (_isTargetConnected && _remoteQrs.isEmpty && !_isLoadingRemote) {
      _loadExistingQrs();
    }
  }

  Future<void> _loadExistingQrs() async {
    final kiosk = _targetKiosk;
    if (kiosk == null) return;
    final requestKey = _identityKey(kiosk);
    setState(() {
      _loadedKioskKey = requestKey;
      _isLoadingRemote = true;
      _loadError = null;
    });
    try {
      final res = await _kioskService.fetchPaymentQrs(
        kiosk.ip,
        kiosk.port,
        kiosk.pin,
        includeData: true,
      );
      if (!mounted) return;
      // Discard stale response if target kiosk switched mid-flight
      if (_identityKey(_targetKiosk) != requestKey) return;
      if (res == null) {
        setState(() {
          _isLoadingRemote = false;
          _loadError = '未能拉取终端已有收款码，您仍可直接选择图片上传覆盖。';
        });
        return;
      }
      final items = res['items'];
      final next = <String, Uint8List>{};
      if (items is Map) {
        for (final entry in items.entries) {
          final key = entry.key.toString().trim().toLowerCase();
          final raw = entry.value?.toString() ?? '';
          if (key.isEmpty || raw.isEmpty) continue;
          try {
            final clean = raw.contains(',') ? raw.split(',').last : raw;
            next[key] = base64Decode(clean);
          } catch (_) {}
        }
      }
      setState(() {
        _remoteQrs
          ..clear()
          ..addAll(next);
        _isLoadingRemote = false;
      });
    } catch (e) {
      if (!mounted) return;
      if (_identityKey(_targetKiosk) != requestKey) return;
      setState(() {
        _isLoadingRemote = false;
        _loadError = '读取收款码失败：$e';
      });
    }
  }

  Future<File?> _pickImage() async {
    if (_isDesktop) {
      const typeGroup = XTypeGroup(
        label: '图片文件',
        extensions: ['png', 'jpg', 'jpeg', 'webp'],
      );
      final file = await openFile(acceptedTypeGroups: [typeGroup]);
      if (file != null) return File(file.path);
      return null;
    }
    final XFile? pickedFile =
        await _picker.pickImage(source: ImageSource.gallery);
    if (pickedFile != null) {
      return File(pickedFile.path);
    }
    return null;
  }

  Future<String?> _promptCustomProvider() async {
    final l10n = AppLocalizations.of(context)!;
    final controller = TextEditingController();
    String? errorText;
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(l10n.customPaymentMethodTitle),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              hintText: l10n.customPaymentMethodHint,
              errorText: errorText,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancel),
            ),
            TextButton(
              onPressed: () {
                final v = controller.text.trim().toLowerCase();
                if (v.isEmpty) {
                  setDialogState(
                    () => errorText = l10n.customPaymentMethodInvalid,
                  );
                  return;
                }
                Navigator.pop(context, v);
              },
              child: Text(l10n.confirm),
            ),
          ],
        ),
      ),
    );
    return result;
  }

  Future<void> _addProviderImage(String provider) async {
    if (!_isTargetConnected) return;
    final file = await _pickImage();
    if (file == null || !mounted) return;
    setState(() => _pendingFiles[provider] = file);
  }

  Future<void> _addCustomProviderImage() async {
    if (!_isTargetConnected) return;
    final provider = await _promptCustomProvider();
    if (!mounted || provider == null || provider.isEmpty) return;
    await _addProviderImage(provider);
  }

  Future<void> _deleteRemoteQr(String provider) async {
    final kiosk = _targetKiosk;
    if (kiosk == null || !_isTargetConnected || _isUploading) return;
    final targetKey = _identityKey(kiosk);
    if (targetKey != _loadedKioskKey) {
      await _loadExistingQrs();
      return;
    }

    final label = _providerLabel(provider, AppLocalizations.of(context)!);
    final targetLabel = _kioskDisplayLabel(kiosk);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除终端收款码'),
        content: Text(
          '目标终端：$targetLabel\n\n确定从该收银机删除「$label」收款码吗？删除后顾客结账将不再显示该渠道。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isUploading = true);
    final res = await _kioskService.deletePaymentQr(
      kiosk.ip,
      kiosk.port,
      kiosk.pin,
      provider,
    );
    if (!mounted) return;
    setState(() => _isUploading = false);
    if (res.success) {
      setState(() {
        _remoteQrs.remove(provider);
        _pendingFiles.remove(provider);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已从 $targetLabel 删除「$label」收款码')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除失败：${res.message ?? ""}')),
      );
    }
  }

  Future<void> _uploadImages() async {
    if (_pendingFiles.isEmpty) return;
    final targetKiosk = _targetKiosk;
    if (targetKiosk == null || !_isTargetConnected) {
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.kioskNotConnected)),
      );
      return;
    }
    if (_identityKey(targetKiosk) != _loadedKioskKey) {
      await _loadExistingQrs();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('目标终端已切换，已刷新当前收款码，请重新确认后再上传')),
        );
      }
      return;
    }

    setState(() => _isUploading = true);
    try {
      final payload = <String, String>{};
      for (final entry in _pendingFiles.entries) {
        final bytes = await entry.value.readAsBytes();
        payload[entry.key] = base64Encode(bytes);
      }
      final success = await _kioskService.uploadPaymentQrs(
        targetKiosk.ip,
        targetKiosk.port,
        targetKiosk.pin,
        payload,
      );

      if (!mounted) return;
      setState(() => _isUploading = false);
      final l10n = AppLocalizations.of(context)!;
      if (success) {
        final count = _pendingFiles.length;
        setState(() => _pendingFiles.clear());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.uploadedPaymentQrs(count))),
        );
        await _loadExistingQrs();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.errorUpload)),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploading = false);
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.errorWithMessage(e))),
      );
    }
  }

  String _providerLabel(String key, AppLocalizations l10n) {
    if (key == 'alipay') return l10n.paymentMethodAlipay;
    if (key == 'wechat') return l10n.paymentMethodWechat;
    return key;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final targetKiosk = _targetKiosk;
    final isConnected = _isTargetConnected;
    final canUpload =
        isConnected && _pendingFiles.isNotEmpty && !_isUploading;

    final allProviders = <String>{
      ..._remoteQrs.keys,
      ..._pendingFiles.keys,
    }.toList()
      ..sort();

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.uploadQr),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '重新拉取终端收款码',
            onPressed: isConnected && !_isLoadingRemote ? _loadExistingQrs : null,
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (targetKiosk != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '目标终端：${_kioskDisplayLabel(targetKiosk)}',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                if (!isConnected)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      l10n.connectKioskToUpload,
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (_loadError != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(_loadError!, style: const TextStyle(fontSize: 13)),
                  ),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed:
                          isConnected ? () => _addProviderImage('alipay') : null,
                      icon: const Icon(Icons.qr_code_2),
                      label: Text(l10n.addAlipayQr),
                    ),
                    FilledButton.tonalIcon(
                      onPressed:
                          isConnected ? () => _addProviderImage('wechat') : null,
                      icon: const Icon(Icons.qr_code_2),
                      label: Text(l10n.addWechatQr),
                    ),
                    OutlinedButton.icon(
                      onPressed: isConnected ? _addCustomProviderImage : null,
                      icon: const Icon(Icons.add),
                      label: Text(l10n.addCustomQr),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: _isLoadingRemote
                      ? const Center(child: CircularProgressIndicator())
                      : allProviders.isEmpty
                          ? const Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.qr_code, size: 84, color: Colors.grey),
                                  SizedBox(height: 12),
                                  Text(
                                    '收银机当前未配置收款码，请点击上方按钮选择图片上传',
                                    style: TextStyle(color: Colors.grey),
                                  ),
                                ],
                              ),
                            )
                          : ListView.separated(
                              itemCount: allProviders.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final provider = allProviders[index];
                                final pendingFile = _pendingFiles[provider];
                                final remoteBytes = _remoteQrs[provider];
                                final label = _providerLabel(provider, l10n);

                                return Card(
                                  child: Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          child: Container(
                                            width: 112,
                                            height: 112,
                                            color: Colors.white,
                                            child: pendingFile != null
                                                ? Image.file(
                                                    pendingFile,
                                                    fit: BoxFit.contain,
                                                  )
                                                : Image.memory(
                                                    remoteBytes!,
                                                    fit: BoxFit.contain,
                                                  ),
                                          ),
                                        ),
                                        const SizedBox(width: 16),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                label,
                                                style: const TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                pendingFile != null
                                                    ? (remoteBytes != null
                                                        ? '已选择新图片，点击下方按钮将覆盖原收款码'
                                                        : '待上传到收银机')
                                                    : '已在收银机生效',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: pendingFile != null
                                                      ? Colors.orange.shade800
                                                      : Colors.green.shade700,
                                                ),
                                              ),
                                              const SizedBox(height: 10),
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 8,
                                                children: [
                                                  OutlinedButton.icon(
                                                    onPressed: _isUploading ||
                                                            !isConnected
                                                        ? null
                                                        : () =>
                                                            _addProviderImage(
                                                              provider,
                                                            ),
                                                    icon: const Icon(
                                                      Icons.swap_horiz,
                                                      size: 16,
                                                    ),
                                                    label: const Text('更换图片'),
                                                  ),
                                                  if (pendingFile != null)
                                                    TextButton(
                                                      onPressed: _isUploading
                                                          ? null
                                                          : () => setState(
                                                                () =>
                                                                    _pendingFiles
                                                                        .remove(
                                                                  provider,
                                                                ),
                                                              ),
                                                      child: const Text('取消本次更改'),
                                                    ),
                                                  if (remoteBytes != null)
                                                    TextButton.icon(
                                                      onPressed: _isUploading ||
                                                              !isConnected
                                                          ? null
                                                          : () =>
                                                              _deleteRemoteQr(
                                                                provider,
                                                              ),
                                                      style: TextButton.styleFrom(
                                                        foregroundColor:
                                                            Colors.red,
                                                      ),
                                                      icon: const Icon(
                                                        Icons.delete_outline,
                                                        size: 16,
                                                      ),
                                                      label: const Text('从终端删除'),
                                                    ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                ),
                const SizedBox(height: 12),
                if (_isUploading)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: LinearProgressIndicator(),
                  ),
                FilledButton.icon(
                  onPressed: canUpload ? _uploadImages : null,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: Text(
                    _pendingFiles.isEmpty
                        ? l10n.uploadToServer
                        : '${l10n.uploadToServer} (${_pendingFiles.length})',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
