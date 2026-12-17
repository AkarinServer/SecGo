import 'package:intl/intl.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/product.dart';
import 'package:material_ui/material_ui.dart';

class NoBarcodeProductsDialog extends StatefulWidget {
  final ValueChanged<Product> onAdd;
  final Map<String, int> initialQuantities;

  const NoBarcodeProductsDialog({
    super.key,
    required this.onAdd,
    this.initialQuantities = const {},
  });

  @override
  State<NoBarcodeProductsDialog> createState() => _NoBarcodeProductsDialogState();
}

class _NoBarcodeProductsDialogState extends State<NoBarcodeProductsDialog> {
  late final Future<List<Product>> _futureProducts;
  late final Map<String, int> _quantities;
  String _selectedCategory = '';
  String _query = '';

  @override
  void initState() {
    super.initState();
    _futureProducts = DatabaseHelper.instance.getAllProducts();
    _quantities = Map<String, int>.from(widget.initialQuantities);
  }

  int get _totalAdded => _quantities.values.fold(0, (a, b) => a + b);

  void _handlePick(Product product) {
    widget.onAdd(product);
    setState(() {
      _quantities[product.barcode] = (_quantities[product.barcode] ?? 0) + 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final currencyFormat = NumberFormat.currency(symbol: '¥');

    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(320.0, 980.0);
    final dialogHeight = (screen.height - 32).clamp(320.0, 560.0);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: FutureBuilder<List<Product>>(
          future: _futureProducts,
          builder: (context, snapshot) {
            final all = snapshot.data ?? const <Product>[];
            final noBarcode =
                all.where((p) => p.barcode.startsWith('NB-')).toList(growable: false);
            final categories = <String>[
              l10n.categoryAll,
              ...{
                for (final p in noBarcode)
                  (p.type == null || p.type!.trim().isEmpty)
                      ? l10n.categoryUncategorized
                      : p.type!.trim(),
              }
            ]..sort((a, b) {
                if (a == l10n.categoryAll) return -1;
                if (b == l10n.categoryAll) return 1;
                if (a == l10n.categoryUncategorized) return 1;
                if (b == l10n.categoryUncategorized) return -1;
                return a.toLowerCase().compareTo(b.toLowerCase());
              });

            final effectiveCategory =
                _selectedCategory.isEmpty ? l10n.categoryAll : _selectedCategory;
            final filtered = noBarcode.where((p) {
              final name = p.name.toLowerCase();
              final q = _query.trim().toLowerCase();
              if (q.isNotEmpty && !name.contains(q)) return false;
              if (effectiveCategory == l10n.categoryAll) return true;
              final type = p.type?.trim();
              if (effectiveCategory == l10n.categoryUncategorized) {
                return type == null || type.isEmpty;
              }
              return type == effectiveCategory;
            }).toList()
              ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.noBarcodeProductsTitle,
                          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                      if (_totalAdded > 0)
                        Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: Chip(
                            avatar: const Icon(Icons.shopping_cart_outlined, size: 18),
                            label: Text('当前已选 $_totalAdded 件'),
                          ),
                        ),
                      FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('选好了'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 200,
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  l10n.categories,
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                            Expanded(
                              child: ListView.builder(
                                itemCount: categories.length,
                                itemBuilder: (context, index) {
                                  final c = categories[index];
                                  final selected = c == effectiveCategory;
                                  return ListTile(
                                    dense: true,
                                    selected: selected,
                                    selectedTileColor:
                                        theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
                                    title: Text(c),
                                    onTap: () => setState(() => _selectedCategory = c),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              TextField(
                                decoration: InputDecoration(
                                  prefixIcon: const Icon(Icons.search),
                                  hintText: l10n.searchProducts,
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                                onChanged: (v) => setState(() => _query = v),
                              ),
                              const SizedBox(height: 12),
                              Expanded(
                                child: snapshot.connectionState == ConnectionState.waiting
                                    ? const Center(child: CircularProgressIndicator())
                                    : filtered.isEmpty
                                        ? Center(child: Text(l10n.noBarcodeProductsEmpty))
                                        : GridView.builder(
                                            gridDelegate:
                                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                              maxCrossAxisExtent: 230,
                                              mainAxisSpacing: 12,
                                              crossAxisSpacing: 12,
                                              childAspectRatio: 1.75,
                                            ),
                                            itemCount: filtered.length,
                                            itemBuilder: (context, index) {
                                              final p = filtered[index];
                                              final qty = _quantities[p.barcode] ?? 0;
                                              return Stack(
                                                clipBehavior: Clip.none,
                                                children: [
                                                  Positioned.fill(
                                                    child: OutlinedButton(
                                                      onPressed: () => _handlePick(p),
                                                      style: OutlinedButton.styleFrom(
                                                        backgroundColor: qty > 0
                                                            ? theme.colorScheme.primaryContainer
                                                                .withValues(alpha: 0.35)
                                                            : theme.colorScheme.surfaceContainerLow,
                                                        side: BorderSide(
                                                          color: qty > 0
                                                              ? theme.colorScheme.primary
                                                              : theme.colorScheme.outlineVariant,
                                                          width: qty > 0 ? 2 : 1,
                                                        ),
                                                        padding: const EdgeInsets.symmetric(
                                                          horizontal: 12,
                                                          vertical: 10,
                                                        ),
                                                        shape: RoundedRectangleBorder(
                                                          borderRadius: BorderRadius.circular(14),
                                                        ),
                                                      ),
                                                      child: Column(
                                                        mainAxisAlignment: MainAxisAlignment.center,
                                                        children: [
                                                          Text(
                                                            p.name,
                                                            textAlign: TextAlign.center,
                                                            maxLines: 2,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: theme.textTheme.titleMedium
                                                                ?.copyWith(
                                                              fontWeight: FontWeight.bold,
                                                            ),
                                                          ),
                                                          if (p.size != null &&
                                                              p.size!.trim().isNotEmpty) ...[
                                                            const SizedBox(height: 2),
                                                            Text(
                                                              p.size!.trim(),
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: theme.textTheme.bodySmall
                                                                  ?.copyWith(
                                                                color: theme
                                                                    .colorScheme.onSurfaceVariant,
                                                              ),
                                                            ),
                                                          ],
                                                          const SizedBox(height: 6),
                                                          Text(
                                                            currencyFormat.format(p.price),
                                                            style: const TextStyle(
                                                              fontSize: 18,
                                                              color: Colors.red,
                                                              fontWeight: FontWeight.bold,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                  if (qty > 0)
                                                    Positioned(
                                                      top: 6,
                                                      right: 6,
                                                      child: Container(
                                                        padding: const EdgeInsets.symmetric(
                                                          horizontal: 8,
                                                          vertical: 2,
                                                        ),
                                                        decoration: BoxDecoration(
                                                          color: theme.colorScheme.primary,
                                                          borderRadius: BorderRadius.circular(999),
                                                        ),
                                                        child: Text(
                                                          '×$qty',
                                                          style: TextStyle(
                                                            color: theme.colorScheme.onPrimary,
                                                            fontWeight: FontWeight.bold,
                                                            fontSize: 12,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              );
                                            },
                                          ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
