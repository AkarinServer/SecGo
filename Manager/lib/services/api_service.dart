import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:manager/models/product.dart';
import 'package:manager/services/cloud_api_client.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/services/middleware/product_middleware.dart';
import 'package:manager/services/middleware/universal_product_middleware.dart';
import 'package:manager/services/settings_service.dart';

class ApiService {
  final SettingsService _settingsService = SettingsService();
  final CloudApiClient _cloudApiClient;

  ApiService({CloudApiClient? cloudApiClient})
      : _cloudApiClient = cloudApiClient ?? CloudApiClient();

  Future<Product?> getProduct(String barcode) async {
    try {
      // 1. Prefer CloudServer cached AliCloud barcode proxy when signed in
      //    (keeps AliCloud AppCode strictly server-side; works on Flutter Web too)
      if (CloudAuthService.instance.isSignedIn) {
        final cloudHit = await _cloudApiClient.lookupBarcode(barcode);
        if (cloudHit != null) return cloudHit;
      }

      // 2. Fallback to direct AliCloud API (offline / LAN-only native mode)
      final apiUrl = await _settingsService.getApiUrl();
      ProductMiddleware middleware = UniversalProductMiddleware();

      if (apiUrl.isNotEmpty) {
        final fullUrl = '$apiUrl$barcode';
        final headers = <String, String>{};

        final appCode = dotenv.isInitialized ? dotenv.env['ALI_CLOUD_APP_CODE'] : null;
        if (appCode != null && appCode.isNotEmpty) {
          headers['Authorization'] = 'APPCODE $appCode';
        } else {
          debugPrint('AliCloud AppCode is missing in .env and CloudServer lookup unavailable');
          return null;
        }

        final extResponse = await http
            .get(Uri.parse(fullUrl), headers: headers)
            .timeout(const Duration(seconds: 10));
        if (extResponse.statusCode == 200) {
          final data = jsonDecode(extResponse.body);
          return middleware.parse(barcode, data);
        }
      }
    } catch (e) {
      debugPrint('Error getting product: $e');
    }
    return null;
  }
}
