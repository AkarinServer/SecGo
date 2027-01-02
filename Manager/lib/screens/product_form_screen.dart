import 'dart:io';

import 'package:flutter/services.dart';
import 'package:lpinyin/lpinyin.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/product.dart';
import 'package:manager/screens/settings_screen.dart';
import 'package:manager/services/api_service.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/cloud_local_sync_service.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class ProductFormScreen extends StatefulWidget {
  final String? initialBarcode;

  const ProductFormScreen({super.key, this.initialBarcode});

  @override
  State<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends State<ProductFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _barcodeController = TextEditingController();
  final _nameController = TextEditingController();
  final _priceController = TextEditingController();
  final _typeController = TextEditingController();
  final _brandController = TextEditingController();
  final _sizeController = TextEditingController();
  final _costPriceController = TextEditingController();
  final _stockController = TextEditingController();
  final _barcodeFocusNode = FocusNode();
  final _priceFocusNode = FocusNode();

  final ApiService _apiService = ApiService();
  final KioskConnectionService _connectionService = KioskConnectionService();

  bool get _isDesktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  bool _isLoading = false;
  bool _isSaving = false;
  bool _noBarcodeMode = false;
  bool _isEditingExistingNoBarcode = false;
  Product? _loadedProduct;
  List<String> _existingCategories = [];

  @override
  void initState() {
    super.initState();
    _connectionService.addListener(_onConnectionChange);
    CloudAuthService.instance.addListener(_onConnectionChange);
    _priceFocusNode.addListener(() {
      if (!_priceFocusNode.hasFocus) {
        _normalizePriceOnBlur();
      }
    });
    _loadCategories();
    if (widget.initialBarcode != null) {
      _barcodeController.text = widget.initialBarcode!;
      _isEditingExistingNoBarcode = widget.initialBarcode!.startsWith('NB-');
      _noBarcodeMode = _isEditingExistingNoBarcode;
      _loadProduct(widget.initialBarcode!);
    }
  }

  @override
  void dispose() {
    _connectionService.removeListener(_onConnectionChange);
    CloudAuthService.instance.removeListener(_onConnectionChange);
    _barcodeController.dispose();
    _nameController.dispose();
    _priceController.dispose();
    _typeController.dispose();
    _brandController.dispose();
    _sizeController.dispose();
    _costPriceController.dispose();
    _stockController.dispose();
    _barcodeFocusNode.dispose();
    _priceFocusNode.dispose();
    super.dispose();
  }

  void _onConnectionChange() {
    if (mounted) setState(() {});
  }

  Future<void> _loadCategories() async {
    try {
      final cats = await DatabaseHelper.instance.getDistinctCategories();
      if (mounted) {
        setState(() => _existingCategories = cats);
      }
    } catch (_) {}
  }

  Future<void> _loadProduct(String barcode) async {
    setState(() => _isLoading = true);

    final localProduct = await DatabaseHelper.instance.getProduct(barcode, includeDeleted: true);
    Product? product = localProduct;
    var hasLocalOrKioskPrice = localProduct != null;

    if (product == null) {
      final kiosk = _connectionService.connectedKiosk;
      if (kiosk != null) {
        final remoteProduct = await KioskClientService().fetchProductFromKiosk(
          kiosk.ip,
          kiosk.port,
          kiosk.pin,
          barcode,
        );
        if (remoteProduct != null) {
          product = remoteProduct;
          hasLocalOrKioskPrice = true;
        }
      }
    }

    BarcodeLookupOutcome? externalOutcome;
    if (product == null) {
      externalOutcome = await _apiService.lookupProduct(barcode);
      product = externalOutcome.product;
    }

    if (product != null && mounted) {
      _loadedProduct = hasLocalOrKioskPrice ? product : null;
      _nameController.text = product.name;
      _typeController.text = product.type ?? '';
      _brandController.text = product.brand ?? '';
      _sizeController.text = product.size ?? '';
      if (hasLocalOrKioskPrice) {
        _priceController.text = product.price.toStringAsFixed(2);
        _costPriceController.text =
            product.costPrice != null ? product.costPrice!.toStringAsFixed(2) : '';
        _stockController.text = product.stock != null ? product.stock.toString() : '';
      } else {
        _priceController.text = '';
        _costPriceController.text = '';
        _stockController.text = '';
      }
    } else if (externalOutcome != null &&
        externalOutcome.message != null &&
        mounted &&
        widget.initialBarcode == null) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(externalOutcome.message!),
          action: externalOutcome.status == BarcodeLookupStatus.missingAppCode
              ? SnackBarAction(
                  label: '去设置',
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                  },
                )
              : null,
        ),
      );
    }
    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  bool _isPriceValidFinal(String input) {
    final v = input.trim();
    if (v.isEmpty) return false;
    if (v.contains(',')) return false;
    if (v.startsWith('.')) return false;
    if (v.endsWith('.')) return false;
    final ok = RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(v);
    if (!ok) return false;
    final n = double.tryParse(v);
    if (n == null || n.isNaN || n.isInfinite || n < 0) return false;
    return true;
  }

  void _normalizePriceOnBlur() {
    final raw = _priceController.text.trim();
    if (raw.isEmpty) return;
    if (!_isPriceValidFinal(raw)) {
      if (mounted) {
        _formKey.currentState?.validate();
      }
      return;
    }
    final n = double.parse(raw);
    final formatted = n.toStringAsFixed(2);
    if (_priceController.text != formatted) {
      _priceController.value = TextEditingValue(
        text: formatted,
        selection: TextSelection.collapsed(offset: formatted.length),
      );
    }
  }

  Future<void> _scanBarcode() async {
    final String? barcode = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SizedBox(
        height: 420,
        child: MobileScanner(
          controller: MobileScannerController(
            formats: const [
              BarcodeFormat.ean13,
              BarcodeFormat.ean8,
              BarcodeFormat.upcA,
              BarcodeFormat.upcE,
              BarcodeFormat.code128,
              BarcodeFormat.code39,
              BarcodeFormat.code93,
              BarcodeFormat.itf14,
              BarcodeFormat.codabar,
            ],
          ),
          onDetect: (capture) {
            final List<Barcode> barcodes = capture.barcodes;
            if (barcodes.isNotEmpty && barcodes.first.rawValue != null) {
              Navigator.pop(context, barcodes.first.rawValue);
            }
          },
        ),
      ),
    );

    if (barcode != null && mounted) {
      _barcodeController.text = barcode;
      await _loadProduct(barcode);
    }
  }

  void _resetForNextEntry() {
    _barcodeController.clear();
    _nameController.clear();
    _priceController.clear();
    _brandController.clear();
    _sizeController.clear();
    _costPriceController.clear();
    _stockController.clear();
    // Keep _typeController so batch intake of same category is ultra fast
  }

  Future<void> _saveProduct({bool continueScanningNext = false}) async {
    if (_isSaving) return;
    final l10n = AppLocalizations.of(context)!;
    if (!_formKey.currentState!.validate()) {
      if (_priceController.text.trim().isEmpty || !_isPriceValidFinal(_priceController.text)) {
        _priceFocusNode.requestFocus();
      }
      return;
    }

    _normalizePriceOnBlur();
    setState(() => _isSaving = true);

    final barcode = _noBarcodeMode
        ? (_isEditingExistingNoBarcode
            ? _barcodeController.text
            : await DatabaseHelper.instance.getNextNoBarcodeId())
        : _barcodeController.text.trim();

    final name = _nameController.text.trim();
    String? pinyin;
    String? initials;
    if (name.isNotEmpty) {
      pinyin = PinyinHelper.getPinyin(
        name,
        separator: ' ',
        format: PinyinFormat.WITHOUT_TONE,
      ).toLowerCase();
      initials = PinyinHelper.getShortPinyin(name).toLowerCase();
    }

    final typeText = _typeController.text.trim();
    final brandText = _brandController.text.trim();
    final sizeText = _sizeController.text.trim();
    final costText = _costPriceController.text.trim();
    final stockText = _stockController.text.trim();
    double? parsedCost;
    if (costText.isNotEmpty) {
      parsedCost = double.tryParse(costText);
      if (parsedCost == null || !parsedCost.isFinite || parsedCost < 0) {
        if (mounted) {
          setState(() => _isSaving = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('进价格式无效，请输入非负数字')),
          );
        }
        return;
      }
      parsedCost = double.parse(parsedCost.toStringAsFixed(2));
    }
    int? parsedStock;
    if (stockText.isNotEmpty) {
      parsedStock = int.tryParse(stockText);
      if (parsedStock == null || parsedStock < 0) {
        if (mounted) {
          setState(() => _isSaving = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('库存格式无效，请输入非负整数')),
          );
        }
        return;
      }
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = _loadedProduct != null && _loadedProduct!.barcode == barcode
        ? _loadedProduct
        : await DatabaseHelper.instance.getProduct(barcode, includeDeleted: true);
    final stockChanged = prev == null || parsedStock != prev.stock;
    final nextStockAt = stockChanged ? now : prev.stockUpdatedAt;
    final nextLastUpdated = now >= nextStockAt ? now : nextStockAt;

    final product = Product(
      barcode: barcode,
      name: name,
      price: double.parse(_priceController.text.trim()),
      lastUpdated: nextLastUpdated,
      metaUpdatedAt: now,
      stockUpdatedAt: nextStockAt,
      type: typeText.isEmpty ? null : typeText,
      brand: brandText.isEmpty ? null : brandText,
      size: sizeText.isEmpty ? null : sizeText,
      pinyin: pinyin,
      initials: initials,
      costPrice: parsedCost,
      stock: parsedStock,
      deleted: false,
    );

    try {
      await DatabaseHelper.instance.upsertProduct(product);
      await _loadCategories();

      final kiosk = _connectionService.connectedKiosk;
      final cloudSignedIn = CloudAuthService.instance.isSignedIn;
      var syncMessage = l10n.successSave;
      var lanOk = true;
      var cloudOk = true;
      if (kiosk != null) {
        final client = KioskClientService();
        lanOk = await client.pushProductsToKiosk(
          kiosk.ip,
          kiosk.port,
          kiosk.pin,
          [product],
        );
      }
      if (cloudSignedIn) {
        cloudOk = await CloudLocalSyncService.instance.pushProductsIfSignedIn([product]);
      }
      if (kiosk == null && !cloudSignedIn) {
        syncMessage = '已离线保存到本地，连接收银机或登录云端后将自动同步';
      } else if (!lanOk || !cloudOk) {
        syncMessage = '已保存到本地，部分推送失败（稍后可一键同步）';
      } else if (kiosk == null && cloudSignedIn) {
        syncMessage = '已保存并实时同步到云端（门店终端将自动拉取）';
      }

      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(syncMessage)));

      if (continueScanningNext && widget.initialBarcode == null) {
        _resetForNextEntry();
        if (!_noBarcodeMode) {
          if (_isDesktop) {
            _barcodeFocusNode.requestFocus();
          } else {
            await _scanBarcode();
          }
        }
      } else {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${l10n.errorSave}: $e')),
        );
      }
    }
  }

  List<TextInputFormatter> _decimalFormatters() => [
        TextInputFormatter.withFunction((oldValue, newValue) {
          final text = newValue.text;
          if (text.isEmpty) return newValue;
          if (text.contains(',') || text.startsWith('.')) return oldValue;
          if (!RegExp(r'^\d*\.?\d{0,2}$').hasMatch(text)) return oldValue;
          return newValue;
        }),
      ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isConnected = _connectionService.hasConnectedKiosk;
    final isCloudSignedIn = CloudAuthService.instance.isSignedIn;
    final canToggleNoBarcode = widget.initialBarcode == null;

    return Scaffold(
      appBar: AppBar(title: Text(widget.initialBarcode == null ? l10n.addProduct : '编辑商品')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16.0),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isConnected)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: (isCloudSignedIn ? Colors.blue : Colors.amber)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isCloudSignedIn
                                ? Colors.blue.shade600
                                : Colors.amber.shade700,
                          ),
                        ),
                        child: Text(
                          isCloudSignedIn
                              ? '云端模式：保存后将实时上传云端并推送到门店收银机。'
                              : '当前离线模式：修改将保存在本地，连上收银机或登录云端后一键同步即可生效。',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    if (canToggleNoBarcode)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.noBarcodeProduct),
                        value: _noBarcodeMode,
                        onChanged: !_isSaving
                            ? (v) {
                                setState(() {
                                  _noBarcodeMode = v;
                                  if (v) _barcodeController.clear();
                                });
                              }
                            : null,
                      ),
                    if (!_noBarcodeMode)
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _barcodeController,
                              focusNode: _barcodeFocusNode,
                              decoration: InputDecoration(
                                labelText: _isDesktop
                                    ? '${l10n.barcodeLabel}（支持 USB 扫码枪或回车查询）'
                                    : l10n.barcodeLabel,
                              ),
                              enabled: !_isSaving && widget.initialBarcode == null,
                              onFieldSubmitted: (value) {
                                final code = value.trim();
                                if (code.isNotEmpty) {
                                  _loadProduct(code);
                                }
                              },
                              validator: (value) =>
                                  (value == null || value.trim().isEmpty) ? l10n.barcodeRequired : null,
                            ),
                          ),
                          if (widget.initialBarcode == null)
                            IconButton(
                              tooltip: '查询条码商品信息',
                              icon: const Icon(Icons.search),
                              onPressed: !_isSaving
                                  ? () {
                                      final code = _barcodeController.text.trim();
                                      if (code.isNotEmpty) _loadProduct(code);
                                    }
                                  : null,
                            ),
                          if (widget.initialBarcode == null && !_isDesktop)
                            IconButton(
                              tooltip: l10n.scanBarcode,
                              icon: const Icon(Icons.qr_code_scanner),
                              onPressed: !_isSaving ? _scanBarcode : null,
                            ),
                        ],
                      ),
                    TextFormField(
                      controller: _nameController,
                      decoration: InputDecoration(labelText: l10n.productName),
                      enabled: !_isSaving,
                      validator: (value) =>
                          (value == null || value.trim().isEmpty) ? l10n.nameRequired : null,
                    ),
                    TextFormField(
                      controller: _priceController,
                      decoration: InputDecoration(labelText: l10n.price),
                      focusNode: _priceFocusNode,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: _decimalFormatters(),
                      enabled: !_isSaving,
                      validator: (value) {
                        final v = value?.trim() ?? '';
                        if (v.isEmpty) return l10n.priceRequired;
                        if (!_isPriceValidFinal(v)) return l10n.priceInvalid;
                        return null;
                      },
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _typeController,
                      decoration: const InputDecoration(
                        labelText: '分类（如：饮料 / 零食 / 水果，用于无条码选品分组）',
                      ),
                      enabled: !_isSaving,
                    ),
                    if (_existingCategories.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: _existingCategories.map((cat) {
                          final selected = _typeController.text.trim() == cat;
                          return ChoiceChip(
                            label: Text(cat),
                            selected: selected,
                            onSelected: !_isSaving
                                ? (_) => setState(() => _typeController.text = cat)
                                : null,
                          );
                        }).toList(),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _brandController,
                            decoration: const InputDecoration(labelText: '品牌（可选）'),
                            enabled: !_isSaving,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: _sizeController,
                            decoration: const InputDecoration(labelText: '规格（如 500ml）'),
                            enabled: !_isSaving,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _costPriceController,
                            decoration: const InputDecoration(labelText: '进价（元，可选，用于算毛利）'),
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: _decimalFormatters(),
                            enabled: !_isSaving,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: _stockController,
                            decoration: const InputDecoration(labelText: '库存数量（可选）'),
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            enabled: !_isSaving,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: !_isSaving ? () => _saveProduct(continueScanningNext: false) : null,
                      child: _isSaving
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(l10n.saveProduct),
                    ),
                    if (widget.initialBarcode == null) ...[
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed:
                            !_isSaving ? () => _saveProduct(continueScanningNext: true) : null,
                        icon: Icon(
                          _noBarcodeMode || _isDesktop
                              ? Icons.add_circle_outline
                              : Icons.qr_code_scanner,
                        ),
                        label: Text(
                          _noBarcodeMode || _isDesktop ? '保存并继续录入下一个' : '保存并继续扫描下一个',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}
