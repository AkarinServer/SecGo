import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:manager/services/api_service.dart';
import 'package:manager/services/middleware/universal_product_middleware.dart';
import 'package:manager/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('UniversalProductMiddleware', () {
    final middleware = UniversalProductMiddleware();

    test('parses barcode100 PascalCase payload', () {
      final product = middleware.parse('6901234567890', {
        'status': '200',
        'Barcode': '6901234567890',
        'ItemName': '可口可乐汽水',
        'BrandName': '可口可乐',
        'ItemSpecification': '330ml',
        'ItemClassName': '碳酸饮料',
      });
      expect(product, isNotNull);
      expect(product!.barcode, '6901234567890');
      expect(product.name, '可口可乐汽水');
      expect(product.brand, '可口可乐');
      expect(product.size, '330ml');
      expect(product.type, '碳酸饮料');
    });

    test('parses showapi_res_body nested payload', () {
      final product = middleware.parse('6921168593910', {
        'showapi_res_body': {
          'goodsName': '农夫山泉饮用天然水',
          'price': '2.00',
          'trademark': '农夫山泉',
          'spec': '550ml',
          'goodsType': '饮料',
        },
      });
      expect(product, isNotNull);
      expect(product!.name, '农夫山泉饮用天然水');
      expect(product.price, 2.0);
      expect(product.brand, '农夫山泉');
      expect(product.size, '550ml');
      expect(product.type, '饮料');
    });
  });

  group('ApiService', () {
    test('returns missingAppCode when not signed in and no AppCode configured', () async {
      final api = ApiService(
        settingsService: SettingsService(),
        httpClient: MockClient((_) async => http.Response('{}', 200)),
        isCloudSignedIn: () => false,
        readEnvAppCode: () => '',
      );

      final outcome = await api.lookupProduct('6901234567890');
      expect(outcome.status, BarcodeLookupStatus.missingAppCode);
      expect(outcome.product, isNull);
      expect(outcome.message, contains('AppCode'));
    });

    test('uses saved SettingsService AppCode in direct LAN mode', () async {
      final settings = SettingsService();
      await settings.setApiAppCode('local-saved-appcode');

      String? seenAuthHeader;
      Uri? seenUri;
      final api = ApiService(
        settingsService: settings,
        httpClient: MockClient((request) async {
          seenAuthHeader = request.headers['Authorization'];
          seenUri = request.url;
          return http.Response(
            jsonEncode({
              'status': '200',
              'Barcode': '6901234567890',
              'ItemName': '雪碧柠檬味汽水',
              'BrandName': '雪碧',
              'ItemSpecification': '500ml',
              'ItemClassName': '碳酸饮料',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
        isCloudSignedIn: () => false,
        readEnvAppCode: () => 'env-fallback-code',
      );

      final outcome = await api.lookupProduct('6901234567890');
      expect(seenAuthHeader, 'APPCODE local-saved-appcode');
      expect(
        seenUri.toString(),
        '${SettingsService.defaultUniversalApiUrl}6901234567890',
      );
      expect(outcome.status, BarcodeLookupStatus.found);
      expect(outcome.product?.name, '雪碧柠檬味汽水');
      expect(outcome.product?.brand, '雪碧');
      expect(outcome.product?.size, '500ml');
      expect(outcome.product?.type, '碳酸饮料');
    });

    test('reports invalid AppCode on HTTP 403', () async {
      final settings = SettingsService();
      await settings.setApiAppCode('bad-code');

      final api = ApiService(
        settingsService: settings,
        httpClient: MockClient((_) async => http.Response('Unauthorized', 403)),
        isCloudSignedIn: () => false,
        readEnvAppCode: () => '',
      );

      final outcome = await api.lookupProduct('6901234567890');
      expect(outcome.status, BarcodeLookupStatus.networkError);
      expect(outcome.product, isNull);
      expect(outcome.message, contains('403'));
    });

    test('reports notFound when upstream returns empty product info', () async {
      final settings = SettingsService();
      await settings.setApiAppCode('valid-code');

      final api = ApiService(
        settingsService: settings,
        httpClient: MockClient(
          (_) async => http.Response(jsonEncode({'status': '201', 'msg': 'not found'}), 200),
        ),
        isCloudSignedIn: () => false,
        readEnvAppCode: () => '',
      );

      final outcome = await api.lookupProduct('6909999999999');
      expect(outcome.status, BarcodeLookupStatus.notFound);
      expect(outcome.product, isNull);
    });
  });
}
