import 'package:manager/models/product.dart';
import 'package:manager/services/middleware/product_middleware.dart';

class UniversalProductMiddleware implements ProductMiddleware {
  static String? _pickString(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return null;
  }

  static double _pickDouble(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is num && value.isFinite && value >= 0) {
        return value.toDouble();
      }
      if (value is String) {
        final cleaned = value.replaceAll(RegExp(r'[¥￥,元\s]'), '');
        final parsed = double.tryParse(cleaned);
        if (parsed != null && parsed.isFinite && parsed >= 0) {
          return parsed;
        }
      }
    }
    return 0.0;
  }

  @override
  Product? parse(String barcode, Map<String, dynamic> json) {
    // Support both flat barcode100 payloads and nested showapi/result/data envelopes
    final Map<String, dynamic> body;
    if (json['showapi_res_body'] is Map<String, dynamic>) {
      body = json['showapi_res_body'] as Map<String, dynamic>;
    } else if (json['result'] is Map<String, dynamic>) {
      body = json['result'] as Map<String, dynamic>;
    } else if (json['data'] is Map<String, dynamic>) {
      body = json['data'] as Map<String, dynamic>;
    } else {
      body = json;
    }

    final name = _pickString(body, const [
      'ItemName',
      'goodsName',
      'name',
      'productName',
      'title',
      'description',
    ]);
    if (name == null) return null;

    final now = DateTime.now().millisecondsSinceEpoch;
    return Product(
      barcode: _pickString(body, const ['Barcode', 'barcode', 'code']) ?? barcode,
      name: name,
      price: _pickDouble(body, const ['price', 'standardPrice', 'retailPrice', 'Price', 'SuggestedPrice']),
      lastUpdated: now,
      metaUpdatedAt: now,
      stockUpdatedAt: now,
      brand: _pickString(body, const ['BrandName', 'trademark', 'brand', 'manuName']),
      size: _pickString(body, const ['ItemSpecification', 'spec', 'size', 'specification']),
      type: _pickString(body, const ['ItemClassName', 'goodsType', 'type', 'category']),
    );
  }
}
