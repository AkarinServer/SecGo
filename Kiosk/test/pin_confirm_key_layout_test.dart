import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/screens/pin_setup_screen.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
}

void main() {
  testWidgets('pin setup screen uses confirm key and removes save button', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 2200));
    await tester.pumpWidget(_wrap(const PinSetupScreen()));

    expect(find.text('Clear'), findsNothing);
    expect(find.text('Save & Continue'), findsNothing);
    expect(find.text('Confirm'), findsOneWidget);
  });

  testWidgets('pin input dialog uses confirm key and has no clear key', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 2200));
    await tester.pumpWidget(
      _wrap(
        const Scaffold(
          body: Center(child: PinInputDialog(expectedPin: '1234')),
        ),
      ),
    );

    expect(find.text('Clear'), findsNothing);
    expect(find.text('Confirm'), findsOneWidget);
  });
}
