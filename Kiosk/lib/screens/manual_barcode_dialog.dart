import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:material_ui/material_ui.dart';

class ManualBarcodeDialog extends StatefulWidget {
  const ManualBarcodeDialog({super.key});

  @override
  State<ManualBarcodeDialog> createState() => _ManualBarcodeDialogState();
}

class _ManualBarcodeDialogState extends State<ManualBarcodeDialog> {
  String _input = '';
  bool _showAlphaPrefixes = false;
  List<Product> _suggestions = [];
  bool _isLoading = false;
  final _db = DatabaseHelper.instance;

  void _onKeyTap(String key) {
    setState(() {
      _input += key;
    });
    _search();
  }

  void _onBackspace() {
    if (_input.isNotEmpty) {
      setState(() {
        _input = _input.substring(0, _input.length - 1);
      });
      _search();
    }
  }

  void _onClear() {
    setState(() {
      _input = '';
      _suggestions = [];
    });
  }

  bool get _canConfirm {
    final trimmed = _input.trim();
    if (trimmed.isEmpty) return false;
    if (_suggestions.length == 1) return true;
    return _suggestions
        .any((p) => p.barcode.toLowerCase() == trimmed.toLowerCase());
  }

  Future<void> _onConfirmSubmit() async {
    final trimmed = _input.trim();
    if (trimmed.isEmpty) return;

    final exact = await _db.getProduct(trimmed);
    if (exact != null && mounted) {
      _onProductSelected(exact);
      return;
    }
    if (_suggestions.length == 1 && mounted) {
      _onProductSelected(_suggestions.first);
    }
  }

