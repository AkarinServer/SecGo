import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/manual_barcode_dialog.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/screens/pin_setup_screen.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrapApp(Widget home) {
  return MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  );
}

void main() {
  testWidgets('PinSetupScreen fits HST-D1 1097x617 landscape without overflow', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75; // 1097.14 x 617.14 logical dp
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrapApp(const PinSetupScreen()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('设置管理员PIN码'), findsOneWidget);
    expect(find.text('1'), findsWidgets);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('下一步：确认PIN码'), findsOneWidget);

    // Enter 4 digits for step 1 -> advance to step 2
    await tester.tap(find.text('2').last);
    await tester.tap(find.text('5').last);
    await tester.tap(find.text('8').last);
    await tester.tap(find.text('0').last);
    await tester.pump();

    await tester.tap(find.text('下一步：确认PIN码'));
    await tester.pump();

    expect(find.text('保存并继续'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PinSetupScreen fits compact portrait without overflow', (tester) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrapApp(const PinSetupScreen()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('PinInputDialog fits 1097x617 landscape and validates PIN inline', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    bool? dialogResult;
    await tester.pumpWidget(
      _wrapApp(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  dialogResult = await showDialog<bool>(
                    context: context,
                    builder: (_) => const PinInputDialog(expectedPin: '1234'),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Enter wrong PIN -> shows inline error without closing dialog
    await tester.tap(find.text('9'));
    await tester.tap(find.text('9'));
    await tester.tap(find.text('9'));
    await tester.tap(find.text('9'));
    await tester.pump();
    await tester.tap(find.text('确认'));
    await tester.pump();
    expect(find.text('无效的PIN码'), findsOneWidget);

    // Enter right PIN -> closes with true
    await tester.tap(find.text('1'));
    await tester.tap(find.text('2'));
    await tester.tap(find.text('3'));
    await tester.tap(find.text('4'));
    await tester.pump();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(dialogResult, isTrue);
  });

  testWidgets('ManualBarcodeDialog fits 1097x617 landscape without overflow', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrapApp(const Scaffold(body: ManualBarcodeDialog())));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('输入商品条码'), findsOneWidget);
    expect(find.text('确认'), findsOneWidget);
  });
}
