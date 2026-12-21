import 'package:flutter/foundation.dart';
import 'package:manager/db/database_helper.dart';
import 'package:manager/models/order.dart';
import 'package:manager/models/product.dart';
import 'package:manager/services/cloud_api_client.dart';
import 'package:manager/services/cloud_auth_service.dart';

/// Bridges native Manager's local SQLite database with SecGo CloudServer so
/// mobile/desktop inventory edits, barcode scans, and order history stay in sync
/// both inside and outside the store LAN.
///
/// NOTE: Only imported on native (IO) screens — never imported by Web WASM console.
class CloudLocalSyncService {
  CloudLocalSyncService._();

  static final CloudLocalSyncService instance = CloudLocalSyncService._();

  final CloudApiClient _api = CloudApiClient();

  bool get isSignedIn => CloudAuthService.instance.isSignedIn;

  /// Bidirectional field-level merge between local SQLite catalog and CloudServer.
  Future<bool> syncCatalogWithCloud() async {
    if (!isSignedIn) return false;
    try {
      final localProducts =
          await DatabaseHelper.instance.getAllProducts(includeDeleted: true);
      final remoteMerged = await _api.syncProducts(localProducts);
      if (remoteMerged.isNotEmpty) {
        final localMap = {for (final p in localProducts) p.barcode: p};
        final toWrite = <Product>[];
        for (final remote in remoteMerged) {
          final local = localMap[remote.barcode];
          if (local == null) {
            toWrite.add(remote);
          } else {
            toWrite.add(Product.mergeFieldVersions(local, remote));
          }
        }
        await DatabaseHelper.instance.upsertProductsBatch(toWrite);
      }
      return true;
    } catch (e) {
      debugPrint('CloudLocalSyncService.syncCatalogWithCloud failed: $e');
      return false;
    }
  }

  /// Fetches recent Cloud orders into local SQLite cache for offline/remote analytics.
  Future<bool> syncOrdersFromCloud({int limit = 200}) async {
    if (!isSignedIn) return false;
    try {
      final res = await _api.queryOrders(limit: limit);
      if (res.orders.isEmpty) return true;
      final storeFallbackKey = 'cloud_${CloudAuthService.instance.storeId}';
      final grouped = <String, List<Order>>{};
      for (final order in res.orders) {
        final key = (order.deviceId != null && order.deviceId!.isNotEmpty)
            ? order.deviceId!
            : storeFallbackKey;
        grouped.putIfAbsent(key, () => <Order>[]).add(order);
      }
      for (final entry in grouped.entries) {
        await DatabaseHelper.instance.cacheOrdersForKiosk(entry.key, entry.value);
      }
      return true;
    } catch (e) {
      debugPrint('CloudLocalSyncService.syncOrdersFromCloud failed: $e');
      return false;
    }
  }

  /// Immediately pushes one or more local product changes to CloudServer if signed in.
  Future<bool> pushProductsIfSignedIn(List<Product> products) async {
    if (!isSignedIn || products.isEmpty) return false;
    try {
      final merged = await _api.syncProducts(products);
      final touched = {for (final p in products) p.barcode};
      final updatedLocal = merged.where((p) => touched.contains(p.barcode)).toList();
      if (updatedLocal.isNotEmpty) {
        await DatabaseHelper.instance.upsertProductsBatch(updatedLocal);
      }
      return true;
    } catch (e) {
      debugPrint('CloudLocalSyncService.pushProductsIfSignedIn failed: $e');
      return false;
    }
  }

  /// Propagates a soft-delete immediately to CloudServer if signed in.
  Future<bool> deleteProductIfSignedIn(String barcode) async {
    if (!isSignedIn) return false;
    try {
      await _api.deleteProduct(barcode);
      return true;
    } catch (e) {
      debugPrint('CloudLocalSyncService.deleteProductIfSignedIn failed: $e');
      return false;
    }
  }
}
