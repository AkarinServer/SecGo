import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/screen_wake_bus.dart';

void main() {
  test('screen wake bus notifies listeners on wake request', () {
    final bus = ScreenWakeBus();
    var notified = 0;
    bus.addListener(() {
      notified++;
    });

    bus.requestWake();
    bus.requestWake();

    expect(notified, 2);
    expect(bus.sequence, 2);
  });
}
