class Product {
  final String barcode;
  final String name;
  final double price;
  final int lastUpdated;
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
    this.brand,
    this.size,
    this.type,
    this.pinyin,
    this.initials,
    this.costPrice,
    this.stock,
    this.deleted = false,
  });

  Product copyWith({
    String? barcode,
    String? name,
    double? price,
    int? lastUpdated,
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

  factory Product.fromJson(Map<String, dynamic> json) {
    final rawDeleted = json['deleted'];
    final isDeleted = rawDeleted == true || rawDeleted == 1 || rawDeleted == '1';
    final rawCost = json['cost_price'];
    final rawStock = json['stock'];
    return Product(
      barcode: json['barcode']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      price: (json['price'] as num).toDouble(),
      lastUpdated: (json['last_updated'] as num?)?.toInt() ?? 0,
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