  Future<void> _search() async {
    if (_input.isEmpty) {
      setState(() {
        _suggestions = [];
      });
      return;
    }

    setState(() => _isLoading = true);
    try {
      final results = await _db.searchProducts(_input);
      if (mounted) {
        setState(() {
          _suggestions = results;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _onProductSelected(Product product) {
    Navigator.pop(context, product);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final k = KioskColors.of(context);
    final screen = MediaQuery.sizeOf(context);
    final isWide = screen.width >= 760 && screen.height >= 380;
    final dialogWidth =
        (screen.width - 32).clamp(320.0, isWide ? 880.0 : 560.0);
    final dialogHeight =
        (screen.height - 32).clamp(340.0, isWide ? 494.0 : 600.0);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      backgroundColor: k.bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KioskTheme.rLg),
        side: BorderSide(color: k.ruleHard, width: 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            // 54dp Top Bar
            Container(
              height: 54,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: k.panel,
                border: Border(bottom: BorderSide(color: k.ruleHard)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.inputBarcode,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: k.ink,
                    ),
                  ),
                  KioskHardwareButton(
                    onTap: () => Navigator.pop(context),
                    width: 34,
                    height: 34,
                    invertOnPress: true,
                    child: Center(
                      child: Icon(Icons.close, size: 18, color: k.ink),
                    ),
                  ),
                ],
              ),
            ),

            // Body
            Expanded(
              child: isWide
                  ? Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: _buildSearchPane(k, l10n),
                          ),
                        ),
                        Container(
                          width: 362,
                          decoration: BoxDecoration(
                            color: k.panel,
                            border: Border(
                              left: BorderSide(color: k.ruleHard),
                            ),
                          ),
                          padding: const EdgeInsets.all(16),
                          child: _buildKeypadPane(k, l10n),
                        ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          Expanded(
                            flex: 5,
                            child: _buildSearchPane(k, l10n),
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            flex: 6,
                            child: _buildKeypadPane(k, l10n),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchPane(KioskColors k, AppLocalizations l10n) {
    final hasInput = _input.isNotEmpty;
    return Column(
      children: [
        // Sharp bordered display box (56dp)
        Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: k.panel,
            borderRadius: BorderRadius.circular(KioskTheme.rMd),
            border: Border.all(
              color: hasInput ? k.brand : k.lineStrong,
              width: 2,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  hasInput ? _input : '输入条码或后 4 位尾号',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: hasInput
                      ? KioskTheme.mono(
                          fontSize: 23,
                          fontWeight: FontWeight.w700,
                          color: k.ink,
                          letterSpacing: 2.0,
                        )
                      : TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: k.ink3,
                        ),
                ),
              ),
              if (hasInput) ...[
                const SizedBox(width: 8),
                KioskHardwareButton(
                  onTap: _onClear,
                  borderRadius: KioskTheme.rSm,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Text(
                    '清空',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: k.ink2,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: k.card,
              borderRadius: BorderRadius.circular(KioskTheme.rMd),
              border: Border.all(color: k.lineStrong),
            ),
            clipBehavior: Clip.antiAlias,
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : !hasInput
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text(
                            '使用右侧数字键盘输入条码或条码尾号，系统将实时匹配本地商品库',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 14, color: k.ink2),
                          ),
                        ),
                      )
                    : _suggestions.isEmpty
                        ? Center(
                            child: Text(
                              l10n.productNotFound(_input),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: k.err,
                              ),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _suggestions.length,
                            separatorBuilder: (_, _) =>
                                Divider(height: 1, color: k.line),
                            itemBuilder: (context, index) {
                              final p = _suggestions[index];
                              final meta = [
                                p.barcode,
                                if (p.brand != null && p.brand!.isNotEmpty)
                                  p.brand!,
                                if (p.size != null && p.size!.isNotEmpty)
                                  p.size!,
                              ].join(' · ');

                              return KioskHardwareButton(
                                onTap: () => _onProductSelected(p),
                                borderRadius: 0,
                                customBorder: const Border(),
                                invertOnPress: true,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            p.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w700,
                                              color: k.ink,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            meta,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: KioskTheme.mono(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: k.ink3,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Text(
                                      '¥${p.price.toStringAsFixed(2)}',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: k.brand,
                                        fontFeatures: KioskTheme.tabular,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
          ),
        ),
      ],
    );
  }

  Widget _buildKeypadPane(KioskColors k, AppLocalizations l10n) {
    const rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
    ];

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'KEYPAD',
              style: KioskTheme.mono(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: k.ink3,
                letterSpacing: 1.8,
              ),
            ),
            GestureDetector(
              onTap: () =>
                  setState(() => _showAlphaPrefixes = !_showAlphaPrefixes),
              behavior: HitTestBehavior.opaque,
              child: Text(
                _showAlphaPrefixes ? '隐藏字母前缀' : '+ NB- / 字母前缀',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: k.brand,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_showAlphaPrefixes) ...[
          Row(
            children: [
              for (final prefix in ['NB-', 'A', 'B', 'C']) ...[
                if (prefix != 'NB-') const SizedBox(width: 6),
                Expanded(
                  child: KioskHardwareButton(
                    onTap: () => _onKeyTap(prefix),
                    height: 36,
                    backgroundColor: k.brandTint,
                    borderColor: k.brandBorder,
                    invertOnPress: true,
                    child: Center(
                      child: Text(
                        prefix,
                        style: KioskTheme.mono(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: k.brand,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
        ],
        for (final row in rows) ...[
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < row.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: KioskHardwareButton(
                      onTap: () => _onKeyTap(row[i]),
                      invertOnPress: true,
                      child: Center(
                        child: Text(
                          row[i],
                          style: KioskTheme.mono(
                            fontSize: 23,
                            fontWeight: FontWeight.w700,
                            color: k.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: KioskHardwareButton(
                  onTap: _onClear,
                  backgroundColor: k.subtle,
                  invertOnPress: true,
                  child: Center(
                    child: Text(
                      l10n.clear,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: k.ink2,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: KioskHardwareButton(
                  onTap: () => _onKeyTap('0'),
                  invertOnPress: true,
                  child: Center(
                    child: Text(
                      '0',
                      style: KioskTheme.mono(
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: KioskHardwareButton(
                  onTap: _onBackspace,
                  backgroundColor: k.subtle,
                  invertOnPress: true,
                  child: Center(
                    child: Icon(
                      Icons.backspace_outlined,
                      size: 20,
                      color: k.ink,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        KioskBrandCta(
          onTap: _canConfirm ? _onConfirmSubmit : null,
          height: 50,
          borderRadius: KioskTheme.rMd,
          child: Center(
            child: Text(
              l10n.confirm,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
