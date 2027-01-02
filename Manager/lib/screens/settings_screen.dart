import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/services/settings_service.dart';
import 'package:manager/theme/manager_theme.dart';
import 'package:manager/widgets/manager_ui.dart';
import 'package:material_ui/material_ui.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final SettingsService _settingsService = SettingsService();
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _appCodeController = TextEditingController();
  bool _isLoading = true;
  bool _obscureAppCode = true;

  bool get _hasBundledEnvAppCode =>
      dotenv.isInitialized && (dotenv.env['ALI_CLOUD_APP_CODE']?.trim().isNotEmpty ?? false);

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _urlController.dispose();
    _appCodeController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final url = await _settingsService.getApiUrl();
    final appCode = await _settingsService.getApiAppCode();
    if (!mounted) return;
    _urlController.text = url;
    _appCodeController.text = appCode;
    setState(() {
      _isLoading = false;
    });
  }

  Future<void> _saveSettings() async {
    await _settingsService.setApiUrl(_urlController.text);
    await _settingsService.setApiAppCode(_appCodeController.text);
    if (mounted) {
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.settingsSaved)),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final p = ManagerPalette.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsTitle)),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    ManagerSurfaceCard(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '阿里云条码商品查询（局域网 / 离线模式）',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: p.ink,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '登录云端控制台时默认优先走云端代理查询，无需在本地填写 AppCode；'
                            '仅在未登录云端（纯局域网直连收银机）时使用以下本地配置直接请求阿里云接口（需当前设备可访问公网）。',
                            style: TextStyle(fontSize: 12.5, color: p.ink2, height: 1.45),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _urlController,
                            decoration: InputDecoration(
                              labelText: l10n.productApiUrlLabel,
                              hintText: l10n.productApiUrlHint,
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: '恢复默认地址',
                                icon: const Icon(Icons.restore_rounded),
                                onPressed: () {
                                  _urlController.text = SettingsService.defaultUniversalApiUrl;
                                },
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _appCodeController,
                            obscureText: _obscureAppCode,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: '阿里云 AppCode（可选）',
                              hintText: _hasBundledEnvAppCode
                                  ? '留空将使用内置 .env 配置'
                                  : '请输入阿里云市场条码查询 APPCODE',
                              helperText: _hasBundledEnvAppCode
                                  ? '当前安装包已内置默认 .env AppCode；如需覆盖请在此填写。'
                                  : '公开安装包默认不含 AppCode，局域网模式使用自动获取商品请在此填入。',
                              helperMaxLines: 2,
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: _obscureAppCode ? '显示' : '隐藏',
                                icon: Icon(
                                  _obscureAppCode
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                                onPressed: () =>
                                    setState(() => _obscureAppCode = !_obscureAppCode),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: _saveSettings,
                              child: Text(l10n.save),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
