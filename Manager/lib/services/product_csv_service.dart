import 'package:lpinyin/lpinyin.dart';
import 'package:manager/models/product.dart';

class ProductCsvParseResult {
  final List<Product> products;
  final List<String> errors;

  const ProductCsvParseResult({
    required this.products,
    required this.errors,
  });
}

class ProductCsvService {
  static const List<String> _headers = [
    'barcode',
    'name',
    'price',
    'cost_price',
    'stock',
    'type',
    'brand',
    'size',
  ];

  /// Exports products as UTF-8 BOM CSV so Excel and Apple Numbers open Chinese cleanly.
  static String exportProductsToCsv(List<Product> products) {
    final buf = StringBuffer('\uFEFF');
    buf.writeln(_headers.join(','));
    for (final p in products) {
      final row = [
        _escapeCell(p.barcode),
        _escapeCell(p.name),
        p.price.toStringAsFixed(2),
        p.costPrice != null ? p.costPrice!.toStringAsFixed(2) : '',
        p.stock != null ? p.stock.toString() : '',
        _escapeCell(p.type ?? ''),
        _escapeCell(p.brand ?? ''),
        _escapeCell(p.size ?? ''),
      ];
      buf.writeln(row.join(','));
    }
    return buf.toString();
  }

  /// Parses CSV text into Product rows. Supports English and Chinese headers.
  static ProductCsvParseResult parseProductsFromCsv(String rawCsv) {
    final normalized = rawCsv.startsWith('\uFEFF') ? rawCsv.substring(1) : rawCsv;
    final rows = _parseCsvRows(normalized);
    if (rows.isEmpty) {
      return const ProductCsvParseResult(
        products: [],
        errors: ['CSV 文件为空'],
      );
    }

    final headerMap = <String, int>{};
    final firstRow = rows.first;
    for (var i = 0; i < firstRow.length; i++) {
      final key = _normalizeHeader(firstRow[i]);
      if (key != null && !headerMap.containsKey(key)) {
        headerMap[key] = i;
      }
    }

    final hasHeader = headerMap.containsKey('barcode') ||
        headerMap.containsKey('name') ||
        headerMap.containsKey('price');

    final barcodeIdx = hasHeader ? (headerMap['barcode'] ?? 0) : 0;
    final nameIdx = hasHeader ? (headerMap['name'] ?? 1) : 1;
    final priceIdx = hasHeader ? (headerMap['price'] ?? 2) : 2;
    final costIdx = hasHeader ? headerMap['cost_price'] : 3;
    final stockIdx = hasHeader ? headerMap['stock'] : 4;
    final typeIdx = hasHeader ? headerMap['type'] : 5;
    final brandIdx = hasHeader ? headerMap['brand'] : 6;
    final sizeIdx = hasHeader ? headerMap['size'] : 7;

    final startIndex = hasHeader ? 1 : 0;
    final products = <Product>[];
    final errors = <String>[];
    final seenBarcodes = <String>{};
    final nowBase = DateTime.now().millisecondsSinceEpoch;

    for (var r = startIndex; r < rows.length; r++) {
      final row = rows[r];
      if (row.every((c) => c.trim().isEmpty)) continue;

      String cellAt(int? idx) =>
          (idx != null && idx >= 0 && idx < row.length) ? row[idx].trim() : '';

      final barcode = cellAt(barcodeIdx);
      final name = cellAt(nameIdx);
      final priceRaw = cellAt(priceIdx).replaceAll('¥', '').replaceAll('￥', '').trim();
      final costRaw = cellAt(costIdx).replaceAll('¥', '').replaceAll('￥', '').trim();
      final stockRaw = cellAt(stockIdx);
      final type = cellAt(typeIdx);
      final brand = cellAt(brandIdx);
      final size = cellAt(sizeIdx);

      if (barcode.isEmpty) {
        errors.add('第 ${r + 1} 行：缺少条码');
        continue;
      }
      if (!seenBarcodes.add(barcode)) {
        errors.add('第 ${r + 1} 行 ($barcode)：条码重复，已跳过');
        continue;
      }
      if (name.isEmpty) {
        errors.add('第 ${r + 1} 行 ($barcode)：缺少商品名称');
        continue;
      }
      final price = double.tryParse(priceRaw);
      if (price == null || !price.isFinite || price < 0) {
        errors.add('第 ${r + 1} 行 ($barcode)：售价格式无效 "$priceRaw"');
        continue;
      }

      double? costPrice;
      if (costRaw.isNotEmpty) {
        costPrice = double.tryParse(costRaw);
        if (costPrice == null || !costPrice.isFinite || costPrice < 0) {
          errors.add('第 ${r + 1} 行 ($barcode)：进价格式无效 "$costRaw"');
          continue;
        }
      }

      int? stock;
      if (stockRaw.isNotEmpty) {
        stock = int.tryParse(stockRaw);
        if (stock == null || stock < 0) {
          errors.add('第 ${r + 1} 行 ($barcode)：库存格式无效 "$stockRaw"');
          continue;
        }
      }

      final pinyin = PinyinHelper.getPinyin(
        name,
        separator: ' ',
        format: PinyinFormat.WITHOUT_TONE,
      ).toLowerCase();
      final initials = PinyinHelper.getShortPinyin(name).toLowerCase();

      products.add(
        Product(
          barcode: barcode,
          name: name,
          price: double.parse(price.toStringAsFixed(2)),
          lastUpdated: nowBase + r,
          type: type.isEmpty ? null : type,
          brand: brand.isEmpty ? null : brand,
          size: size.isEmpty ? null : size,
          pinyin: pinyin,
          initials: initials,
          costPrice: costPrice != null
              ? double.parse(costPrice.toStringAsFixed(2))
              : null,
          stock: stock,
          deleted: false,
        ),
      );
    }

    return ProductCsvParseResult(products: products, errors: errors);
  }

