import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/product.dart';
import 'package:manager/screens/product_form_screen.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/cloud_local_sync_service.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:manager/services/product_csv_service.dart';
import 'package:manager/theme/manager_theme.dart';
import 'package:manager/widgets/manager_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
    CloudAuthService.instance.addListener(_onConnectionChange);
    _searchController.addListener(_applyFiltersAndSort);
    _loadProducts();
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChange);
    CloudAuthService.instance.removeListener(_onConnectionChange);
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
    final cloudSignedIn = CloudAuthService.instance.isSignedIn;
    if ((kiosk == null && !cloudSignedIn) || _isSyncing) return;
    setState(() => _isSyncing = true);
    var lanOk = false;
    var cloudOk = false;
    if (kiosk != null) {
      lanOk = await _kioskService.bidirectionalSync(kiosk.ip, kiosk.port, kiosk.pin);
    }
    if (cloudSignedIn) {
      cloudOk = await CloudLocalSyncService.instance.syncCatalogWithCloud();
    }
    await _loadProducts();
    if (!mounted) return;
    setState(() => _isSyncing = false);
    final parts = <String>[];
    if (kiosk != null) parts.add(lanOk ? '收银机同步成功' : '收银机同步失败');
    if (cloudSignedIn) parts.add(cloudOk ? '云端同步成功' : '云端同步失败');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(parts.join(' · '))),
    );
  }

  Future<void> _exportProductsCsv() async {
    final target = _filteredProducts;
    if (target.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _products.isEmpty ? '当前没有可导出的商品' : '当前筛选条件下没有可导出的商品',
          ),
        ),
      );
      return;
    }
    final csv = ProductCsvService.exportProductsToCsv(target);
    final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final fileName = 'secgo_products_$ts.csv';
    final isDesktop =
        Platform.isMacOS || Platform.isWindows || Platform.isLinux;

    String? savedPath;
    try {
      if (isDesktop) {
        final saveLoc = await getSaveLocation(
          suggestedName: fileName,
          acceptedTypeGroups: const [
            XTypeGroup(label: 'CSV 商品表 (.csv)', extensions: ['csv']),
          ],
        );
        if (saveLoc == null) return;
        await File(saveLoc.path).writeAsString(csv);
        savedPath = saveLoc.path;
      } else {
        final dir = await getApplicationSupportDirectory();
        final exportDir = Directory(p.join(dir.path, 'exports'));
        if (!await exportDir.exists()) {
          await exportDir.create(recursive: true);
        }
        final file = File(p.join(exportDir.path, fileName));
        await file.writeAsString(csv);
        savedPath = file.path;
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出 CSV 失败：$e')),
      );
      return;
    }

    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('商品 CSV 已导出'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('共导出 ${target.length} 件商品，可直接用 Excel / Numbers 批量修改售价、进价、库存和分类后再导回。'),
            if (savedPath != null) ...[
              const SizedBox(height: 10),
              Text('保存路径：\n$savedPath', style: const TextStyle(fontSize: 12)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: csv));
              if (ctx.mounted) {
                Navigator.pop(ctx);
                messenger.showSnackBar(
                  const SnackBar(content: Text('已复制 CSV 内容到剪贴板')),
                );
              }
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('复制 CSV'),
          ),
        ],
      ),
    );
  }

  Future<void> _importProductsCsv() async {
    const typeGroup = XTypeGroup(
      label: 'CSV 商品表 (.csv)',
      extensions: ['csv', 'txt'],
    );
    final picked = await openFile(acceptedTypeGroups: [typeGroup]);
    if (picked == null || !mounted) return;

    String raw;
    try {
      raw = await File(picked.path).readAsString();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('读取 CSV 文件失败（请确认保存为 UTF-8 编码）：$e')),
      );
      return;
    }

    final parsed = ProductCsvService.parseProductsFromCsv(raw);
    if (!mounted) return;
    if (parsed.products.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            parsed.errors.isEmpty
                ? 'CSV 中未解析到有效商品'
                : '解析失败：${parsed.errors.first}',
          ),
        ),
      );
      return;
    }

    final existingMap = {for (final p in _products) p.barcode: p};
    final toImport = <Product>[];
    var newCount = 0;
    var updateCount = 0;
    for (final prod in parsed.products) {
      final existing = existingMap[prod.barcode];
      if (existing != null) {
        updateCount++;
        final stockChanged = prod.stock != existing.stock;
        toImport.add(
          prod.copyWith(
            metaUpdatedAt: prod.lastUpdated,
            stockUpdatedAt: stockChanged ? prod.lastUpdated : existing.stockUpdatedAt,
            lastUpdated: prod.lastUpdated >= existing.stockUpdatedAt
                ? prod.lastUpdated
                : existing.stockUpdatedAt,
          ),
        );
      } else {
        newCount++;
        toImport.add(prod);
      }
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认批量导入商品 CSV'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('文件：${p.basename(picked.path)}'),
              const SizedBox(height: 8),
              Text('有效商品：${parsed.products.length} 件（新增 $newCount 件，更新 $updateCount 件）'),
              if (parsed.errors.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '已跳过异常行（${parsed.errors.length} 条）：\n${parsed.errors.take(5).join('\n')}',
                  style: const TextStyle(color: Colors.orange, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认导入'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSyncing = true);
    var syncMsg = '已导入 ${toImport.length} 件商品到本地（离线模式，连上收银机后同步）';
    try {
      await DatabaseHelper.instance.upsertProductsBatch(toImport);

      final kiosk = _connectionService.connectedKiosk;
      final cloudSignedIn = CloudAuthService.instance.isSignedIn;
      var lanOk = false;
      var cloudOk = false;
      if (kiosk != null) {
        lanOk = await _kioskService.pushProductsToKiosk(
          kiosk.ip,
          kiosk.port,
          kiosk.pin,
          toImport,
        );
      }
      if (cloudSignedIn) {
        cloudOk = await CloudLocalSyncService.instance.pushProductsIfSignedIn(toImport);
      }
      if (kiosk != null || cloudSignedIn) {
        final targets = <String>[];
        if (kiosk != null) targets.add(lanOk ? '收银机' : '收银机失败');
        if (cloudSignedIn) targets.add(cloudOk ? '云端' : '云端失败');
        syncMsg = '已导入 ${toImport.length} 件商品（同步：${targets.join(" / ")}）';
      }
      await _loadProducts();
    } catch (e) {
      syncMsg = '导入失败：$e';
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(syncMsg)));
  }

  Future<void> _quickEditPriceStock(Product product) async {
    final priceCtrl = TextEditingController(text: product.price.toStringAsFixed(2));
    final costCtrl = TextEditingController(
      text: product.costPrice != null ? product.costPrice!.toStringAsFixed(2) : '',
    );
    final stockCtrl = TextEditingController(
      text: product.stock != null ? product.stock.toString() : '',
    );
    String? errorText;

    final updated = await showDialog<Product>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('快捷调价 · ${product.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: priceCtrl,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: '售价（元）',
                  border: const OutlineInputBorder(),
                  errorText: errorText,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: costCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: '进价（可选）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: stockCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: '库存（可选）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final pVal = double.tryParse(priceCtrl.text.trim());
                if (pVal == null || !pVal.isFinite || pVal < 0) {
                  setDialogState(() => errorText = '请输入合法售价');
                  return;
                }
                final cText = costCtrl.text.trim();
                double? parsedCost;
                if (cText.isNotEmpty) {
                  parsedCost = double.tryParse(cText);
                  if (parsedCost == null || !parsedCost.isFinite || parsedCost < 0) {
                    setDialogState(() => errorText = '请输入合法进价（非负数字）');
                    return;
                  }
                  parsedCost = double.parse(parsedCost.toStringAsFixed(2));
                }
                final sText = stockCtrl.text.trim();
                int? parsedStock;
                if (sText.isNotEmpty) {
                  parsedStock = int.tryParse(sText);
                  if (parsedStock == null || parsedStock < 0) {
                    setDialogState(() => errorText = '请输入合法库存（非负整数）');
                    return;
                  }
                }
                final now = DateTime.now().millisecondsSinceEpoch;
                final stockChanged = parsedStock != product.stock;
                final nextStockAt = stockChanged ? now : product.stockUpdatedAt;
                final nextLastUpdated = now >= nextStockAt ? now : nextStockAt;
                Navigator.pop(
                  ctx,
                  Product(
                    barcode: product.barcode,
                    name: product.name,
                    price: double.parse(pVal.toStringAsFixed(2)),
                    lastUpdated: nextLastUpdated,
                    metaUpdatedAt: now,
                    stockUpdatedAt: nextStockAt,
                    brand: product.brand,
                    size: product.size,
                    type: product.type,
                    pinyin: product.pinyin,
                    initials: product.initials,
                    costPrice: parsedCost,
                    stock: parsedStock,
                    deleted: false,
                  ),
                );
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (updated == null || !mounted) return;

    await DatabaseHelper.instance.upsertProduct(updated);
    final kiosk = _connectionService.connectedKiosk;
    final cloudSignedIn = CloudAuthService.instance.isSignedIn;
    var lanOk = true;
    var cloudOk = true;
    if (kiosk != null) {
      lanOk = await _kioskService.pushProductsToKiosk(
        kiosk.ip,
        kiosk.port,
        kiosk.pin,
        [updated],
      );
    }
    if (cloudSignedIn) {
      cloudOk = await CloudLocalSyncService.instance.pushProductsIfSignedIn([updated]);
    }
    await _loadProducts();
    if (!mounted) return;
    final allOk = lanOk && cloudOk;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          allOk
              ? '已更新「${updated.name}」售价 ¥${updated.price.toStringAsFixed(2)}'
              : '已保存到本地，但部分同步失败（请手动点击同步）',
        ),
      ),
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
      final cloudSignedIn = CloudAuthService.instance.isSignedIn;
      var msg = '已在本地标记删除，连上收银机或登录云端后将自动同步';
      var lanOk = true;
      var cloudOk = true;
      if (connectedKiosk != null) {
        lanOk = await _kioskService.bidirectionalSync(
          connectedKiosk.ip,
          connectedKiosk.port,
          connectedKiosk.pin,
        );
      }
      if (cloudSignedIn) {
        cloudOk = await CloudLocalSyncService.instance.deleteProductIfSignedIn(product.barcode);
      }
      if (connectedKiosk != null || cloudSignedIn) {
        msg = (lanOk && cloudOk) ? l10n.deleteSuccess : l10n.deleteSyncFailed;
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
    final isCloudSignedIn = CloudAuthService.instance.isSignedIn;
    final currencyFormat = NumberFormat.currency(symbol: '¥');

    return Scaffold(
      appBar: AppBar(
        title: Text('${l10n.addProduct} (${_filteredProducts.length})'),
        actions: [
          if (isConnected || isCloudSignedIn)
            IconButton(
              icon: _isSyncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync),
              tooltip: isConnected && isCloudSignedIn
                  ? '同步收银机与云端'
                  : (isConnected ? '与收银机双向同步' : '与云端双向同步'),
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
          PopupMenuButton<String>(
            icon: const Icon(Icons.import_export),
            tooltip: 'CSV 批量导入 / 导出',
            onSelected: (value) {
              if (value == 'export') {
                _exportProductsCsv();
              } else if (value == 'import') {
                _importProductsCsv();
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'export',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.download_outlined),
                  title: Text('导出商品库 CSV'),
                ),
              ),
              PopupMenuItem(
                value: 'import',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.upload_file_outlined),
                  title: Text('批量导入 CSV 更新'),
                ),
              ),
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
                    color: isCloudSignedIn
                        ? ManagerPalette.of(context).infoTint
                        : ManagerPalette.of(context).warnTint,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Row(
                      children: [
                        Icon(
                          isCloudSignedIn ? Icons.cloud_done_outlined : Icons.wifi_off_rounded,
                          size: 15,
                          color: isCloudSignedIn
                              ? ManagerPalette.of(context).info
                              : ManagerPalette.of(context).warn,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isCloudSignedIn
                                ? '云端模式：增删改将实时写入云端并自动推送至门店收银机。'
                                : '离线模式：可直接浏览和增删改商品，连上收银机或登录云端后点击右上角同步。',
                            style: TextStyle(
                              fontSize: 12,
                              color: ManagerPalette.of(context).ink,
                            ),
                          ),
                        ),
                      ],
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
                                    ManagerStatusPill(
                                      label: '库存 ${product.stock}',
                                      color: lowStock
                                          ? ManagerPalette.of(context).warn
                                          : ManagerPalette.of(context).ok,
                                      backgroundColor: lowStock
                                          ? ManagerPalette.of(context).warnTint
                                          : ManagerPalette.of(context).okTint,
                                    ),
                                ],
                              ),
                              trailing: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => _quickEditPriceStock(product),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        currencyFormat.format(product.price),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 15,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        Icons.edit_outlined,
                                        size: 14,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                    ],
                                  ),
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
