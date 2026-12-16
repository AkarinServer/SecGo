import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:material_ui/material_ui.dart';

class KioskStoreConfigScreen extends StatefulWidget {
  final Kiosk kiosk;

  const KioskStoreConfigScreen({super.key, required this.kiosk});

  @override
  State<KioskStoreConfigScreen> createState() => _KioskStoreConfigScreenState();
}

class _KioskStoreConfigScreenState extends State<KioskStoreConfigScreen> {
  final KioskClientService _client = KioskClientService();

  final _storeNameCtrl = TextEditingController();
  final _kioskIdCtrl = TextEditingController();
  final _welcomeCtrl = TextEditingController();
  final _bagPriceCtrl = TextEditingController(text: '0.50');
  final _idleMinutesCtrl = TextEditingController(text: '3');

  String _scanMode = 'usb_hid';
  bool _voiceEnabled = true;
  bool _bagEnabled = true;
  bool _backgroundServerEnabled = true;

  bool _isLoading = true;
  bool _isSaving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void dispose() {
    _storeNameCtrl.dispose();
    _kioskIdCtrl.dispose();
    _welcomeCtrl.dispose();
    _bagPriceCtrl.dispose();
    _idleMinutesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    final cfg = await _client.fetchStoreConfig(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
    );
    if (!mounted) return;
    if (cfg == null) {
      setState(() {
        _isLoading = false;
        _error = '无法拉取终端门店配置，请确认收银机在线。';
      });
      return;
    }

    _storeNameCtrl.text = (cfg['storeName'] ?? '').toString();
    _kioskIdCtrl.text = (cfg['kioskId'] ?? '').toString();
    _welcomeCtrl.text = (cfg['welcomeMessage'] ?? '').toString();
    final bagPrice = (cfg['bagPrice'] as num?)?.toDouble() ?? 0.50;
    _bagPriceCtrl.text = bagPrice.toStringAsFixed(2);
    _idleMinutesCtrl.text = ((cfg['idleTimeoutMinutes'] as num?)?.toInt() ?? 3).toString();
    _scanMode = (cfg['scanMode'] ?? 'usb_hid').toString();
    _voiceEnabled = cfg['voiceEnabled'] as bool? ?? true;
    _bagEnabled = cfg['bagEnabled'] as bool? ?? true;
    _backgroundServerEnabled = cfg['backgroundServerEnabled'] as bool? ?? true;

    setState(() => _isLoading = false);
  }

  Future<void> _saveConfig() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    final res = await _client.updateStoreConfig(
      widget.kiosk.ip,
      widget.kiosk.port,
      widget.kiosk.pin,
      {
        'storeName': _storeNameCtrl.text.trim(),
        'kioskId': _kioskIdCtrl.text.trim(),
        'welcomeMessage': _welcomeCtrl.text.trim(),
        'scanMode': _scanMode,
        'voiceEnabled': _voiceEnabled,
        'bagEnabled': _bagEnabled,
        'bagPrice': double.tryParse(_bagPriceCtrl.text.trim()) ?? 0.50,
        'idleTimeoutMinutes': int.tryParse(_idleMinutesCtrl.text.trim()) ?? 3,
        'backgroundServerEnabled': _backgroundServerEnabled,
      },
    );
    if (!mounted) return;
    setState(() => _isSaving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.success ? '门店配置已下发至收银机并生效' : '下发失败：${res.message ?? ""}'),
      ),
    );
    if (res.success) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('门店与收银配置 (${widget.kiosk.name ?? widget.kiosk.ip})'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _isSaving ? null : _loadConfig,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      ElevatedButton(onPressed: _loadConfig, child: const Text('重试')),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TextField(
                      controller: _storeNameCtrl,
                      decoration: const InputDecoration(
                        labelText: '门店名称',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _kioskIdCtrl,
                      decoration: const InputDecoration(
                        labelText: '收银机编号（如 0001）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _welcomeCtrl,
                      decoration: const InputDecoration(
                        labelText: '屏保欢迎语',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text('扫码方式', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'usb_hid', label: Text('USB扫码枪')),
                        ButtonSegment(value: 'camera', label: Text('前置摄像头')),
                        ButtonSegment(value: 'manual_only', label: Text('仅触屏')),
                      ],
                      selected: {_scanMode},
                      onSelectionChanged: (v) => setState(() => _scanMode = v.first),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('扫码音效与语音播报'),
                      subtitle: const Text('扫码滴声、待付金额播报与支付成功语音'),
                      value: _voiceEnabled,
                      onChanged: (v) => setState(() => _voiceEnabled = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('显示购物袋一键加购'),
                      value: _bagEnabled,
                      onChanged: (v) => setState(() => _bagEnabled = v),
                    ),
                    if (_bagEnabled) ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: _bagPriceCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: '购物袋单价（元）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: _idleMinutesCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '屏保及闲置清购物车时长（分钟）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('后台常驻同步服务'),
                      subtitle: const Text('允许手机随时连上查账与改价'),
                      value: _backgroundServerEnabled,
                      onChanged: (v) => setState(() => _backgroundServerEnabled = v),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: _isSaving ? null : _saveConfig,
                      icon: _isSaving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save),
                      label: const Text('保存并下发到收银机'),
                    ),
                  ],
                ),
    );
  }
}
