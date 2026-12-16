import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/models/order.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/services/hid_barcode_scanner_service.dart';

void main() {
  group('HidBarcodeBuffer', () {
    test('accumulates rapid keystrokes and emits on enter', () {
      final buf = HidBarcodeBuffer(maxInterKeyMs: 100, minLength: 4);
      var t = 1000;
      for (final ch in '6901234567890'.split('')) {
        expect(buf.feed(character: ch, isEnter: false, nowMs: t), isNull);
        t += 15;
      }
      final result = buf.feed(character: null, isEnter: true, nowMs: t + 10);
      expect(result, '6901234567890');
    });

    test('resets stale buffer when gap exceeds threshold', () {
      final buf = HidBarcodeBuffer(maxInterKeyMs: 80, minLength: 4);
      buf.feed(character: '1', isEnter: false, nowMs: 1000);
      buf.feed(character: '2', isEnter: false, nowMs: 1010);
      // Long pause -> old digits cleared
      buf.feed(character: '9', isEnter: false, nowMs: 1500);
      buf.feed(character: '8', isEnter: false, nowMs: 1510);
      buf.feed(character: '7', isEnter: false, nowMs: 1520);
      buf.feed(character: '6', isEnter: false, nowMs: 1530);
      expect(buf.feed(character: null, isEnter: true, nowMs: 1540), '9876');
    });
  });

  group('Order status state machine', () {
    test('infers legacy alipay/wechat/manual status when status field absent', () {
      final alipay = Order.fromMap({
        'id': '1',
        'items': '[{"barcode":"123","name":"Coke","price":3.5,"quantity":2,"cost_price":2.0}]',
        'total_amount': 7.0,
        'timestamp': 1700000000000,
        'synced': 0,
        'alipay_notify_checked_amount': 1,
        'wechat_notify_checked_amount': 0,
      });
      expect(alipay.status, OrderStatus.paidAlipay);
      expect(alipay.isPaid, isTrue);
      expect(alipay.items.first.costPrice, 2.0);

      final manual = Order(
        id: '2',
        items: const [],
        totalAmount: 5.0,
        timestamp: 1700000000000,
        status: OrderStatus.paidManual,
        manualConfirmedAtMs: 1700000001000,
      );
      expect(manual.isPaid, isTrue);
      expect(manual.status, OrderStatus.paidManual);

      final cancelled = Order(
        id: '3',
        items: const [],
        totalAmount: 5.0,
        timestamp: 1700000000000,
        status: OrderStatus.cancelled,
      );
      expect(cancelled.isPaid, isFalse);
    });
  });

  group('Product model extended fields', () {
    test('serializes costPrice, stock, and deleted tombstone', () {
      final p = Product(
        barcode: '690001',
        name: '矿泉水',
        price: 2.0,
        lastUpdated: 12345,
        brand: '农夫山泉',
        size: '550ml',
        type: '饮料',
        costPrice: 1.1,
        stock: 24,
        deleted: true,
      );
      final parsed = Product.fromJson(p.toJson());
      expect(parsed.brand, '农夫山泉');
      expect(parsed.size, '550ml');
      expect(parsed.type, '饮料');
      expect(parsed.costPrice, 1.1);
      expect(parsed.stock, 24);
      expect(parsed.deleted, isTrue);
    });
  });
}
