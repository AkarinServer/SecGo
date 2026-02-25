import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';

void main() {
  group('PaymentWatch polling fallback', () {
    test('includes latest payment notifications when snapshots are empty', () {
      final combined = PaymentNotificationWatchService.buildPolledNotifications(
        alipaySnapshot: const [],
        wechatSnapshot: const [],
        latestAlipayPayment: const {
          'package': PaymentNotificationWatchService.alipayPackage,
          'key': 'k-a',
          'postTime': 1001,
        },
        latestWechatPayment: const {
          'package': PaymentNotificationWatchService.wechatPackage,
          'key': 'k-w',
          'postTime': 1002,
        },
      );

      expect(combined.length, 2);
      expect(combined.any((e) => e['package'] == PaymentNotificationWatchService.alipayPackage), isTrue);
      expect(combined.any((e) => e['package'] == PaymentNotificationWatchService.wechatPackage), isTrue);
    });
  });
}
