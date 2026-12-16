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

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        width: 620,
        height: 700,
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  l10n.inputBarcode,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const Divider(),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                border: Border.all(color: colors.outlineVariant),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _input.isEmpty ? '请输入条码或条码尾号' : _input,
                style: TextStyle(
                  fontSize: 30,
                  color: _input.isEmpty ? colors.onSurfaceVariant : colors.onSurface,
                  letterSpacing: 2,
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 12),

            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _suggestions.isEmpty
                      ? Center(
                          child: Text(
                            _input.isEmpty ? '' : l10n.productNotFound(_input),
                            style: TextStyle(color: colors.onSurfaceVariant),
                          ),
                        )
                      : ListView.builder(
                          itemCount: _suggestions.length,
                          itemBuilder: (context, index) {
                            final product = _suggestions[index];
                            return Card(
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              child: ListTile(
                                leading: const Icon(Icons.shopping_bag_outlined),
                                title: Text(
                                  product.name,
                                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                ),
                                subtitle: Text(
                                  [
                                    product.barcode,
                                    if (product.brand != null && product.brand!.isNotEmpty)
                                      product.brand!,
                                    if (product.size != null && product.size!.isNotEmpty)
                                      product.size!,
                                  ].join(' · '),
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
            const SizedBox(height: 12),

            SizedBox(
              height: 300,
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: GridView.count(
                      crossAxisCount: 3,
                      childAspectRatio: 1.5,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        for (var i = 1; i <= 9; i++) _buildKey(context, i.toString()),
                        _buildActionButton(l10n.clear, Colors.orange, _onClear),
                        _buildKey(context, '0'),
                        _buildBackspace(context),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 1,
                    child: Column(
                      children: [
                        Expanded(
                          flex: 2,
                          child: _buildActionButton(l10n.confirm, Colors.green, _onConfirmSubmit),
                        ),
                        const SizedBox(height: 10),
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
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKey(BuildContext context, String label, {VoidCallback? onTap}) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap ?? () => _onKeyTap(label),
        borderRadius: BorderRadius.circular(10),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 28,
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
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: _onBackspace,
        borderRadius: BorderRadius.circular(10),
        child: Center(
          child: Icon(Icons.backspace_outlined, size: 28, color: colors.onSurface),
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
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Center(
          child: Text(
            label,
            style: TextStyle(fontSize: 20, color: textColor, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }
}
