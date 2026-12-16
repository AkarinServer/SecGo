import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/product.dart';
import 'package:manager/screens/product_list_screen.dart';
import 'package:manager/services/kiosk_connection_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class MockKioskConnectionService extends KioskConnectionService {
  MockKioskConnectionService() : super.testing();

  bool _hasConnected = false;

  @override
  bool get hasConnectedKiosk => _hasConnected;

  void setConnected(bool value) {
    _hasConnected = value;
    notifyListeners();
  }

  @override
  void startMonitoring() {}

  @override
  void stopMonitoring() {}
}

class MockDatabaseHelper extends DatabaseHelper {
  MockDatabaseHelper() : super.testing();

  @override
  Future<List<Product>> getAllProducts({bool includeDeleted = false}) async {
    return [];
  }
}

void main() {
  late MockKioskConnectionService mockService;

  setUp(() async {
    DatabaseHelper.mockInstance = MockDatabaseHelper();
    mockService = MockKioskConnectionService();
    KioskConnectionService.mockInstance = mockService;
  });

  tearDown(() {
    KioskConnectionService.mockInstance = null;
    DatabaseHelper.mockInstance = null;
  });

  testWidgets('Offline mode keeps FAB enabled and hides sync button', (WidgetTester tester) async {
    mockService.setConnected(false);

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const ProductListScreen(),
    ));

    await tester.pumpAndSettle();

    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.byIcon(Icons.sync), findsNothing);
  });

  testWidgets('Connected mode shows FAB and sync action', (WidgetTester tester) async {
    mockService.setConnected(true);

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const ProductListScreen(),
    ));

    await tester.pumpAndSettle();

    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.byIcon(Icons.sync), findsOneWidget);
  });
}
