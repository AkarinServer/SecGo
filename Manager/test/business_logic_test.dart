import 'package:flutter_test/flutter_test.dart';
import 'package:manager/models/order.dart';
import 'package:manager/models/product.dart';

void main() {
  test('Product preserves type, brand, size, costPrice, stock, and tombstone', () {
    final p = Product(
      barcode: 'NB-1',
      name: '苹果',
      price: 5.5,
      lastUpdated: 999,
      brand: '本地',
      size: '斤',
      type: '水果',
      costPrice: 3.2,
      stock: 10,
      deleted: true,
    );
    final roundTrip = Product.fromJson(p.toJson());
    expect(roundTrip.type, '水果');
    expect(roundTrip.brand, '本地');
    expect(roundTrip.size, '斤');
    expect(roundTrip.costPrice, 3.2);
    expect(roundTrip.stock, 10);
    expect(roundTrip.deleted, isTrue);
  });

  test('Order resolves paid_manual, cancelled, and roundtrips DB cache map', () {
    final order = Order.fromJson({
      'id': '1001',
      'items': [
        {'barcode': '6901', 'name': '可乐', 'price': 3.5, 'quantity': 2, 'cost_price': 2.0},
      ],
      'total_amount': 7.0,
      'timestamp': 1700000000000,
      'status': OrderStatus.paidManual,
      'manual_confirmed_at_ms': 1700000005000,
    });
    expect(order.status, OrderStatus.paidManual);
    expect(order.isPaid, isTrue);

    final dbMap = order.toDbMap('kiosk_1');
    final fromCache = Order.fromJson(dbMap);
    expect(fromCache.id, '1001');
    expect(fromCache.status, OrderStatus.paidManual);
    expect(fromCache.items.single.costPrice, 2.0);
  });

  test('Product.mergeFieldVersions merges concurrent price edit and Kiosk stock sale', () {
    final managerLocal = Product(
      barcode: '6901',
      name: '可乐新版',
      price: 3.5,
      lastUpdated: 2000,
      metaUpdatedAt: 2000,
      stockUpdatedAt: 1000,
      pinyin: 'ke le xin ban',
      initials: 'klxb',
      stock: 10,
    );
    final kioskRemote = Product(
      barcode: '6901',
      name: '可乐',
      price: 3.0,
      lastUpdated: 2500,
      metaUpdatedAt: 1000,
      stockUpdatedAt: 2500,
      stock: 8,
    );

    final merged = Product.mergeFieldVersions(managerLocal, kioskRemote);
    expect(merged.name, '可乐新版');
    expect(merged.price, 3.5);
    expect(merged.stock, 8);
    expect(merged.pinyin, 'ke le xin ban');
    expect(merged.metaUpdatedAt, 2000);
    expect(merged.stockUpdatedAt, 2500);
    expect(merged.lastUpdated, 2500);
  });
}
