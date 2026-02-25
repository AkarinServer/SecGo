import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/models/product.dart';
import 'package:manager/screens/product_list_screen.dart';
import 'package:manager/services/kiosk_client/kiosk_client.dart';
import 'package:manager/services/kiosk_connection_service.dart';

class _FakeDatabaseHelper extends DatabaseHelper {
  _FakeDatabaseHelper() : super.testing();

  final List<Product> _products = [];

  @override
  Future<List<Product>> getAllProducts() async => List<Product>.from(_products);

  @override
  Future<void> upsertProduct(Product product) async {
    _products.removeWhere((p) => p.barcode == product.barcode);
    _products.add(product);
  }
}

class _FakeConnectionService extends KioskConnectionService {
  _FakeConnectionService(this._kiosk) : super.testing();

  final Kiosk? _kiosk;

  @override
  bool get hasConnectedKiosk => _kiosk != null;

  @override
  Kiosk? get connectedKiosk => _kiosk;
}

class _FakeKioskClientService extends KioskClientService {
  _FakeKioskClientService(this._db)
      : super(client: MockClient((_) async => throw UnimplementedError()));

  final _FakeDatabaseHelper _db;
  int syncCallCount = 0;

  @override
  Future<bool> syncProductsToKiosk(String ip, int port, String pin) async {
    syncCallCount += 1;
    await _db.upsertProduct(
      Product(
        barcode: '1234567890123',
        name: 'Pulled Cola',
        price: 4.0,
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return true;
  }
}

void main() {
  testWidgets('loads products from kiosk sync for a newly connected manager', (
    tester,
  ) async {
    final fakeDb = _FakeDatabaseHelper();
    DatabaseHelper.mockInstance = fakeDb;

    final kiosk = Kiosk(id: 1, ip: '192.168.1.8', port: 8081, pin: '1234');
    final connectionService = _FakeConnectionService(kiosk);
    final kioskService = _FakeKioskClientService(fakeDb);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ProductListScreen(
          connectionService: connectionService,
          kioskService: kioskService,
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(kioskService.syncCallCount, 1);
    expect(find.text('Pulled Cola'), findsOneWidget);

    DatabaseHelper.mockInstance = null;
  });
}
