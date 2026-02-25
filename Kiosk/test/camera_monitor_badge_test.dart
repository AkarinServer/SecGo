import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/widgets/camera_monitor_badge.dart';

void main() {
  testWidgets('camera monitor badge shows centered top label', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            height: 150,
            child: CameraMonitorBadge(),
          ),
        ),
      ),
    );

    expect(find.text('实时监控中'), findsOneWidget);
    final align = tester.widget<Align>(find.byType(Align));
    expect(align.alignment, Alignment.topCenter);
  });
}
