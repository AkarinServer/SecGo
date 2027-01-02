import 'dart:async';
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

enum BarcodeLookupStatus {
  found,
  notFound,
  missingAppCode,
  networkError,
}

class BarcodeLookupOutcome {
  final BarcodeLookupStatus status;
  final Product? product;
  final String? message;

  const BarcodeLookupOutcome({
    required this.status,
    this.product,
    this.message,
  });
}

class ApiService {
  final SettingsService _settingsService;
  final CloudApiClient _cloudApiClient;
  final http.Client _httpClient;
  final bool Function() _isCloudSignedIn;
  final String? Function() _readEnvAppCode;

  ApiService({
    SettingsService? settingsService,
    CloudApiClient? cloudApiClient,
    http.Client? httpClient,
    bool Function()? isCloudSignedIn,
    String? Function()? readEnvAppCode,
  })  : _settingsService = settingsService ?? SettingsService(),
        _cloudApiClient = cloudApiClient ?? CloudApiClient(),
        _httpClient = httpClient ?? http.Client(),
        _isCloudSignedIn = isCloudSignedIn ?? (() => CloudAuthService.instance.isSignedIn),
        _readEnvAppCode = readEnvAppCode ??
            (() => dotenv.isInitialized ? dotenv.env['ALI_CLOUD_APP_CODE'] : null);

  Future<String> _resolveLocalAppCode() async {
    final saved = (await _settingsService.getApiAppCode()).trim();
    if (saved.isNotEmpty) return saved;
    return (_readEnvAppCode() ?? '').trim();
  }

  Future<BarcodeLookupOutcome> lookupProduct(String barcode) async {
    final cleanBarcode = barcode.trim();
    if (cleanBarcode.isEmpty) {
      return const BarcodeLookupOutcome(
        status: BarcodeLookupStatus.notFound,
        message: '条码为空',
      );
    }

    CloudBarcodeLookupResult? cloudResult;
    // 1. Prefer CloudServer cached AliCloud barcode proxy when signed in
    //    (keeps AliCloud AppCode strictly server-side; works on Flutter Web too)
    if (_isCloudSignedIn()) {
      cloudResult = await _cloudApiClient.lookupBarcodeDetailed(cleanBarcode);
      if (cloudResult.product != null) {
        return BarcodeLookupOutcome(
          status: BarcodeLookupStatus.found,
          product: cloudResult.product,
        );
      }
    }

    // 2. Fallback to direct AliCloud API (offline / LAN-only native mode)
    final appCode = await _resolveLocalAppCode();
    if (appCode.isEmpty) {
      if (cloudResult != null) {
        if (cloudResult.statusCode == 404) {
          return const BarcodeLookupOutcome(
            status: BarcodeLookupStatus.notFound,
            message: '云端未查到该条码商品信息，请手动填写',
          );
        }
        if (cloudResult.statusCode == 503) {
          return const BarcodeLookupOutcome(
            status: BarcodeLookupStatus.missingAppCode,
            message: '云端未配置阿里云 AppCode，请在设置中配置本地 AppCode 或联系管理员',
          );
        }
        return BarcodeLookupOutcome(
          status: BarcodeLookupStatus.networkError,
          message: cloudResult.statusCode == 0
              ? '无法连接云端查询条码，请检查网络或配置本地阿里云 AppCode'
              : '云端条码查询失败（HTTP ${cloudResult.statusCode}），请手动填写',
        );
      }
      debugPrint('AliCloud AppCode is missing in settings/.env and CloudServer is not signed in');
      return const BarcodeLookupOutcome(
        status: BarcodeLookupStatus.missingAppCode,
        message: '未登录云端且未配置阿里云 AppCode，无法自动获取商品信息',
      );
    }

    final apiUrl = (await _settingsService.getApiUrl()).trim();
    if (apiUrl.isEmpty) {
      return const BarcodeLookupOutcome(
        status: BarcodeLookupStatus.missingAppCode,
        message: '商品 API 地址未配置',
      );
    }

    try {
      final ProductMiddleware middleware = UniversalProductMiddleware();
      final fullUrl = '$apiUrl${Uri.encodeComponent(cleanBarcode)}';
      final extResponse = await _httpClient
          .get(
            Uri.parse(fullUrl),
            headers: {
              'Authorization': 'APPCODE $appCode',
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 10));

      if (extResponse.statusCode == 200) {
        final data = jsonDecode(extResponse.body);
        if (data is Map<String, dynamic>) {
          final parsed = middleware.parse(cleanBarcode, data);
          if (parsed != null) {
            return BarcodeLookupOutcome(
              status: BarcodeLookupStatus.found,
              product: parsed,
            );
          }
        }
        return const BarcodeLookupOutcome(
          status: BarcodeLookupStatus.notFound,
          message: '阿里云未查到该条码商品信息，请手动填写',
        );
      }

      if (extResponse.statusCode == 401 || extResponse.statusCode == 403) {
        return BarcodeLookupOutcome(
          status: BarcodeLookupStatus.networkError,
          message: '阿里云 AppCode 无效或已过期/额度不足（HTTP ${extResponse.statusCode}）',
        );
      }

      return BarcodeLookupOutcome(
        status: BarcodeLookupStatus.networkError,
        message: '阿里云商品接口返回异常（HTTP ${extResponse.statusCode}）',
      );
    } on TimeoutException {
      return const BarcodeLookupOutcome(
        status: BarcodeLookupStatus.networkError,
        message: '连接阿里云商品接口超时，请检查当前网络是否可访问公网',
      );
    } catch (e) {
      debugPrint('Error getting product: $e');
      return const BarcodeLookupOutcome(
        status: BarcodeLookupStatus.networkError,
        message: '无法连接阿里云商品接口，请检查当前网络是否可访问公网',
      );
    }
  }

  Future<Product?> getProduct(String barcode) async {
    final outcome = await lookupProduct(barcode);
    return outcome.product;
  }
}
