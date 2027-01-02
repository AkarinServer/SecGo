import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:manager/models/order.dart';
import 'package:manager/models/product.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class CloudBarcodeLookupResult {
  final int statusCode;
  final Product? product;
  final String? error;

  const CloudBarcodeLookupResult({
    required this.statusCode,
    this.product,
    this.error,
  });
}

class CloudDeviceInfo {
  final String deviceId;
  final String storeId;
  final String label;
  final List<String> scopes;
  final bool online;
  final bool wsConnected;
  final int lastHeartbeatAt;
  final int configRev;
  final int qrRev;
  final Map<String, dynamic> telemetry;

  const CloudDeviceInfo({
    required this.deviceId,
    required this.storeId,
    required this.label,
    required this.scopes,
    required this.online,
    required this.wsConnected,
    required this.lastHeartbeatAt,
    required this.configRev,
    required this.qrRev,
    required this.telemetry,
  });

  factory CloudDeviceInfo.fromJson(Map<String, dynamic> json) {
    return CloudDeviceInfo(
      deviceId: json['deviceId']?.toString() ?? '',
      storeId: json['storeId']?.toString() ?? 'default',
      label: json['label']?.toString() ?? '',
      scopes: (json['scopes'] is List)
          ? (json['scopes'] as List).map((e) => e.toString()).toList()
          : const [],
      online: json['online'] == true,
      wsConnected: json['wsConnected'] == true,
      lastHeartbeatAt: (json['lastHeartbeatAt'] as num?)?.toInt() ?? 0,
      configRev: (json['configRev'] as num?)?.toInt() ?? 0,
      qrRev: (json['qrRev'] as num?)?.toInt() ?? 0,
      telemetry: json['telemetry'] is Map
          ? Map<String, dynamic>.from(json['telemetry'] as Map)
          : const {},
    );
  }
}

class CloudCommandInfo {
  final String id;
  final String deviceId;
  final String type;
  final bool safeOnly;
  final String status;
  final String createdBy;
  final int createdAt;
  final int updatedAt;
  final Map<String, dynamic> payload;
  final Map<String, dynamic>? result;

  const CloudCommandInfo({
    required this.id,
    required this.deviceId,
    required this.type,
    required this.safeOnly,
    required this.status,
    required this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    required this.payload,
    this.result,
  });

  factory CloudCommandInfo.fromJson(Map<String, dynamic> json) {
    return CloudCommandInfo(
      id: json['id']?.toString() ?? '',
      deviceId: json['deviceId']?.toString() ?? '',
      type: json['type']?.toString() ?? '',
      safeOnly: json['safeOnly'] != false,
      status: json['status']?.toString() ?? 'pending',
      createdBy: json['createdBy']?.toString() ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      payload: json['payload'] is Map
          ? Map<String, dynamic>.from(json['payload'] as Map)
          : const {},
      result: json['result'] is Map
          ? Map<String, dynamic>.from(json['result'] as Map)
          : null,
    );
  }
}

class CloudBackupInfo {
  final String id;
  final String deviceId;
  final int sizeBytes;
  final String sha256;
  final String createdBy;
  final int createdAt;

  const CloudBackupInfo({
    required this.id,
    required this.deviceId,
    required this.sizeBytes,
    required this.sha256,
    required this.createdBy,
    required this.createdAt,
  });

