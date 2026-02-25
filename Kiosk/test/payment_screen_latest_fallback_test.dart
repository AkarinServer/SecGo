import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/screens/payment_screen.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';

void main() {
  test('latest wechat payment text can match discounted expected amount', () {
    final matched = PaymentScreen.latestPaymentMatchesExpected(
      packageName: PaymentNotificationWatchService.wechatPackage,
      title: '微信收款助手',
      text: '[10条]微信收款助手: [店员消息]收款到账5.44元, 原价5.50元, 有优惠',
      bigText: null,
      orderAmount: 5.50,
      providerDiscountFolds: const {'wechat': 9.9},
    );

    expect(matched, isTrue);
  });
}
