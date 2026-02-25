import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/screens/payment_screen.dart';

void main() {
  group('PaymentScreen auto confirm gating', () {
    test('cannot start when checkout flag is false', () {
      final canStart = PaymentScreen.canStartAutoConfirm(
        checkoutAutoConfirmEnabled: false,
        notificationListenerEnabled: true,
      );
      expect(canStart, isFalse);
    });

    test('cannot start when listener is disabled', () {
      final canStart = PaymentScreen.canStartAutoConfirm(
        checkoutAutoConfirmEnabled: true,
        notificationListenerEnabled: false,
      );
      expect(canStart, isFalse);
    });

    test('can start when both are enabled', () {
      final canStart = PaymentScreen.canStartAutoConfirm(
        checkoutAutoConfirmEnabled: true,
        notificationListenerEnabled: true,
      );
      expect(canStart, isTrue);
    });
  });
}