  factory CloudBackupInfo.fromJson(Map<String, dynamic> json) {
    return CloudBackupInfo(
      id: json['id']?.toString() ?? '',
      deviceId: json['deviceId']?.toString() ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      sha256: json['sha256']?.toString() ?? '',
      createdBy: json['createdBy']?.toString() ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class CloudOrderSummary {
  final int paidCount;
  final double totalRevenue;
  final double alipayRevenue;
  final double wechatRevenue;
  final double manualRevenue;

  const CloudOrderSummary({
    required this.paidCount,
    required this.totalRevenue,
    required this.alipayRevenue,
    required this.wechatRevenue,
    required this.manualRevenue,
  });

  factory CloudOrderSummary.fromJson(Map<String, dynamic> json) {
    return CloudOrderSummary(
      paidCount: (json['paidCount'] as num?)?.toInt() ?? 0,
      totalRevenue: (json['totalRevenue'] as num?)?.toDouble() ?? 0,
      alipayRevenue: (json['alipayRevenue'] as num?)?.toDouble() ?? 0,
      wechatRevenue: (json['wechatRevenue'] as num?)?.toDouble() ?? 0,
      manualRevenue: (json['manualRevenue'] as num?)?.toDouble() ?? 0,
    );
  }
}

class CloudStoreInfo {
  final String storeId;
  final String label;
  final int createdAt;
  final int lastSeenAt;

  const CloudStoreInfo({
    required this.storeId,
    required this.label,
    required this.createdAt,
    required this.lastSeenAt,
  });

  factory CloudStoreInfo.fromJson(Map<String, dynamic> json) {
    return CloudStoreInfo(
      storeId: json['storeId']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      lastSeenAt: (json['lastSeenAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class CloudAdminSessionInfo {
  final String device;
  final String subject;
  final String label;
  final String provider;
  final String role;
  final int createdAt;
  final int expires;

  const CloudAdminSessionInfo({
    required this.device,
    required this.subject,
    required this.label,
    required this.provider,
    required this.role,
    required this.createdAt,
    required this.expires,
  });

  factory CloudAdminSessionInfo.fromJson(Map<String, dynamic> json) {
    return CloudAdminSessionInfo(
      device: json['device']?.toString() ?? '',
      subject: json['subject']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      provider: json['provider']?.toString() ?? '',
      role: json['role']?.toString() ?? 'admin',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      expires: (json['expires'] as num?)?.toInt() ?? 0,
    );
  }
}

class CloudPitrBookmarkInfo {
  final String bookmark;
  final String label;
  final String createdBy;
  final int? targetTimestampMs;
  final int createdAt;

  const CloudPitrBookmarkInfo({
    required this.bookmark,
    required this.label,
    required this.createdBy,
    this.targetTimestampMs,
    required this.createdAt,
  });

  factory CloudPitrBookmarkInfo.fromJson(Map<String, dynamic> json) {
    return CloudPitrBookmarkInfo(
      bookmark: json['bookmark']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      createdBy: json['createdBy']?.toString() ?? '',
      targetTimestampMs: (json['targetTimestampMs'] as num?)?.toInt(),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Pure-Dart (Web WASM + Native) typed client for SecGo CloudServer on Cloudflare Workers.
class CloudApiClient {
  final CloudAuthService _auth;
  final http.Client _client;

  CloudApiClient({CloudAuthService? auth, http.Client? client})
      : _auth = auth ?? CloudAuthService.instance,
        _client = client ?? http.Client();

  CloudSession _requireSession() {
    final s = _auth.session;
    if (s == null) {
      throw StateError('Not signed in to CloudServer');
    }
    return s;
  }

  Map<String, String> _authHeaders(CloudSession s, {String? contentType}) {
    return {
      'Authorization': 'Bearer ${s.token}',
      'Accept': 'application/json',
      'Content-Type': ?contentType,
    };
  }

  Uri _storeUri(CloudSession s, String subPath, [Map<String, String>? query]) {
    final encodedStore = Uri.encodeComponent(s.storeId);
    final cleanSub = subPath.startsWith('/') ? subPath : '/$subPath';
    return Uri.parse('${s.baseUrl}/api/stores/$encodedStore$cleanSub')
        .replace(queryParameters: query);
  }

  /// Requests a short-lived single-use WS ticket via Bearer header so long-lived admin tokens
  /// are never exposed in WebSocket URLs, then opens the store Hibernation WebSocket stream.
  Future<WebSocketChannel> connectStoreWebSocket() async {
    final s = _requireSession();
    final resp = await _client
        .post(_storeUri(s, '/ws-ticket'), headers: _authHeaders(s))
        .timeout(const Duration(seconds: 10));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final ticket = data['ticket']?.toString() ?? '';
    if (ticket.isEmpty) {
      throw StateError('Missing ws ticket from CloudServer');
    }
    final httpUri = _storeUri(s, '/ws', {'ticket': ticket});
    final wsUri = httpUri.replace(scheme: httpUri.scheme == 'https' ? 'wss' : 'ws');
    return WebSocketChannel.connect(wsUri);
  }

  // ==================== Stores & Admin Sessions ====================

  Future<List<CloudStoreInfo>> listStores() async {
    final s = _requireSession();
    final resp = await _client
        .get(Uri.parse('${s.baseUrl}/api/stores'), headers: _authHeaders(s))
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['stores'] is List ? data['stores'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => CloudStoreInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<void> createStore({required String storeId, String label = ''}) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          Uri.parse('${s.baseUrl}/api/stores'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({'storeId': storeId.trim(), 'label': label.trim()}),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  Future<({List<CloudAdminSessionInfo> sessions, String currentDevice})> listSessions() async {
    final s = _requireSession();
    final resp = await _client
        .get(Uri.parse('${s.baseUrl}/api/sessions'), headers: _authHeaders(s))
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['sessions'] is List ? data['sessions'] as List : const [];
    return (
      sessions: list
          .whereType<Map>()
          .map((m) => CloudAdminSessionInfo.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      currentDevice: data['currentDevice']?.toString() ?? s.device,
    );
  }

  Future<void> revokeSession(String device) async {
    final s = _requireSession();
    final resp = await _client
        .delete(
          Uri.parse('${s.baseUrl}/api/sessions/${Uri.encodeComponent(device)}'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  Future<int> revokeOtherSessions() async {
    final s = _requireSession();
    final resp = await _client
        .post(
          Uri.parse('${s.baseUrl}/api/sessions/revoke-others'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['revoked'] as num?)?.toInt() ?? 0;
  }

  // ==================== Admin Allowlist Management ====================

  Future<
      ({
        String role,
        bool canManage,
        List<String> bootstrapGoogle,
        List<String> bootstrapMicrosoft,
        List<({String provider, String email, String addedBy, int addedAt})> dynamicEntries,
      })> getAdminAllowlist() async {
    final s = _requireSession();
    final resp = await _client
        .get(Uri.parse('${s.baseUrl}/api/admin/allowlist'), headers: _authHeaders(s))
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final bootstrap = data['bootstrap'] is Map
        ? Map<String, dynamic>.from(data['bootstrap'] as Map)
        : const <String, dynamic>{};
    final dynRaw = data['dynamic'] is List ? data['dynamic'] as List : const [];
    final role = data['role']?.toString() ?? s.role;
    return (
      role: role,
      canManage: data['canManage'] == true || role == 'owner',
      bootstrapGoogle: (bootstrap['google'] is List)
          ? (bootstrap['google'] as List).map((e) => e.toString()).toList()
          : <String>[],
      bootstrapMicrosoft: (bootstrap['microsoft'] is List)
          ? (bootstrap['microsoft'] as List).map((e) => e.toString()).toList()
          : <String>[],
      dynamicEntries: dynRaw.whereType<Map>().map((m) {
        return (
          provider: m['provider']?.toString() ?? 'all',
          email: m['email']?.toString() ?? '',
          addedBy: m['addedBy']?.toString() ?? '',
          addedAt: (m['addedAt'] as num?)?.toInt() ?? 0,
        );
      }).toList(),
    );
  }

  Future<void> addAdminAllowlistEmail({
    required String email,
    String provider = 'all',
  }) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          Uri.parse('${s.baseUrl}/api/admin/allowlist'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({'email': email.trim(), 'provider': provider}),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  Future<int> removeAdminAllowlistEmail({
    required String email,
    required String provider,
  }) async {
    final s = _requireSession();
    final uri = Uri.parse('${s.baseUrl}/api/admin/allowlist').replace(
      queryParameters: {'email': email.trim(), 'provider': provider},
    );
    final resp = await _client
        .delete(uri, headers: _authHeaders(s))
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    try {
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      return (data['revokedSessions'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  // ==================== Barcode Proxy (AliCloud cached on CloudServer) ====================

  Future<CloudBarcodeLookupResult> lookupBarcodeDetailed(String barcode) async {
    final s = _auth.session;
    if (s == null) {
      return const CloudBarcodeLookupResult(statusCode: 401, error: '未登录云端');
    }
    try {
      final uri = Uri.parse('${s.baseUrl}/api/barcode/${Uri.encodeComponent(barcode.trim())}');
      final resp = await _client
          .get(uri, headers: _authHeaders(s))
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        String? serverErr;
        try {
          final parsed = jsonDecode(resp.body);
          if (parsed is Map && parsed['error'] != null) {
            serverErr = parsed['error'].toString();
          }
        } catch (_) {}
        return CloudBarcodeLookupResult(statusCode: resp.statusCode, error: serverErr);
      }
      final data = jsonDecode(resp.body);
      if (data is! Map) {
        return const CloudBarcodeLookupResult(statusCode: 502, error: '云端返回格式异常');
      }
      final name = data['name']?.toString().trim() ?? '';
      if (name.isEmpty) {
        return const CloudBarcodeLookupResult(statusCode: 404, error: '云端未查到该条码商品信息');
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      return CloudBarcodeLookupResult(
        statusCode: 200,
        product: Product(
          barcode: barcode.trim(),
          name: name,
          price: (data['price'] as num?)?.toDouble() ?? 0.0,
          lastUpdated: now,
          metaUpdatedAt: now,
          stockUpdatedAt: now,
          brand: data['brand']?.toString(),
          size: data['size']?.toString(),
          type: data['type']?.toString(),
        ),
      );
    } catch (e) {
      debugPrint('CloudApiClient lookupBarcode error: $e');
      return CloudBarcodeLookupResult(statusCode: 0, error: e.toString());
    }
  }

  Future<Product?> lookupBarcode(String barcode) async {
    final result = await lookupBarcodeDetailed(barcode);
    return result.product;
  }

  // ==================== Fleet & Pairing ====================

  Future<List<CloudDeviceInfo>> listDevices() async {
    final s = _requireSession();
    final resp = await _client
        .get(_storeUri(s, '/devices'), headers: _authHeaders(s))
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['devices'] is List ? data['devices'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => CloudDeviceInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<({String deviceToken, String deviceId, String storeId, String label})> pairDevice({
    required String deviceId,
    required String label,
    List<String> scopes = const ['control', 'sync'],
  }) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          _storeUri(s, '/devices/pair'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({
            'deviceId': deviceId.trim(),
            'label': label.trim().isEmpty ? deviceId.trim() : label.trim(),
            'scopes': scopes,
          }),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (
      deviceToken: data['deviceToken']?.toString() ?? '',
      deviceId: data['deviceId']?.toString() ?? deviceId.trim(),
      storeId: data['storeId']?.toString() ?? s.storeId,
      label: data['label']?.toString() ?? label,
    );
  }

  Future<void> revokeDevice(String deviceId) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/revoke'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  // ==================== Remote Commands ====================

  Future<({CloudCommandInfo command, bool pushedRealtime})> enqueueCommand({
    required String deviceId,
    required String type,
    Map<String, dynamic> payload = const {},
    bool forceImmediate = false,
  }) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/commands'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({
            'type': type,
            'payload': payload,
            'forceImmediate': forceImmediate,
          }),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (
      command: CloudCommandInfo.fromJson(
        Map<String, dynamic>.from(data['command'] as Map),
      ),
      pushedRealtime: data['pushedRealtime'] == true,
    );
  }

  Future<List<CloudCommandInfo>> listCommands(String deviceId, {int limit = 30}) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/commands', {
            'limit': '$limit',
          }),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['commands'] is List ? data['commands'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => CloudCommandInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  // ==================== Products ====================

  Future<List<Product>> listProducts({bool includeDeleted = false}) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(s, '/products', {'include_deleted': includeDeleted ? '1' : '0'}),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 15));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['products'] is List ? data['products'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => Product.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<List<Product>> syncProducts(List<Product> products) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          _storeUri(s, '/products/sync'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({
            'products': products.map((p) => p.toJson()).toList(),
          }),
        )
        .timeout(const Duration(seconds: 20));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['products'] is List ? data['products'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => Product.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<void> deleteProduct(String barcode) async {
    final s = _requireSession();
    final resp = await _client
        .delete(
          _storeUri(s, '/products/${Uri.encodeComponent(barcode)}'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  // ==================== Orders ====================

  Future<({List<Order> orders, CloudOrderSummary summary})> queryOrders({
    String? deviceId,
    int sinceMs = 0,
    int? untilMs,
    String? status,
    int limit = 200,
  }) async {
    final s = _requireSession();
    final query = <String, String>{
      'sinceMs': '$sinceMs',
      'limit': '$limit',
      if (untilMs != null && untilMs > 0) 'untilMs': '$untilMs',
      if (deviceId != null && deviceId.isNotEmpty) 'deviceId': deviceId,
      if (status != null && status.isNotEmpty) 'status': status,
    };
    final resp = await _client
        .get(_storeUri(s, '/orders', query), headers: _authHeaders(s))
        .timeout(const Duration(seconds: 15));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['orders'] is List ? data['orders'] as List : const [];
    final orders = list
        .whereType<Map>()
        .map((m) => Order.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    final summary = CloudOrderSummary.fromJson(
      data['summary'] is Map
          ? Map<String, dynamic>.from(data['summary'] as Map)
          : const {},
    );
    return (orders: orders, summary: summary);
  }

  // ==================== Store & Device Config ====================

  Future<({Map<String, dynamic> config, int rev})> getDeviceConfig(String deviceId) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/config'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (
      config: data['config'] is Map
          ? Map<String, dynamic>.from(data['config'] as Map)
          : <String, dynamic>{},
      rev: (data['rev'] as num?)?.toInt() ?? 0,
    );
  }

  Future<({bool ok, bool conflict, int rev, Map<String, dynamic> config})> updateDeviceConfig({
    required String deviceId,
    required Map<String, dynamic> config,
    int? baseRev,
    bool force = false,
  }) async {
    final s = _requireSession();
    final resp = await _client
        .put(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/config'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({
            'config': config,
            'baseRev': ?baseRev,
            'force': force,
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200 && resp.statusCode != 409) {
      _throwIfFailed(resp);
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (
      ok: resp.statusCode == 200,
      conflict: resp.statusCode == 409,
      rev: (data['rev'] as num?)?.toInt() ?? 0,
      config: data['config'] is Map
          ? Map<String, dynamic>.from(data['config'] as Map)
          : <String, dynamic>{},
    );
  }

  // ==================== Payment QRs ====================

  Future<({int rev, List<Map<String, dynamic>> items})> listDeviceQrs(String deviceId) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/qrs'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['items'] is List ? data['items'] as List : const [];
    return (
      rev: (data['rev'] as num?)?.toInt() ?? 0,
      items: list.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList(),
    );
  }

  Future<Uint8List?> fetchQrImageBytes(String deviceId, String provider) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(
            s,
            '/devices/${Uri.encodeComponent(deviceId)}/qrs/${Uri.encodeComponent(provider)}',
          ),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) return null;
    return resp.bodyBytes;
  }

  Future<int> uploadQrImage({
    required String deviceId,
    required String provider,
    required Uint8List bytes,
    String contentType = 'image/png',
  }) async {
    final s = _requireSession();
    final resp = await _client
        .put(
          _storeUri(
            s,
            '/devices/${Uri.encodeComponent(deviceId)}/qrs/${Uri.encodeComponent(provider)}',
          ),
          headers: _authHeaders(s, contentType: contentType),
          body: bytes,
        )
        .timeout(const Duration(seconds: 20));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['rev'] as num?)?.toInt() ?? 0;
  }

  Future<void> deleteQrImage(String deviceId, String provider) async {
    final s = _requireSession();
    final resp = await _client
        .delete(
          _storeUri(
            s,
            '/devices/${Uri.encodeComponent(deviceId)}/qrs/${Uri.encodeComponent(provider)}',
          ),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  // ==================== Backups & 30-Day PITR ====================

  Future<List<CloudBackupInfo>> listBackups({String deviceId = 'all'}) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(s, '/devices/${Uri.encodeComponent(deviceId)}/backups'),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 15));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['backups'] is List ? data['backups'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => CloudBackupInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<String> getBackupSignedUrl(String deviceId, String backupId) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(
            s,
            '/devices/${Uri.encodeComponent(deviceId)}/backups/${Uri.encodeComponent(backupId)}',
            {'signedUrl': '1'},
          ),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['url']?.toString() ?? '';
  }

  Future<void> deleteBackup(String deviceId, String backupId) async {
    final s = _requireSession();
    final resp = await _client
        .delete(
          _storeUri(
            s,
            '/devices/${Uri.encodeComponent(deviceId)}/backups/${Uri.encodeComponent(backupId)}',
          ),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
  }

  Future<List<CloudPitrBookmarkInfo>> listPitrBookmarks({int limit = 25}) async {
    final s = _requireSession();
    final resp = await _client
        .get(
          _storeUri(s, '/pitr/bookmarks', {'limit': '$limit'}),
          headers: _authHeaders(s),
        )
        .timeout(const Duration(seconds: 12));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = data['bookmarks'] is List ? data['bookmarks'] as List : const [];
    return list
        .whereType<Map>()
        .map((m) => CloudPitrBookmarkInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<String> createPitrBookmark({int? timestampMs, String? label}) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          _storeUri(s, '/pitr/bookmark'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({
            'timestampMs': ?timestampMs,
            if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
          }),
        )
        .timeout(const Duration(seconds: 15));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['bookmark']?.toString() ?? '';
  }

  Future<({String targetBookmark, String undoBookmark})> restorePitr({
    String? bookmark,
    int? timestampMs,
  }) async {
    final s = _requireSession();
    final resp = await _client
        .post(
          _storeUri(s, '/pitr/restore'),
          headers: _authHeaders(s, contentType: 'application/json'),
          body: jsonEncode({
            'bookmark': ?bookmark,
            'timestampMs': ?timestampMs,
          }),
        )
        .timeout(const Duration(seconds: 20));
    _throwIfFailed(resp);
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (
      targetBookmark: data['targetBookmark']?.toString() ?? '',
      undoBookmark: data['undoBookmark']?.toString() ?? '',
    );
  }

  void _throwIfFailed(http.Response resp) {
    if (resp.statusCode >= 200 && resp.statusCode < 300) return;
    String msg = 'HTTP ${resp.statusCode}';
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['error'] != null) {
        msg = '${resp.statusCode}: ${decoded['error']}';
      }
    } catch (_) {}
    throw Exception(msg);
  }
}
