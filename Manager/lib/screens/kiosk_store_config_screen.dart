import 'package:manager/db/database_helper.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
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
  String _themeMode = 'light';
  bool _standbyDimEnabled = true;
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
    _idleMinutesCtrl.text =
        ((cfg['idleTimeoutMinutes'] as num?)?.toInt() ?? 3).toString();
    _scanMode = (cfg['scanMode'] ?? 'usb_hid').toString();
    final rawTheme = (cfg['themeMode'] ?? 'light').toString().toLowerCase();
    _themeMode =
        (rawTheme == 'dark' || rawTheme == 'system') ? rawTheme : 'light';
    _standbyDimEnabled = cfg['standbyDimEnabled'] as bool? ?? true;
    _voiceEnabled = cfg['voiceEnabled'] as bool? ?? true;
    _bagEnabled = cfg['bagEnabled'] as bool? ?? true;
    _backgroundServerEnabled = cfg['backgroundServerEnabled'] as bool? ?? true;

    setState(() => _isLoading = false);
  }

  Future<void> _saveConfig() async {
    if (_isSaving) return;

    final bagPrice = double.tryParse(_bagPriceCtrl.text.trim());
    if (bagPrice == null || !bagPrice.isFinite || bagPrice < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('购物袋价格无效，请输入大于等于 0 的数字')),
      );
      return;
    }
    final idleMinutes = int.tryParse(_idleMinutesCtrl.text.trim());
    if (idleMinutes == null || idleMinutes < 1 || idleMinutes > 60) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('闲置待机时长必须在 1 到 60 分钟之间')),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final res = await _client.updateStoreConfig(
        widget.kiosk.ip,
        widget.kiosk.port,
        widget.kiosk.pin,
        {
          'storeName': _storeNameCtrl.text.trim(),
          'kioskId': _kioskIdCtrl.text.trim(),
          'welcomeMessage': _welcomeCtrl.text.trim(),
          'scanMode': _scanMode,
          'themeMode': _themeMode,
          'standbyDimEnabled': _standbyDimEnabled,
          'voiceEnabled': _voiceEnabled,
          'bagEnabled': _bagEnabled,
          'bagPrice': double.parse(bagPrice.toStringAsFixed(2)),
          'idleTimeoutMinutes': idleMinutes,
          'backgroundServerEnabled': _backgroundServerEnabled,
        },
      );
      final newStoreName = _storeNameCtrl.text.trim();
      if (res.success && newStoreName.isNotEmpty && newStoreName != widget.kiosk.name) {
        await DatabaseHelper.instance.updateKiosk(
          Kiosk(
            id: widget.kiosk.id,
            ip: widget.kiosk.ip,
            port: widget.kiosk.port,
            pin: widget.kiosk.pin,
            name: newStoreName,
            lastSynced: widget.kiosk.lastSynced,
            deviceId: widget.kiosk.deviceId,
          ),
        );
        await KioskConnectionService().refresh();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.success ? '门店与显示配置已下发至收银机并生效' : '下发失败：${res.message ?? ""}',
          ),
        ),
      );
      if (res.success) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('下发配置失败：$e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('门店与显示配置 (${widget.kiosk.name ?? widget.kiosk.ip})'),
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
                      ElevatedButton(
                        onPressed: _loadConfig,
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: ListView(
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
                        labelText: '收银机编号（如 01 / A8DC）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _welcomeCtrl,
                      decoration: const InputDecoration(
                        labelText: '待机屏保引导语',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      '界面显示主题',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'light', label: Text('纯净亮白')),
                        ButtonSegment(value: 'dark', label: Text('深色模式')),
                        ButtonSegment(value: 'system', label: Text('跟随系统')),
                      ],
                      selected: {_themeMode},
                      onSelectionChanged: (v) =>
                          setState(() => _themeMode = v.first),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('待机屏保自动降亮度'),
                      subtitle: const Text('进入待机屏保后调低 LCD 背光节能护屏，轻触或扫码恢复'),
                      value: _standbyDimEnabled,
                      onChanged: (v) => setState(() => _standbyDimEnabled = v),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '扫码输入方式',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'usb_hid', label: Text('USB扫码枪')),
                        ButtonSegment(value: 'camera', label: Text('外接摄像头')),
                        ButtonSegment(value: 'manual_only', label: Text('仅触屏')),
                      ],
                      selected: {_scanMode},
                      onSelectionChanged: (v) =>
                          setState(() => _scanMode = v.first),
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
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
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
                        labelText: '闲置清购物车与屏保时长（分钟）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('后台常驻同步服务'),
                      subtitle: const Text('允许 Manager App 及后续 Web 端随时远程管理'),
                      value: _backgroundServerEnabled,
                      onChanged: (v) =>
                          setState(() => _backgroundServerEnabled = v),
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
              ),
            ),
    );
  }
}
