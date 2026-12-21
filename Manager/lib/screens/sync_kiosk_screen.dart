import 'dart:convert';
import 'dart:io';

import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class SyncKioskScreen extends StatefulWidget {
  const SyncKioskScreen({super.key});

  @override
  State<SyncKioskScreen> createState() => _SyncKioskScreenState();
}

class _SyncKioskScreenState extends State<SyncKioskScreen> {
  final KioskClientService _kioskService = KioskClientService();
  final TextEditingController _ipController = TextEditingController();
  final TextEditingController _portController = TextEditingController(text: '8081');
  final TextEditingController _pinController = TextEditingController();

  MobileScannerController? _scannerController;
  bool _cameraEnabled = false;
  bool _isSyncing = false;
  bool _isDiscovering = false;
  List<DiscoveredKiosk> _discovered = [];
  String? _statusMessage;

  bool get _isDesktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    if (!_isDesktop) {
      _enableCamera();
    }
    _discoverLanKiosks();
  }

  void _enableCamera() {
    if (_scannerController != null) return;
    _scannerController = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      formats: const [BarcodeFormat.qrCode],
    );
    _cameraEnabled = true;
  }

  void _disableCamera() {
    _scannerController?.dispose();
    _scannerController = null;
    _cameraEnabled = false;
  }

  Future<void> _discoverLanKiosks() async {
    if (_isDiscovering) return;
    setState(() => _isDiscovering = true);
    final found = await _kioskService.discoverLanKiosks();
    if (!mounted) return;
    setState(() {
      _discovered = found;
      _isDiscovering = false;
      if (found.isNotEmpty && _ipController.text.trim().isEmpty) {
        _ipController.text = found.first.ip;
        _portController.text = found.first.port.toString();
      }
    });
  }

  Future<void> _pairDiscovered(DiscoveredKiosk target) async {
    if (_isSyncing) return;
    final storedPin = await _findStoredPin(target.ip, target.deviceId);
    final pin = storedPin ?? await _promptForPin();
    if (!mounted || pin == null) return;
    await _pairWithKiosk(target.ip, target.port, pin, name: target.storeName);
  }

  @override
  void dispose() {
    _scannerController?.dispose();
    _ipController.dispose();
    _portController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _onQrDetect(BarcodeCapture capture) async {
    if (_isSyncing) return;
    final List<Barcode> barcodes = capture.barcodes;
    if (barcodes.isNotEmpty && barcodes.first.rawValue != null) {
      final String code = barcodes.first.rawValue!;
      debugPrint('SyncKioskScreen qrDetected len=${code.length}');
      try {
        final Map<String, dynamic> data = jsonDecode(code);
        if (data.containsKey('ip') && data.containsKey('port')) {
          final ip = data['ip']?.toString();
          final portValue = data['port'];
          final port = portValue is int
              ? portValue
              : int.tryParse(portValue?.toString() ?? '');
          if (ip == null || ip.isEmpty || port == null) {
            if (mounted) {
              setState(() {
                _isSyncing = false;
                _statusMessage = AppLocalizations.of(context)!.pairFailed;
              });
            }
            return;
          }
          final deviceId = data['deviceId'] as String?;
          final qrPin = data['pin']?.toString().trim();
          setState(() {
            _isSyncing = true;
            _statusMessage = AppLocalizations.of(context)!.enterPinPrompt;
          });
          final storedPin = await _findStoredPin(ip, deviceId);
          final pin = (qrPin != null && qrPin.length >= 4)
              ? qrPin
              : (storedPin ?? await _promptForPin());
          if (!mounted) return;
          if (pin == null) {
            setState(() {
              _isSyncing = false;
              _statusMessage = null;
            });
            return;
          }
          await _pairWithKiosk(ip, port, pin);
        }
      } catch (e) {
        debugPrint('SyncKioskScreen qrDecodeFailed err=$e');
        if (mounted) {
          setState(() {
            _isSyncing = false;
            _statusMessage = null;
          });
        }
      }
    }
  }

  Future<String?> _findStoredPin(String ip, String? deviceId) async {
    final kiosks = await DatabaseHelper.instance.getAllKiosks();
    for (final kiosk in kiosks) {
      if (deviceId != null && kiosk.deviceId == deviceId) return kiosk.pin;
      if (kiosk.ip == ip) return kiosk.pin;
    }
    return null;
  }

  Future<String?> _promptForPin() async {
    final l10n = AppLocalizations.of(context)!;
    final controller = TextEditingController();
    String? errorText;
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(l10n.enterPinTitle),
          content: TextField(
            controller: controller,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            onSubmitted: (_) {
              final pin = controller.text.trim();
              if (pin.length < 4) {
                setDialogState(() => errorText = l10n.pinLength);
                return;
              }
              Navigator.pop(context, pin);
            },
            decoration: InputDecoration(
              hintText: l10n.enterPinHint,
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
                final pin = controller.text.trim();
                if (pin.length < 4) {
                  setDialogState(() => errorText = l10n.pinLength);
                  return;
                }
                Navigator.pop(context, pin);
              },
              child: Text(l10n.confirm),
            ),
          ],
        ),
      ),
    );
    return result;
  }

  Future<void> _pairWithKiosk(
    String ip,
    int port,
    String pin, {
    String? name,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _isSyncing = true;
      _statusMessage = l10n.pairingKiosk(ip);
    });

    try {
      final debugResult = await _kioskService.fetchDeviceIdDebug(ip, port, pin);
      final fetchedDeviceId = debugResult.deviceId;
      final success = fetchedDeviceId != null;

      if (!mounted) return;
      if (success) {
        String? resolvedName = name;
        if (resolvedName == null || resolvedName.isEmpty) {
          final cfg = await _kioskService.fetchStoreConfig(ip, port, pin);
          resolvedName = cfg?['storeName']?.toString();
        }

        await DatabaseHelper.instance.insertKiosk(
          Kiosk(
            ip: ip,
            port: port,
            pin: pin,
            name: resolvedName,
            lastSynced: DateTime.now().millisecondsSinceEpoch,
            deviceId: fetchedDeviceId,
          ),
        );
        if (!mounted) return;

        // Immediately pull product catalog from kiosk so freshly paired Manager isn't empty.
        setState(() => _statusMessage = '已配对，正在双向同步商品目录...');
        final synced = await _kioskService.bidirectionalSync(ip, port, pin);
        final allKiosks = await DatabaseHelper.instance.getAllKiosks();
        for (final k in allKiosks) {
          if ((k.deviceId != null && k.deviceId == fetchedDeviceId) || k.ip == ip) {
            if (k.id != null) {
              KioskConnectionService().selectKiosk(k.id!);
            }
            break;
          }
        }
        await KioskConnectionService().refresh();
        if (!mounted) return;

        messenger.showSnackBar(
          SnackBar(
            content: Text(
              synced ? '${l10n.pairSuccess}，已自动同步商品目录' : '${l10n.pairSuccess}（商品同步稍后可在工作台重试）',
            ),
          ),
        );
        navigator.pop(true);
      } else {
        setState(() {
          _isSyncing = false;
          final err = debugResult.error;
          _statusMessage = err == null || err.isEmpty ? l10n.pairFailed : err;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSyncing = false;
        _statusMessage = '${l10n.pairFailed}: $e';
      });
      messenger.showSnackBar(
        SnackBar(content: Text('${l10n.pairFailed}：$e')),
      );
    }
  }

  Future<void> _submitInlineManualPair() async {
    if (_isSyncing) return;
    final ip = _ipController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    final pin = _pinController.text.trim();
    if (ip.isEmpty || port == null) {
      setState(() => _statusMessage = '请填写正确的收银机 IP 与端口');
      return;
    }
    if (pin.length < 4) {
      setState(() => _statusMessage = AppLocalizations.of(context)!.pinLength);
      return;
    }
    await _pairWithKiosk(ip, port, pin);
  }

  Future<void> _manualPairDialog() async {
    if (_isSyncing) return;
    final l10n = AppLocalizations.of(context)!;
    final ipController = TextEditingController(text: _ipController.text);
    final portController = TextEditingController(text: '8081');

    final pin = await _promptForPin();
    if (!mounted || pin == null) return;

    final result = await showDialog<({String ip, int port})>(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: Text(l10n.pairKioskTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ipController,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(labelText: l10n.ipLabel),
            ),
            TextField(
              controller: portController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: l10n.portLabel),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () {
              final ip = ipController.text.trim();
              final port = int.tryParse(portController.text.trim());
              if (ip.isEmpty || port == null) {
                Navigator.pop(context);
                return;
              }
              Navigator.pop(context, (ip: ip, port: port));
            },
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );

    if (!mounted || result == null) return;
    await _pairWithKiosk(result.ip, result.port, pin);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (_isDesktop && !_cameraEnabled) {
      return _buildDesktopPairingView(context, l10n);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.pairKioskTitle),
        actions: [
          if (_isDesktop)
            TextButton.icon(
              onPressed: () => setState(_disableCamera),
              icon: const Icon(Icons.close),
              label: const Text('关闭摄像头'),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_scannerController != null)
            Expanded(
              flex: 2,
              child: MobileScanner(
                controller: _scannerController!,
                onDetect: _onQrDetect,
              ),
            ),
          Expanded(
            flex: 1,
            child: Center(
              child: _isSyncing
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 20),
                        Text(_statusMessage ?? l10n.scanBarcode),
                      ],
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(l10n.scanKioskHint),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed:
                                    _isDiscovering ? null : _discoverLanKiosks,
                                icon: _isDiscovering
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.radar, size: 18),
                                label: const Text('扫描局域网终端'),
                              ),
                              TextButton(
                                onPressed: _manualPairDialog,
                                child: Text(l10n.manualPair),
                              ),
                            ],
                          ),
                          if (_discovered.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            for (final d in _discovered)
                              Card(
                                child: ListTile(
                                  dense: true,
                                  leading: const Icon(
                                    Icons.tablet_android,
                                    color: Colors.green,
                                  ),
                                  title: Text(
                                    '${d.storeName ?? "SecGo Kiosk"}${d.kioskId != null ? " (#${d.kioskId})" : ""}',
                                  ),
                                  subtitle: Text('${d.ip}:${d.port}'),
                                  trailing: FilledButton.tonal(
                                    onPressed: () => _pairDiscovered(d),
                                    child: const Text('配对'),
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopPairingView(BuildContext context, AppLocalizations l10n) {
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.pairKioskTitle),
        actions: [
          TextButton.icon(
            onPressed: () => setState(_enableCamera),
            icon: const Icon(Icons.qr_code_scanner, size: 18),
            label: const Text('使用摄像头扫码'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              // LAN Discovery Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.radar, size: 22),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              '局域网自动发现终端',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed:
                                _isDiscovering ? null : _discoverLanKiosks,
                            icon: _isDiscovering
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.refresh, size: 18),
                            label: const Text('重新扫描'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_isDiscovering && _discovered.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: Center(child: Text('正在局域网广播探测收银机…')),
                        )
                      else if (_discovered.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            '未自动探测到收银机，请确认与收银机在同一局域网，或直接在下方输入 IP 连接。',
                            style: TextStyle(color: Colors.grey, fontSize: 13),
                          ),
                        )
                      else
                        for (final d in _discovered)
                          Card(
                            elevation: 0,
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerLow,
                            child: ListTile(
                              leading: const Icon(
                                Icons.tablet_android,
                                color: Colors.green,
                              ),
                              title: Text(
                                '${d.storeName ?? "SecGo Kiosk"}${d.kioskId != null ? " · UNIT ${d.kioskId}" : ""}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              subtitle: Text('${d.ip}:${d.port}'),
                              trailing: FilledButton(
                                onPressed: _isSyncing
                                    ? null
                                    : () => _pairDiscovered(d),
                                child: const Text('一键配对'),
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Direct Manual Connect Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '手动输入 IP 与 PIN 连接',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: _ipController,
                              decoration: const InputDecoration(
                                labelText: '收银机 IP 地址',
                                hintText: '例如 192.168.31.137',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 1,
                            child: TextField(
                              controller: _portController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: '端口',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _pinController,
                        obscureText: true,
                        keyboardType: TextInputType.number,
                        onSubmitted: (_) => _submitInlineManualPair(),
                        decoration: const InputDecoration(
                          labelText: '收银机管理员 PIN 码（4–6 位）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      if (_statusMessage != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _statusMessage!,
                          style: TextStyle(
                            color: _isSyncing
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _isSyncing ? null : _submitInlineManualPair,
                        icon: _isSyncing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.link),
                        label: const Text('连接并配对终端'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
