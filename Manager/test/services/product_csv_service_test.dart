import 'package:flutter_test/flutter_test.dart';
import 'package:manager/models/product.dart';
import 'package:manager/services/product_csv_service.dart';

void main() {
  test('ProductCsvService round-trips products with UTF-8 BOM and escaping', () {
    final original = [
      Product(
        barcode: '6901234567890',
        name: '可口可乐, 冰爽版',
        price: 3.5,
        lastUpdated: 1000,
        costPrice: 2.1,
        stock: 24,
        type: '饮料',
        brand: '可口可乐',
        size: '500ml',
      ),
      Product(
        barcode: 'NB-1700000001',
        name: '散装"苹果"',
        price: 6.8,
        lastUpdated: 2000,
        type: '水果',
      ),
    ];

    final csv = ProductCsvService.exportProductsToCsv(original);
    expect(csv.startsWith('\uFEFF'), isTrue);

    final parsed = ProductCsvService.parseProductsFromCsv(csv);
    expect(parsed.errors, isEmpty);
    expect(parsed.products.length, 2);
    expect(parsed.products[0].barcode, '6901234567890');
    expect(parsed.products[0].name, '可口可乐, 冰爽版');
    expect(parsed.products[0].price, 3.5);
    expect(parsed.products[0].costPrice, 2.1);
    expect(parsed.products[0].stock, 24);
    expect(parsed.products[0].type, '饮料');
    expect(parsed.products[1].name, '散装"苹果"');
    expect(parsed.products[1].pinyin, isNotEmpty);
  });

  test('ProductCsvService parses Chinese headers and reports invalid rows', () {
    const csv = '条码,商品名称,售价,进价,库存,分类\n'
        '6900001,农夫山泉,¥2.00,1.20,50,饮料\n'
        '6900002,错误价格商品,abc,,10,零食\n';

    final parsed = ProductCsvService.parseProductsFromCsv(csv);
    expect(parsed.products.length, 1);
    expect(parsed.products.first.price, 2.0);
    expect(parsed.products.first.costPrice, 1.2);
    expect(parsed.products.first.stock, 50);
    expect(parsed.errors.length, 1);
  });

  test('ProductCsvService rejects infinite cost, negative stock, and duplicate barcodes', () {
    const csv = 'barcode,name,price,cost_price,stock\n'
        '6900001,正常商品,3.00,1.50,10\n'
        '6900002,无限进价,3.00,Infinity,10\n'
        '6900003,负库存,3.00,1.50,-5\n'
        '6900001,重复条码,4.00,2.00,20\n';

    final parsed = ProductCsvService.parseProductsFromCsv(csv);
    expect(parsed.products.length, 1);
    expect(parsed.products.single.barcode, '6900001');
    expect(parsed.products.single.price, 3.0);
    expect(parsed.errors.length, 3);
  });

  test('ProductCsvService neutralizes formula injection prefixes on export', () {
    final csv = ProductCsvService.exportProductsToCsv([
      Product(
        barcode: '6900009',
        name: '=CMD("calc")',
        price: 1.0,
        lastUpdated: 100,
        brand: '+Brand',
      ),
    ]);
    expect(csv.contains("'=CMD"), isTrue);
    expect(csv.contains("'+Brand"), isTrue);
  });
}
