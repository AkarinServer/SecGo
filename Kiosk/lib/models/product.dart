class Product {
  final String barcode;
  final String name;
  final double price;
  final int lastUpdated;
  final int metaUpdatedAt;
  final int stockUpdatedAt;
  final String? brand;
  final String? size;
  final String? type;
  final double? costPrice;
  final int? stock;
  final bool deleted;

  Product({
    required this.barcode,
    required this.name,
    required this.price,
    required this.lastUpdated,
    int? metaUpdatedAt,
    int? stockUpdatedAt,
    this.brand,
    this.size,
    this.type,
    this.costPrice,
    this.stock,
    this.deleted = false,
  })  : metaUpdatedAt = metaUpdatedAt ?? lastUpdated,
        stockUpdatedAt = stockUpdatedAt ?? lastUpdated;

  Product copyWith({
    String? barcode,
    String? name,
    double? price,
    int? lastUpdated,
    int? metaUpdatedAt,
    int? stockUpdatedAt,
    String? brand,
    String? size,
    String? type,
    double? costPrice,
    int? stock,
    bool? deleted,
  }) {
    final nextLastUpdated = lastUpdated ?? this.lastUpdated;
    return Product(
      barcode: barcode ?? this.barcode,
      name: name ?? this.name,
      price: price ?? this.price,
      lastUpdated: nextLastUpdated,
      metaUpdatedAt: metaUpdatedAt ?? this.metaUpdatedAt,
      stockUpdatedAt: stockUpdatedAt ?? this.stockUpdatedAt,
      brand: brand ?? this.brand,
      size: size ?? this.size,
      type: type ?? this.type,
      costPrice: costPrice ?? this.costPrice,
      stock: stock ?? this.stock,
      deleted: deleted ?? this.deleted,
    );
  }

  /// Merge [incoming] onto [local] using field-level timestamps so concurrent
  /// price/metadata edits and Kiosk stock deductions do not clobber each other.
  static Product mergeFieldVersions(Product local, Product incoming) {
    final useIncomingMeta = incoming.metaUpdatedAt >= local.metaUpdatedAt;
    final useIncomingStock = incoming.stockUpdatedAt >= local.stockUpdatedAt;

    final mergedMetaAt =
        useIncomingMeta ? incoming.metaUpdatedAt : local.metaUpdatedAt;
    final mergedStockAt =
        useIncomingStock ? incoming.stockUpdatedAt : local.stockUpdatedAt;
    final mergedLastUpdated =
        mergedMetaAt >= mergedStockAt ? mergedMetaAt : mergedStockAt;

    return Product(
      barcode: local.barcode,
      name: useIncomingMeta ? incoming.name : local.name,
      price: useIncomingMeta ? incoming.price : local.price,
      lastUpdated: mergedLastUpdated,
      metaUpdatedAt: mergedMetaAt,
      stockUpdatedAt: mergedStockAt,
      brand: useIncomingMeta ? incoming.brand : local.brand,
      size: useIncomingMeta ? incoming.size : local.size,
      type: useIncomingMeta ? incoming.type : local.type,
      costPrice: useIncomingMeta ? incoming.costPrice : local.costPrice,
      stock: useIncomingStock ? incoming.stock : local.stock,
      deleted: useIncomingMeta ? incoming.deleted : local.deleted,
    );
  }

  factory Product.fromJson(Map<String, dynamic> json) {
    final rawDeleted = json['deleted'];
    final isDeleted = rawDeleted == true || rawDeleted == 1 || rawDeleted == '1';
    final rawCost = json['cost_price'];
    final rawStock = json['stock'];
    final rawLastUpdated = (json['last_updated'] as num?)?.toInt() ?? 0;
    final rawMetaAt = (json['meta_updated_at'] as num?)?.toInt();
    final rawStockAt = (json['stock_updated_at'] as num?)?.toInt();
    final metaAt = rawMetaAt ?? rawLastUpdated;
    final stockAt = rawStockAt ?? rawLastUpdated;
    var effectiveLast = rawLastUpdated;
    if (metaAt > effectiveLast) effectiveLast = metaAt;
    if (stockAt > effectiveLast) effectiveLast = stockAt;
    return Product(
      barcode: json['barcode']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      price: (json['price'] as num).toDouble(),
      lastUpdated: effectiveLast,
      metaUpdatedAt: metaAt,
      stockUpdatedAt: stockAt,
      brand: json['brand']?.toString(),
      size: json['size']?.toString(),
      type: json['type']?.toString(),
      costPrice: rawCost is num ? rawCost.toDouble() : double.tryParse(rawCost?.toString() ?? ''),
      stock: rawStock is num ? rawStock.toInt() : int.tryParse(rawStock?.toString() ?? ''),
      deleted: isDeleted,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'barcode': barcode,
      'name': name,
      'price': price,
      'last_updated': lastUpdated,
      'meta_updated_at': metaUpdatedAt,
      'stock_updated_at': stockUpdatedAt,
      'brand': brand,
      'size': size,
      'type': type,
      'cost_price': costPrice,
      'stock': stock,
      'deleted': deleted ? 1 : 0,
    };
  }
}
