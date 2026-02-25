import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';

void main() {
  test('parse exact device wechat text', () {
    const s = '[10条]微信收款助手: [店员消息]收款到账5.44元, 原价5.50元, 有优惠';
    final fen = PaymentNotificationWatchService.parseWeChatSuccessAmountFen(s);
    expect(fen, 544);
  });
}
