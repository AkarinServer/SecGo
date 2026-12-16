import 'package:intl/intl.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/product.dart';
import 'package:manager/screens/product_form_screen.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:material_ui/material_ui.dart';

enum _ProductSortMode { recent, name, priceAsc, priceDesc, lowStock }

class ProductListScreen extends StatefulWidget {
  const ProductListScreen({super.key});

  @override
  State<ProductListScreen> createState() => _ProductListScreenState();
}

class _ProductListScreenState extends State<ProductListScreen> {
  static const String _filterAll = '__ALL__';
  static const String _filterNoBarcode = '__NO_BARCODE__';

  List<Product> _products = [];
  List<Product> _filteredProducts = [];
  List<String> _categories = [];
  String _selectedFilter = _filterAll;
  _ProductSortMode _sortMode = _ProductSortMode.recent;
  bool _isLoading = false;
  bool _isSyncing = false;

  final KioskConnectionService _connectionService = KioskConnectionService();
  final KioskClientService _kioskService = KioskClientService();
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _connectionService.addListener(_onConnectionChange);
    _searchController.addListener(_applyFiltersAndSort);
    _loadProducts();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChange);
    _searchController.dispose();
    super.dispose();
  }

  void _onConnectionChange() {
    if (mounted) setState(() {});
  }

  void _applyFiltersAndSort() {
    final query = _searchController.text.trim().toLowerCase();
    final filtered = _products.where((p) {
      if (_selectedFilter == _filterNoBarcode && !p.barcode.startsWith('NB-')) {
        return false;
      } else if (_selectedFilter != _filterAll &&
          _selectedFilter != _filterNoBarcode &&
          (p.type?.trim() ?? '') != _selectedFilter) {
        return false;
      }
      if (query.isEmpty) return true;
      final name = p.name.toLowerCase();
      final barcode = p.barcode.toLowerCase();
      final pinyin = p.pinyin?.toLowerCase() ?? '';
      final initials = p.initials?.toLowerCase() ?? '';
      final brand = p.brand?.toLowerCase() ?? '';
      final type = p.type?.toLowerCase() ?? '';
      return name.contains(query) ||
          barcode.contains(query) ||
          pinyin.contains(query) ||
          initials.contains(query) ||
          brand.contains(query) ||
          type.contains(query);
    }).toList();

    switch (_sortMode) {
      case _ProductSortMode.recent:
        filtered.sort((a, b) => b.lastUpdated.compareTo(a.lastUpdated));
        break;
      case _ProductSortMode.name:
        filtered.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        break;
      case _ProductSortMode.priceAsc:
        filtered.sort((a, b) => a.price.compareTo(b.price));
        break;
      case _ProductSortMode.priceDesc:
        filtered.sort((a, b) => b.price.compareTo(a.price));
        break;
      case _ProductSortMode.lowStock:
        filtered.sort((a, b) {
          final sa = a.stock ?? 999999;
          final sb = b.stock ?? 999999;
          return sa.compareTo(sb);
        });
        break;
    }

    if (mounted) {
      setState(() => _filteredProducts = filtered);
    }
  }

  Future<void> _loadProducts() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    try {
      final products = await DatabaseHelper.instance.getAllProducts();
      final catSet = <String>{
        for (final p in products)
          if (p.type != null && p.type!.trim().isNotEmpty) p.type!.trim(),
      };
      final sortedCats = catSet.toList()..sort();
      if (!mounted) return;
      _products = products;
      _categories = sortedCats;
      _isLoading = false;
      _applyFiltersAndSort();
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoading = false);
    }
  }

  Future<void> _syncNow() async {
    final kiosk = _connectionService.connectedKiosk;
    if (kiosk == null || _isSyncing) return;
    setState(() => _isSyncing = true);
    final ok = await _kioskService.bidirectionalSync(kiosk.ip, kiosk.port, kiosk.pin);
    await _loadProducts();
    if (!mounted) return;
    setState(() => _isSyncing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '双向同步完成（含增删改）' : '同步失败，请检查网络连接')),
    );
  }

  Future<void> _navigateToAddEdit({String? barcode}) async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProductFormScreen(initialBarcode: barcode),
      ),
    );
    if (result == true) {
      await _loadProducts();
    }
  }

  Future<bool> _confirmDelete(Product product) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteProductTitle),
        content: Text(l10n.deleteProductMessage(product.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _deleteProduct(Product product) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      // Soft-delete (tombstone) so deletion propagates reliably on bidirectional sync
      await DatabaseHelper.instance.softDeleteProduct(product.barcode);
      final connectedKiosk = _connectionService.connectedKiosk;
      var msg = '已在本地标记删除，连上收银机后将自动同步';
      if (connectedKiosk != null) {
        final ok = await _kioskService.bidirectionalSync(
          connectedKiosk.ip,
          connectedKiosk.port,
          connectedKiosk.pin,
        );
        msg = ok ? l10n.deleteSuccess : l10n.deleteSyncFailed;
      }
      await _loadProducts();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (_) {
      await _loadProducts();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.deleteFailed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isConnected = _connectionService.hasConnectedKiosk;
    final currencyFormat = NumberFormat.currency(symbol: '¥');

    return Scaffold(
      appBar: AppBar(
        title: Text('${l10n.addProduct} (${_filteredProducts.length})'),
        actions: [
          if (isConnected)
            IconButton(
              icon: _isSyncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync),
              tooltip: '与收银机双向同步',
              onPressed: _isSyncing ? null : _syncNow,
            ),
          PopupMenuButton<_ProductSortMode>(
            icon: const Icon(Icons.sort),
            tooltip: '排序方式',
            initialValue: _sortMode,
            onSelected: (mode) {
              _sortMode = mode;
              _applyFiltersAndSort();
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: _ProductSortMode.recent, child: Text('按最近更新')),
              PopupMenuItem(value: _ProductSortMode.name, child: Text('按商品名称')),
              PopupMenuItem(value: _ProductSortMode.priceAsc, child: Text('按价格从低到高')),
              PopupMenuItem(value: _ProductSortMode.priceDesc, child: Text('按价格从高到低')),
              PopupMenuItem(value: _ProductSortMode.lowStock, child: Text('低库存优先')),
            ],
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (!isConnected)
                  Container(
                    width: double.infinity,
                    color: Colors.amber.withValues(alpha: 0.16),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: const Text(
                      '离线模式：可直接浏览和增删改商品，连上收银机后点击右上角同步。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      labelText: l10n.searchProducts,
                      prefixIcon: const Icon(Icons.search),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: const Text('全部'),
                          selected: _selectedFilter == _filterAll,
                          onSelected: (_) {
                            _selectedFilter = _filterAll;
                            _applyFiltersAndSort();
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: const Text('无条码'),
                          selected: _selectedFilter == _filterNoBarcode,
                          onSelected: (_) {
                            _selectedFilter = _filterNoBarcode;
                            _applyFiltersAndSort();
                          },
                        ),
                      ),
                      for (final cat in _categories)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(cat),
                            selected: _selectedFilter == cat,
                            onSelected: (_) {
                              _selectedFilter = cat;
                              _applyFiltersAndSort();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: _filteredProducts.isEmpty
                      ? Center(child: Text(l10n.noProductsFound))
                      : ListView.builder(
                          itemCount: _filteredProducts.length,
                          itemBuilder: (context, index) {
                            final product = _filteredProducts[index];
                            final metaParts = <String>[
                              product.barcode,
                              if (product.type != null && product.type!.trim().isNotEmpty)
                                product.type!.trim(),
                              if (product.size != null && product.size!.trim().isNotEmpty)
                                product.size!.trim(),
                            ];
                            final lowStock = product.stock != null && product.stock! <= 5;
                            final tile = ListTile(
                              key: ValueKey(product.barcode),
                              title: Text(product.name),
                              subtitle: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      metaParts.join(' · '),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (product.stock != null)
                                    Container(
                                      padding:
                                          const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: (lowStock ? Colors.orange : Colors.teal)
                                            .withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '库存 ${product.stock}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: lowStock
                                              ? Colors.orange.shade900
                                              : Colors.teal.shade800,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              trailing: Text(
                                currencyFormat.format(product.price),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                              onTap: () => _navigateToAddEdit(barcode: product.barcode),
                            );

                            return Dismissible(
                              key: ValueKey('dismiss_${product.barcode}'),
                              direction: DismissDirection.endToStart,
                              confirmDismiss: (_) => _confirmDelete(product),
                              onDismissed: (_) {
                                setState(() {
                                  _products.remove(product);
                                  _filteredProducts.removeAt(index);
                                });
                                _deleteProduct(product);
                              },
                              background: const SizedBox.shrink(),
                              secondaryBackground: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.symmetric(horizontal: 20),
                                color: Colors.red,
                                child: Text(
                                  l10n.delete,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                              child: tile,
                            );
                          },
                        ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _navigateToAddEdit(),
        child: const Icon(Icons.add),
      ),
    );
  }
}
