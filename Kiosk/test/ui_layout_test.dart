import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/order.dart';
import 'package:kiosk/screens/main_screen.dart';
import 'package:kiosk/screens/manual_barcode_dialog.dart';
import 'package:kiosk/screens/payment_screen.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/screens/pin_setup_screen.dart';
import 'package:kiosk/screens/settings_screen.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrapApp(Widget home, {ThemeMode themeMode = ThemeMode.light}) {
  return MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: KioskTheme.build(Brightness.light),
    darkTheme: KioskTheme.build(Brightness.dark),
    themeMode: themeMode,
    home: home,
  );
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'admin_pin': '1234',
      'store_name': '百惠便利店',
      'kiosk_id': '01',
      'scan_mode': KioskScanMode.usbHid,
      'bag_enabled': true,
      'bag_price': 0.50,
      'theme_mode': KioskThemeMode.light,
    });
    await SettingsService().init();
  });

  testWidgets('PinSetupScreen fits HST-D1 1097x617 landscape without overflow',
      (tester) async {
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

  testWidgets('PinSetupScreen fits compact portrait without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrapApp(const PinSetupScreen()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PinInputDialog fits 1097x617 landscape and validates PIN inline',
      (tester) async {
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

  testWidgets(
      'ManualBarcodeDialog fits 1097x617 landscape with alpha prefix toggle',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    await tester
        .pumpWidget(_wrapApp(const Scaffold(body: ManualBarcodeDialog())));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('输入商品条码'), findsOneWidget);
    expect(find.text('确认'), findsOneWidget);

    await tester.tap(find.text('+ NB- / 字母前缀'));
    await tester.pump();
    expect(find.text('NB-'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'MainScreen V5 split layout renders empty, active cart, clear modal, and secret PIN trigger',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrapApp(const MainScreen()));
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.takeException(), isNull);
    expect(find.text('百惠便利店'), findsOneWidget);
    expect(find.text('UNIT 01'), findsOneWidget);
    expect(find.text('请扫描商品条码'), findsOneWidget);
    expect(find.text('无条码商品'), findsOneWidget);
    expect(find.text('输入条码'), findsOneWidget);
    expect(find.text('加购购物袋'), findsOneWidget);

    // Tap shopping bag to populate ledger
    await tester.tap(find.text('加购购物袋'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('环保购物袋'), findsOneWidget);
    expect(find.text('商品名称 / 规格'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tap clear cart -> shows crisp confirmation modal -> confirm
    await tester.tap(find.text('清空清单'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('确认清空全部商品？'), findsOneWidget);
    await tester.tap(find.text('确认清空'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('请扫描商品条码'), findsOneWidget);

    // Secret 3-tap UNIT 01 opens Admin PIN dialog
    await tester.tap(find.text('UNIT 01'));
    await tester.pump();
    await tester.tap(find.text('UNIT 01'));
    await tester.pump();
    await tester.tap(find.text('UNIT 01'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('管理员确认'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PaymentScreen V5 split layout fits 1097x617 in both light and LCD dark themes',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    final sampleItems = [
      OrderItem(barcode: '6901285991240', name: '农夫山泉饮用天然水', price: 2.0, quantity: 2),
      OrderItem(barcode: '6901028180566', name: '三得利无糖乌龙茶', price: 5.5, quantity: 1),
    ];

    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      await tester.pumpWidget(
        _wrapApp(
          PaymentScreen(
            totalAmount: 9.50,
            orderId: 'test-order-1',
            checkoutTimeMs: DateTime.now().millisecondsSinceEpoch,
            baselineKeys: const [],
            autoConfirmEnabled: false,
            items: sampleItems,
            onPaymentConfirmed: () {},
          ),
          themeMode: mode,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('返回修改清单'), findsOneWidget);
      expect(find.text('商品明细核对'), findsOneWidget);
      expect(find.text('农夫山泉饮用天然水'), findsOneWidget);
    }
  });

  testWidgets(
      'ScreenSaver shows 15s idle retention warning for non-empty cart then enters LCD standby screen',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    var idleCleared = false;
    ScreenSaverController.hasActiveCartCallback = () => true;
    void onIdle() => idleCleared = true;
    ScreenSaverController.addIdleListener(onIdle);
    addTearDown(() {
      ScreenSaverController.hasActiveCartCallback = null;
      ScreenSaverController.removeIdleListener(onIdle);
    });

    await tester.pumpWidget(
      _wrapApp(
        const ScreenSaver(
          timeout: Duration(milliseconds: 100),
          child: Scaffold(body: Center(child: Text('Kiosk Body'))),
        ),
      ),
    );

    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('您还在继续结账吗？'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tap '清空并待机' -> enters LCD standby screen and fires idle callback
    await tester.tap(find.text('清空并待机'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(idleCleared, isTrue);
    expect(find.text('百惠便利店'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tap to wake up
    await tester.tap(find.text('百惠便利店'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Kiosk Body'), findsOneWidget);
  });

  testWidgets('SettingsScreen streamlined local maintenance panel fits 1097x617 cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.75;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrapApp(const SettingsScreen()));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('终端配对与本机维护'), findsOneWidget);
    expect(find.text('PAIRING QR'), findsOneWidget);
    expect(find.text('便携热点（无路由器配对直连）'), findsOneWidget);
    expect(find.text('退出到系统桌面启动器'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
