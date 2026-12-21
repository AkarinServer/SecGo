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
  final String? pinyin;
  final String? initials;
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
    this.pinyin,
    this.initials,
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
    String? pinyin,
    String? initials,
    double? costPrice,
    int? stock,
    bool? deleted,
  }) {
    return Product(
      barcode: barcode ?? this.barcode,
      name: name ?? this.name,
      price: price ?? this.price,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      metaUpdatedAt: metaUpdatedAt ?? this.metaUpdatedAt,
      stockUpdatedAt: stockUpdatedAt ?? this.stockUpdatedAt,
      brand: brand ?? this.brand,
      size: size ?? this.size,
      type: type ?? this.type,
      pinyin: pinyin ?? this.pinyin,
      initials: initials ?? this.initials,
      costPrice: costPrice ?? this.costPrice,
      stock: stock ?? this.stock,
      deleted: deleted ?? this.deleted,
    );
  }

  /// Field-level merge between Manager's [local] row and Kiosk's [remote] row.
  /// Keeps metadata fields from whichever side has newer [metaUpdatedAt] and
  /// keeps stock from whichever side has newer [stockUpdatedAt].
  static Product mergeFieldVersions(Product local, Product remote) {
    final useRemoteMeta = remote.metaUpdatedAt > local.metaUpdatedAt;
    final useRemoteStock = remote.stockUpdatedAt > local.stockUpdatedAt;

    final mergedMetaAt =
        useRemoteMeta ? remote.metaUpdatedAt : local.metaUpdatedAt;
    final mergedStockAt =
        useRemoteStock ? remote.stockUpdatedAt : local.stockUpdatedAt;
    final mergedLastUpdated =
        mergedMetaAt >= mergedStockAt ? mergedMetaAt : mergedStockAt;

    return Product(
      barcode: local.barcode,
      name: useRemoteMeta ? remote.name : local.name,
      price: useRemoteMeta ? remote.price : local.price,
      lastUpdated: mergedLastUpdated,
      metaUpdatedAt: mergedMetaAt,
      stockUpdatedAt: mergedStockAt,
      brand: useRemoteMeta ? remote.brand : local.brand,
      size: useRemoteMeta ? remote.size : local.size,
      type: useRemoteMeta ? remote.type : local.type,
      pinyin: local.pinyin ?? remote.pinyin,
      initials: local.initials ?? remote.initials,
      costPrice: useRemoteMeta ? remote.costPrice : local.costPrice,
      stock: useRemoteStock ? remote.stock : local.stock,
      deleted: useRemoteMeta ? remote.deleted : local.deleted,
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
      pinyin: json['pinyin']?.toString(),
      initials: json['initials']?.toString(),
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
      'pinyin': pinyin,
      'initials': initials,
      'cost_price': costPrice,
      'stock': stock,
      'deleted': deleted ? 1 : 0,
    };
  }
}
