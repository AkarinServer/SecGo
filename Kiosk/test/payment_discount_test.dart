import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';

void main() {
  group('PaymentDiscount', () {
    test('wechat 9.9 fold turns 4.00 into 3.96', () {
      final expectedFen = PaymentNotificationWatchService.expectedFenForPackage(
        orderAmount: 4.00,
        packageName: PaymentNotificationWatchService.wechatPackage,
        providerDiscountFolds: const {'wechat': 9.9},
      );

      expect(expectedFen, 396);
    });

    test('default keeps full amount when provider has no discount', () {
      final expectedFen = PaymentNotificationWatchService.expectedFenForPackage(
        orderAmount: 4.00,
        packageName: PaymentNotificationWatchService.alipayPackage,
        providerDiscountFolds: const {'wechat': 9.9},
      );

      expect(expectedFen, 400);
    });

    test('wechat 9.9 fold truncates 5.50 to 5.44', () {
      final expectedFen = PaymentNotificationWatchService.expectedFenForPackage(
        orderAmount: 5.50,
        packageName: PaymentNotificationWatchService.wechatPackage,
        providerDiscountFolds: const {'wechat': 9.9},
      );

      expect(expectedFen, 544);
    });
  });
}
