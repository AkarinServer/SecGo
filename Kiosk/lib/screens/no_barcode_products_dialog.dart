import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:material_ui/material_ui.dart';

class NoBarcodeProductsDialog extends StatefulWidget {
  final ValueChanged<Product> onAdd;
  final ValueChanged<Product>? onRemove;
  final Map<String, int> initialQuantities;

  const NoBarcodeProductsDialog({
    super.key,
    required this.onAdd,
    this.onRemove,
    this.initialQuantities = const {},
  });

  @override
  State<NoBarcodeProductsDialog> createState() =>
      _NoBarcodeProductsDialogState();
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

  int get _noBarcodeSelectedCount => _quantities.entries
      .where((e) => e.key.startsWith('NB-') && e.key != 'NB-SHOPPING-BAG')
      .fold(0, (a, e) => a + e.value);

  void _handleAdd(Product product) {
    widget.onAdd(product);
    setState(() {
      _quantities[product.barcode] = (_quantities[product.barcode] ?? 0) + 1;
    });
  }

  void _handleRemove(Product product) {
    final current = _quantities[product.barcode] ?? 0;
    if (current <= 0) return;
    widget.onRemove?.call(product);
    setState(() {
      if (current <= 1) {
        _quantities.remove(product.barcode);
      } else {
        _quantities[product.barcode] = current - 1;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final k = KioskColors.of(context);
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 36).clamp(320.0, 1000.0);
    final dialogHeight = (screen.height - 36).clamp(340.0, 548.0);
    final isWide = dialogWidth >= 640;

    return Dialog(
      insetPadding: const EdgeInsets.all(18),
      backgroundColor: k.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KioskTheme.rLg),
        side: BorderSide(color: k.ruleHard, width: 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: FutureBuilder<List<Product>>(
          future: _futureProducts,
          builder: (context, snapshot) {
            final all = snapshot.data ?? const <Product>[];
            final noBarcode = all
                .where((p) => p.barcode.startsWith('NB-'))
                .toList(growable: false);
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

            final effectiveCategory = _selectedCategory.isEmpty
                ? l10n.categoryAll
                : _selectedCategory;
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
              ..sort(
                (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
              );

            return Column(
              children: [
                // 56dp Sharp Top Bar
                Container(
                  height: 56,
                  decoration: BoxDecoration(
                    color: k.bg,
                    border: Border(bottom: BorderSide(color: k.ruleHard)),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(width: 20),
                      Text(
                        l10n.noBarcodeProductsTitle,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: k.panel,
                          borderRadius: BorderRadius.circular(KioskTheme.rSm),
                          border: Border.all(color: k.line),
                        ),
                        child: RichText(
                          text: TextSpan(
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: k.ink2,
                              fontFeatures: KioskTheme.tabular,
                            ),
                            children: [
                              const TextSpan(text: '已选无条码 '),
                              TextSpan(
                                text: '$_noBarcodeSelectedCount',
                                style: KioskTheme.mono(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: k.brand,
                                ),
                              ),
                              const TextSpan(text: ' 件'),
                            ],
                          ),
                        ),
                      ),
                      const Spacer(),
                      // Compact search box on wide screens
                      if (isWide && noBarcode.length > 6) ...[
                        SizedBox(
                          width: 200,
                          height: 36,
                          child: TextField(
                            style: TextStyle(fontSize: 13, color: k.ink),
                            decoration: InputDecoration(
                              hintText: l10n.searchProducts,
                              prefixIcon: Icon(
                                Icons.search,
                                size: 17,
                                color: k.ink3,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 0,
                              ),
                            ),
                            onChanged: (v) => setState(() => _query = v),
                          ),
                        ),
                        const SizedBox(width: 14),
                      ],
                      // Flush right orange CTA
                      KioskBrandCta(
                        onTap: () => Navigator.pop(context),
                        height: 56,
                        borderRadius: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: const Center(
                          child: Text(
                            '选好了 ✓',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Main Split Body
                Expanded(
                  child: Row(
                    children: [
                      // Left Category Rail (164dp)
                      Container(
                        width: isWide ? 168 : 116,
                        decoration: BoxDecoration(
                          color: k.bg,
                          border: Border(right: BorderSide(color: k.ruleHard)),
                        ),
                        child: ListView.builder(
                          itemCount: categories.length,
                          itemBuilder: (context, index) {
                            final c = categories[index];
                            final active = c == effectiveCategory;
                            return GestureDetector(
                              onTap: () =>
                                  setState(() => _selectedCategory = c),
                              behavior: HitTestBehavior.opaque,
                              child: Container(
                                height: 52,
                                decoration: BoxDecoration(
                                  color: active
                                      ? k.brandTint
                                      : Colors.transparent,
                                  border: Border(
                                    bottom: BorderSide(color: k.line),
                                  ),
                                ),
                                child: Stack(
                                  children: [
                                    if (active)
                                      Positioned(
                                        left: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: 4,
                                        child: Container(color: k.brand),
                                      ),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                        ),
                                        child: Text(
                                          c,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: active ? k.brand : k.ink2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),

                      // Right Product Grid
                      Expanded(
                        child: snapshot.connectionState ==
                                ConnectionState.waiting
                            ? const Center(child: CircularProgressIndicator())
                            : filtered.isEmpty
                                ? Center(
                                    child: Text(
                                      l10n.noBarcodeProductsEmpty,
                                      style: TextStyle(
                                        fontSize: 15,
                                        color: k.ink2,
                                      ),
                                    ),
                                  )
                                : GridView.builder(
                                    padding: const EdgeInsets.all(14),
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: isWide ? 3 : 2,
                                      mainAxisSpacing: 10,
                                      crossAxisSpacing: 10,
                                      mainAxisExtent: 136,
                                    ),
                                    itemCount: filtered.length,
                                    itemBuilder: (context, index) {
                                      final p = filtered[index];
                                      final qty = _quantities[p.barcode] ?? 0;
                                      return _buildProductCard(k, p, qty);
                                    },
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

  Widget _buildProductCard(KioskColors k, Product p, int qty) {
    final selected = qty > 0;
    final categoryLabel =
        (p.type != null && p.type!.trim().isNotEmpty) ? p.type!.trim() : '无条码';
    final sizeLabel =
        (p.size != null && p.size!.trim().isNotEmpty) ? p.size!.trim() : '';

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: selected ? k.brandTint : k.card,
        borderRadius: BorderRadius.circular(KioskTheme.rLg),
        border: Border.all(
          color: selected ? k.brand : k.lineStrong,
          width: selected ? 1.5 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          GestureDetector(
            onTap: () => _handleAdd(p),
            behavior: HitTestBehavior.opaque,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        categoryLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: k.ink3,
                        ),
                      ),
                    ),
                    if (sizeLabel.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        sizeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: k.ink3,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  p.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: k.ink,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '¥${p.price.toStringAsFixed(2)}',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: selected ? k.brand : k.ink,
                  fontFeatures: KioskTheme.tabular,
                ),
              ),
              if (selected)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.onRemove != null)
                      KioskHardwareButton(
                        onTap: () => _handleRemove(p),
                        width: 34,
                        height: 34,
                        invertOnPress: true,
                        child: Center(
                          child: Text(
                            '−',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: k.ink,
                              height: 1.0,
                            ),
                          ),
                        ),
                      ),
                    SizedBox(
                      width: 28,
                      child: Text(
                        '$qty',
                        textAlign: TextAlign.center,
                        style: KioskTheme.mono(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                        ),
                      ),
                    ),
                    KioskBrandCta(
                      onTap: () => _handleAdd(p),
                      width: 34,
                      height: 34,
                      borderRadius: KioskTheme.rMd,
                      padding: EdgeInsets.zero,
                      child: const Center(
                        child: Text(
                          '+',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              else
                KioskHardwareButton(
                  onTap: () => _handleAdd(p),
                  height: 34,
                  backgroundColor: k.panel,
                  invertOnPress: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Center(
                    child: Text(
                      '+ 加入',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
