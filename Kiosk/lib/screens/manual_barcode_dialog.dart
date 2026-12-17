import 'package:intl/intl.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/product.dart';
import 'package:material_ui/material_ui.dart';

class ManualBarcodeDialog extends StatefulWidget {
  const ManualBarcodeDialog({super.key});

  @override
  State<ManualBarcodeDialog> createState() => _ManualBarcodeDialogState();
}

class _ManualBarcodeDialogState extends State<ManualBarcodeDialog> {
  String _input = '';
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final currencyFormat = NumberFormat.currency(symbol: '¥');
    final screen = MediaQuery.sizeOf(context);
    final isWide = screen.width >= 760 && screen.height >= 380;
    final dialogWidth = (screen.width - 32).clamp(320.0, isWide ? 940.0 : 580.0);
    final dialogHeight = (screen.height - 32).clamp(340.0, isWide ? 520.0 : 620.0);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 10),
              child: Row(
                children: [
                  Icon(Icons.dialpad_rounded, color: colors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.inputBarcode,
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: isWide
                  ? Row(
                      children: [
                        Expanded(
                          flex: 11,
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: _buildSearchPane(context, l10n, currencyFormat),
                          ),
                        ),
                        VerticalDivider(
                          width: 1,
                          color: colors.outlineVariant.withValues(alpha: 0.6),
                        ),
                        Expanded(
                          flex: 9,
                          child: Container(
                            color: colors.surfaceContainerLow,
                            padding: const EdgeInsets.all(16),
                            child: _buildKeypadPane(context, l10n),
                          ),
                        ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          Expanded(
                            flex: 5,
                            child: _buildSearchPane(context, l10n, currencyFormat),
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            flex: 6,
                            child: _buildKeypadPane(context, l10n),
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

  Widget _buildSearchPane(
    BuildContext context,
    AppLocalizations l10n,
    NumberFormat currencyFormat,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest,
            border: Border.all(
              color: _input.isEmpty ? colors.outlineVariant : colors.primary,
              width: _input.isEmpty ? 1 : 1.5,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            _input.isEmpty ? '请输入条码或条码尾号' : _input,
            style: TextStyle(
              fontSize: 26,
              color: _input.isEmpty ? colors.onSurfaceVariant : colors.onSurface,
              letterSpacing: _input.isEmpty ? 0 : 2,
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _suggestions.isEmpty
                  ? Center(
                      child: Text(
                        _input.isEmpty ? '输入数字后将实时匹配商品' : l10n.productNotFound(_input),
                        style: TextStyle(color: colors.onSurfaceVariant, fontSize: 15),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _suggestions.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final product = _suggestions[index];
                        return Card(
                          margin: EdgeInsets.zero,
                          elevation: 0,
                          color: colors.surfaceContainerLow,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: colors.outlineVariant),
                          ),
                          child: ListTile(
                            leading: Icon(Icons.shopping_bag_outlined, color: colors.primary),
                            title: Text(
                              product.name,
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                product.barcode,
                                if (product.brand != null && product.brand!.isNotEmpty)
                                  product.brand!,
                                if (product.size != null && product.size!.isNotEmpty)
                                  product.size!,
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Text(
                              currencyFormat.format(product.price),
                              style: const TextStyle(
                                fontSize: 18,
                                color: Colors.red,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            onTap: () => _onProductSelected(product),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildKeypadPane(BuildContext context, AppLocalizations l10n) {
    final colors = Theme.of(context).colorScheme;
    final rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
    ];

    return Column(
      children: [
        for (final row in rows) ...[
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < row.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(child: _buildKey(context, row[i])),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: _buildActionButton(
                  l10n.clear,
                  colors.secondaryContainer,
                  _onClear,
                  textColor: colors.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: _buildKey(context, '0')),
              const SizedBox(width: 8),
              Expanded(child: _buildBackspace(context)),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 52,
          child: Row(
            children: [
              Expanded(
                flex: 2,
                child: _buildActionButton(
                  l10n.confirm,
                  Colors.green.shade600,
                  _onConfirmSubmit,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildActionButton(
                  l10n.close,
                  colors.secondaryContainer,
                  () => Navigator.pop(context),
                  textColor: colors.onSecondaryContainer,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildKey(BuildContext context, String label, {VoidCallback? onTap}) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: InkWell(
        onTap: onTap ?? () => _onKeyTap(label),
        borderRadius: BorderRadius.circular(12),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBackspace(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: InkWell(
        onTap: _onBackspace,
        borderRadius: BorderRadius.circular(12),
        child: Center(
          child: Icon(Icons.backspace_outlined, size: 26, color: colors.onSurface),
        ),
      ),
    );
  }

  Widget _buildActionButton(
    String label,
    Color color,
    VoidCallback onTap, {
    Color textColor = Colors.white,
  }) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Center(
          child: Text(
            label,
            style: TextStyle(fontSize: 18, color: textColor, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }
}