  static String? _normalizeHeader(String raw) {
    final h = raw.trim().toLowerCase().replaceAll(' ', '').replaceAll('-', '_');
    switch (h) {
      case 'barcode':
      case '条码':
      case '商品条码':
      case 'sku':
        return 'barcode';
      case 'name':
      case '名称':
      case '商品名称':
      case '品名':
        return 'name';
      case 'price':
      case '售价':
      case '价格':
      case '单价':
        return 'price';
      case 'cost_price':
      case 'cost':
      case '进价':
      case '成本':
      case '成本价':
        return 'cost_price';
      case 'stock':
      case '库存':
      case '库存数量':
        return 'stock';
      case 'type':
      case 'category':
      case '分类':
      case '类别':
        return 'type';
      case 'brand':
      case '品牌':
        return 'brand';
      case 'size':
      case 'spec':
      case '规格':
        return 'size';
      default:
        return null;
    }
  }

  static String _escapeCell(String value) {
    var safe = value;
    if (safe.isNotEmpty) {
      final first = safe[0];
      if (first == '=' ||
          first == '+' ||
          first == '-' ||
          first == '@' ||
          first == '\t' ||
          first == '\r') {
        safe = "'$safe";
      }
    }
    if (safe.contains(',') ||
        safe.contains('"') ||
        safe.contains('\n') ||
        safe.contains('\r')) {
      return '"${safe.replaceAll('"', '""')}"';
    }
    return safe;
  }

  static List<List<String>> _parseCsvRows(String input) {
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < input.length && input[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == ',') {
          row.add(field.toString());
          field.clear();
        } else if (ch == '\r') {
          if (i + 1 < input.length && input[i + 1] == '\n') {
            i++;
          }
          row.add(field.toString());
          field.clear();
          rows.add(row);
          row = <String>[];
        } else if (ch == '\n') {
          row.add(field.toString());
          field.clear();
          rows.add(row);
          row = <String>[];
        } else {
          field.write(ch);
        }
      }
    }

    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }
}
