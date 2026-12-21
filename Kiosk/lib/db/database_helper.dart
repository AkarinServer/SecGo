import 'dart:io';

import 'package:kiosk/models/order.dart';
import 'package:kiosk/models/product.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;

  DatabaseHelper._init();

  static void setDatabaseForTesting(Database? db) {
    _database = db;
  }

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('kiosk.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(
      path,
      version: 6,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
    );
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE products (
        barcode TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        price REAL NOT NULL,
        last_updated INTEGER NOT NULL,
        meta_updated_at INTEGER NOT NULL DEFAULT 0,
        stock_updated_at INTEGER NOT NULL DEFAULT 0,
        brand TEXT,
        size TEXT,
        type TEXT,
        cost_price REAL,
        stock INTEGER,
        deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE orders (
        id TEXT PRIMARY KEY,
        items TEXT NOT NULL,
        total_amount REAL NOT NULL,
        timestamp INTEGER NOT NULL,
        synced INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'pending',
        manual_confirmed_at_ms INTEGER,
        alipay_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
        alipay_checkout_time_ms INTEGER,
        alipay_matched_key TEXT,
        alipay_matched_post_time_ms INTEGER,
        alipay_matched_title TEXT,
        alipay_matched_text TEXT,
        alipay_matched_parsed_amount_fen INTEGER,
        wechat_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
        wechat_checkout_time_ms INTEGER,
        wechat_matched_key TEXT,
        wechat_matched_post_time_ms INTEGER,
        wechat_matched_title TEXT,
        wechat_matched_text TEXT,
        wechat_matched_parsed_amount_fen INTEGER
      )
    ''');

    await _createAppMetaTable(db);
  }

  Future<void> _createAppMetaTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE products ADD COLUMN brand TEXT');
      await db.execute('ALTER TABLE products ADD COLUMN size TEXT');
      await db.execute('ALTER TABLE products ADD COLUMN type TEXT');
    }
    if (oldVersion < 3) {
      await db.execute(
        'ALTER TABLE orders ADD COLUMN alipay_notify_checked_amount INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute('ALTER TABLE orders ADD COLUMN alipay_checkout_time_ms INTEGER');
      await db.execute('ALTER TABLE orders ADD COLUMN alipay_matched_key TEXT');
      await db.execute('ALTER TABLE orders ADD COLUMN alipay_matched_post_time_ms INTEGER');
      await db.execute('ALTER TABLE orders ADD COLUMN alipay_matched_title TEXT');
      await db.execute('ALTER TABLE orders ADD COLUMN alipay_matched_text TEXT');
      await db.execute('ALTER TABLE orders ADD COLUMN alipay_matched_parsed_amount_fen INTEGER');
    }
    if (oldVersion < 4) {
      await db.execute(
        'ALTER TABLE orders ADD COLUMN wechat_notify_checked_amount INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute('ALTER TABLE orders ADD COLUMN wechat_checkout_time_ms INTEGER');
      await db.execute('ALTER TABLE orders ADD COLUMN wechat_matched_key TEXT');
      await db.execute('ALTER TABLE orders ADD COLUMN wechat_matched_post_time_ms INTEGER');
      await db.execute('ALTER TABLE orders ADD COLUMN wechat_matched_title TEXT');
      await db.execute('ALTER TABLE orders ADD COLUMN wechat_matched_text TEXT');
      await db.execute('ALTER TABLE orders ADD COLUMN wechat_matched_parsed_amount_fen INTEGER');
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE products ADD COLUMN cost_price REAL');
      await db.execute('ALTER TABLE products ADD COLUMN stock INTEGER');
      await db.execute('ALTER TABLE products ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0');
      await db.execute("ALTER TABLE orders ADD COLUMN status TEXT NOT NULL DEFAULT 'pending'");
      await db.execute('ALTER TABLE orders ADD COLUMN manual_confirmed_at_ms INTEGER');
      await db.execute(
        "UPDATE orders SET status = 'paid_alipay' WHERE alipay_notify_checked_amount = 1",
      );
      await db.execute(
        "UPDATE orders SET status = 'paid_wechat' WHERE wechat_notify_checked_amount = 1 AND status = 'pending'",
      );
      await _createAppMetaTable(db);
    }
    if (oldVersion < 6) {
      await db.execute(
        'ALTER TABLE products ADD COLUMN meta_updated_at INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE products ADD COLUMN stock_updated_at INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE products SET meta_updated_at = last_updated, stock_updated_at = last_updated',
      );
    }
  }

  Future<void> upsertProduct(Product product) async {
    if (product.barcode.trim().isEmpty) {
      throw ArgumentError('Product barcode cannot be empty');
    }
    final db = await instance.database;
    await db.insert(
      'products',
      product.toJson(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> syncProductsBatch(
    List<Product> products, {
    bool replace = false,
  }) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final existingByBarcode = <String, Product>{};
      if (!replace && products.isNotEmpty) {
        final rows = await txn.query('products');
        for (final row in rows) {
          final existing = Product.fromJson(row);
          if (existing.barcode.isNotEmpty) {
            existingByBarcode[existing.barcode] = existing;
          }
        }
      }

      final batch = txn.batch();
      if (replace) {
        batch.delete('products');
      }
      for (final product in products) {
        if (product.barcode.trim().isEmpty) {
          throw ArgumentError('Product barcode cannot be empty');
        }
        final toWrite = (!replace && existingByBarcode.containsKey(product.barcode))
            ? Product.mergeFieldVersions(existingByBarcode[product.barcode]!, product)
            : product;
        batch.insert(
          'products',
          toWrite.toJson(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<Product?> getProduct(String barcode, {bool includeDeleted = false}) async {
    final db = await instance.database;
    final maps = await db.query(
      'products',
      where: includeDeleted ? 'barcode = ?' : 'barcode = ? AND deleted = 0',
      whereArgs: [barcode],
    );

    if (maps.isNotEmpty) {
      return Product.fromJson(maps.first);
    }
    return null;
  }

  Future<List<Product>> getAllProducts({bool includeDeleted = false}) async {
    final db = await instance.database;
    final maps = await db.query(
      'products',
      where: includeDeleted ? null : 'deleted = 0',
    );
    return maps.map((json) => Product.fromJson(json)).toList();
  }

  Future<int> getProductCount({bool includeDeleted = false}) async {
    final db = await instance.database;
    final res = await db.rawQuery(
      includeDeleted
          ? 'SELECT COUNT(*) AS cnt FROM products'
          : 'SELECT COUNT(*) AS cnt FROM products WHERE deleted = 0',
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  Future<int> getNoBarcodeProductCount() async {
    final db = await instance.database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM products WHERE deleted = 0 AND barcode LIKE 'NB-%'",
    );
    return Sqflite.firstIntValue(res) ?? 0;
  }

  Future<int> getTodayPaidOrderCount() async {
    final summary = await getTodayPaidSummary();
    return summary.count;
  }

  Future<({int count, double revenue})> getTodayPaidSummary() async {
    final db = await instance.database;
    final now = DateTime.now();
    final startOfDayMs = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final res = await db.rawQuery(
      '''
      SELECT COUNT(*) AS cnt, COALESCE(SUM(total_amount), 0) AS rev FROM orders
      WHERE timestamp >= ?
        AND status IN ('paid_alipay', 'paid_wechat', 'paid_manual')
      ''',
      [startOfDayMs],
    );
    if (res.isEmpty) return (count: 0, revenue: 0.0);
    final row = res.first;
    final cnt = (row['cnt'] as num?)?.toInt() ?? 0;
    final rev = (row['rev'] as num?)?.toDouble() ?? 0.0;
    return (count: cnt, revenue: rev);
  }

  Future<List<Product>> searchProducts(String query) async {
    final db = await instance.database;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];
    final maps = await db.query(
      'products',
      where: 'deleted = 0 AND (barcode LIKE ? OR barcode LIKE ? OR name LIKE ?)',
      whereArgs: ['$trimmed%', '%$trimmed%', '%$trimmed%'],
      limit: 20,
    );
    return maps.map((json) => Product.fromJson(json)).toList();
  }

  Future<void> clearProducts() async {
    final db = await instance.database;
    await db.delete('products');
  }

  Future<void> _decrementStockInTxn(Transaction txn, List<OrderItem> items) async {
    if (items.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in items) {
      if (item.quantity <= 0) continue;
      await txn.rawUpdate(
        '''
        UPDATE products
        SET stock = CASE WHEN stock - ? < 0 THEN 0 ELSE stock - ? END,
            stock_updated_at = ?,
            last_updated = CASE WHEN last_updated < ? THEN ? ELSE last_updated END
        WHERE barcode = ? AND stock IS NOT NULL AND deleted = 0
        ''',
        [item.quantity, item.quantity, now, now, now, item.barcode],
      );
    }
  }

  Future<void> decrementStockForOrderItems(List<OrderItem> items) async {
    if (items.isEmpty) return;
    final db = await instance.database;
    await db.transaction((txn) async {
      await _decrementStockInTxn(txn, items);
    });
  }

  // App Meta Methods (mirrored into SQLite so single-file DB backup includes QRs & store config)
  Future<void> saveAppMeta(Map<String, String> entries) async {
    if (entries.isEmpty) return;
    final db = await instance.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in entries.entries) {
        batch.insert(
          'app_meta',
          {'key': entry.key, 'value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> deleteAppMetaKey(String key) async {
    if (key.isEmpty) return;
    final db = await instance.database;
    await db.delete(
      'app_meta',
      where: 'key = ?',
      whereArgs: [key],
    );
  }

  Future<Map<String, String>> getAllAppMeta() async {
    final db = await instance.database;
    final rows = await db.query('app_meta');
    return {
      for (final row in rows)
        if (row['key'] != null && row['value'] != null)
          row['key'].toString(): row['value'].toString(),
    };
  }

  // Order Methods
  Future<void> insertOrder(Order order) async {
    final db = await instance.database;
    await db.insert(
      'orders',
      order.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Order>> getAllOrders() async {
    final db = await instance.database;
    final maps = await db.query('orders', orderBy: 'timestamp DESC');
    return maps.map((map) => Order.fromMap(map)).toList();
  }

  Future<List<Order>> getUnsyncedOrders({int limit = 200}) async {
    final db = await instance.database;
    final maps = await db.query(
      'orders',
      where: 'synced = 0',
      orderBy: 'timestamp DESC',
      limit: limit,
    );
    return maps.map((map) => Order.fromMap(map)).toList();
  }

  Future<void> markOrdersSynced(List<String> orderIds) async {
    if (orderIds.isEmpty) return;
    final db = await instance.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in orderIds) {
        batch.update(
          'orders',
          {'synced': 1},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<Order?> getOrderById(String id) async {
    final db = await instance.database;
    final maps = await db.query(
      'orders',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return Order.fromMap(maps.first);
  }

  Future<void> markOrderStatus(String orderId, String status) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'status': status, 'synced': 0},
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }

  Future<void> markOrderCancelled(String orderId) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'status': OrderStatus.cancelled, 'synced': 0},
      where: "id = ? AND status IN ('pending', 'timeout')",
      whereArgs: [orderId],
    );
  }

  Future<void> markOrderTimeout(String orderId) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'status': OrderStatus.timeout, 'synced': 0},
      where: "id = ? AND status = 'pending'",
      whereArgs: [orderId],
    );
  }

  Future<bool> markOrderManualConfirmed({
    required String orderId,
    required int confirmedAtMs,
  }) async {
    final db = await instance.database;
    return await db.transaction((txn) async {
      final rows = await txn.update(
        'orders',
        {
          'status': OrderStatus.paidManual,
          'manual_confirmed_at_ms': confirmedAtMs,
          'synced': 0,
        },
        where: "id = ? AND status IN ('pending', 'timeout')",
        whereArgs: [orderId],
      );
      if (rows != 1) return false;
      final maps = await txn.query(
        'orders',
        where: 'id = ?',
        whereArgs: [orderId],
        limit: 1,
      );
      if (maps.isEmpty) return false;
      final order = Order.fromMap(maps.first);
      await _decrementStockInTxn(txn, order.items);
      return true;
    });
  }

  Future<bool> updateOrderAlipayMatch({
    required String orderId,
    required int checkoutTimeMs,
    required String matchedKey,
    required int matchedPostTimeMs,
    required String? matchedTitle,
    required String? matchedText,
    required int matchedParsedAmountFen,
  }) async {
    final db = await instance.database;
    return await db.transaction((txn) async {
      final replay = await txn.query(
        'orders',
        columns: ['id'],
        where:
            'alipay_notify_checked_amount = 1 AND alipay_matched_key = ? AND alipay_matched_post_time_ms = ?',
        whereArgs: [matchedKey, matchedPostTimeMs],
        limit: 1,
      );
      if (replay.isNotEmpty) return false;

      final rows = await txn.update(
        'orders',
        {
          'status': OrderStatus.paidAlipay,
          'synced': 0,
          'alipay_notify_checked_amount': 1,
          'alipay_checkout_time_ms': checkoutTimeMs,
          'alipay_matched_key': matchedKey,
          'alipay_matched_post_time_ms': matchedPostTimeMs,
          'alipay_matched_title': matchedTitle,
          'alipay_matched_text': matchedText,
          'alipay_matched_parsed_amount_fen': matchedParsedAmountFen,
        },
        where: "id = ? AND status IN ('pending', 'timeout')",
        whereArgs: [orderId],
      );
      if (rows != 1) return false;

      final maps = await txn.query(
        'orders',
        where: 'id = ?',
        whereArgs: [orderId],
        limit: 1,
      );
      if (maps.isEmpty) return false;
      final order = Order.fromMap(maps.first);
      await _decrementStockInTxn(txn, order.items);
      return true;
    });
  }

  Future<bool> isAlipayNotificationKeyAlreadyUsed(
    String key, {
    int? postTimeMs,
  }) async {
    final db = await instance.database;
    final result = await db.query(
      'orders',
      columns: ['id'],
      where: postTimeMs != null
          ? 'alipay_notify_checked_amount = 1 AND alipay_matched_key = ? AND alipay_matched_post_time_ms = ?'
          : 'alipay_notify_checked_amount = 1 AND alipay_matched_key = ?',
      whereArgs: postTimeMs != null ? [key, postTimeMs] : [key],
      limit: 1,
    );
    return result.isNotEmpty;
  }

  Future<bool> updateOrderWechatMatch({
    required String orderId,
    required int checkoutTimeMs,
    required String matchedKey,
    required int matchedPostTimeMs,
    required String? matchedTitle,
    required String? matchedText,
    required int matchedParsedAmountFen,
  }) async {
    final db = await instance.database;
    return await db.transaction((txn) async {
      final replay = await txn.query(
        'orders',
        columns: ['id'],
        where:
            'wechat_notify_checked_amount = 1 AND wechat_matched_key = ? AND wechat_matched_post_time_ms = ?',
        whereArgs: [matchedKey, matchedPostTimeMs],
        limit: 1,
      );
      if (replay.isNotEmpty) return false;

      final rows = await txn.update(
        'orders',
        {
          'status': OrderStatus.paidWechat,
          'synced': 0,
          'wechat_notify_checked_amount': 1,
          'wechat_checkout_time_ms': checkoutTimeMs,
          'wechat_matched_key': matchedKey,
          'wechat_matched_post_time_ms': matchedPostTimeMs,
          'wechat_matched_title': matchedTitle,
          'wechat_matched_text': matchedText,
          'wechat_matched_parsed_amount_fen': matchedParsedAmountFen,
        },
        where: "id = ? AND status IN ('pending', 'timeout')",
        whereArgs: [orderId],
      );
      if (rows != 1) return false;

      final maps = await txn.query(
        'orders',
        where: 'id = ?',
        whereArgs: [orderId],
        limit: 1,
      );
      if (maps.isEmpty) return false;
      final order = Order.fromMap(maps.first);
      await _decrementStockInTxn(txn, order.items);
      return true;
    });
  }

  Future<bool> isWechatNotificationKeyAlreadyUsed(
    String key, {
    int? postTimeMs,
  }) async {
    final db = await instance.database;
    final result = await db.query(
      'orders',
      columns: ['id'],
      where: postTimeMs != null
          ? 'wechat_notify_checked_amount = 1 AND wechat_matched_key = ? AND wechat_matched_post_time_ms = ?'
          : 'wechat_notify_checked_amount = 1 AND wechat_matched_key = ?',
      whereArgs: postTimeMs != null ? [key, postTimeMs] : [key],
      limit: 1,
    );
    return result.isNotEmpty;
  }

  // Restore Logic: Integrity-checked, pre-snapshot, transactional products + app_meta restore
  Future<Map<String, String>> restoreProductsFromBackup(String backupPath) async {
    final db = await instance.database;
    final escapedPath = backupPath.replaceAll("'", "''");
    var attached = false;
    final restoredMeta = <String, String>{};

    // Create a pre-restore snapshot on disk when operating on a real file DB
    try {
      final dbFilePath = db.path;
      if (dbFilePath.isNotEmpty && dbFilePath != ':memory:') {
        final dbFile = File(dbFilePath);
        if (await dbFile.exists()) {
          final snapshotPath = join(
            dirname(dbFilePath),
            'kiosk_pre_restore_${DateTime.now().millisecondsSinceEpoch}.db',
          );
          await dbFile.copy(snapshotPath);
        }
      }
    } catch (_) {}

    try {
      await db.execute("ATTACH DATABASE '$escapedPath' AS backup_db");
      attached = true;

      final integrityRows = await db.rawQuery('PRAGMA backup_db.integrity_check');
      final integrityOk = integrityRows.isNotEmpty &&
          integrityRows.first.values.first?.toString().toLowerCase() == 'ok';
      if (!integrityOk) {
        throw Exception('Backup database failed integrity_check');
      }

      final tables = await db.rawQuery(
        "SELECT name FROM backup_db.sqlite_master WHERE type='table' AND name='products'",
      );
      if (tables.isEmpty) {
        throw Exception('Backup missing products table');
      }

      final localColsRows = await db.rawQuery('PRAGMA table_info(products)');
      final backupColsRows = await db.rawQuery('PRAGMA backup_db.table_info(products)');
      final localCols = localColsRows.map((r) => r['name'].toString()).toSet();
      final backupCols = backupColsRows.map((r) => r['name'].toString()).toSet();
      final commonCols = localCols.intersection(backupCols).toList();
      if (!commonCols.contains('barcode') ||
          !commonCols.contains('name') ||
          !commonCols.contains('price') ||
          !commonCols.contains('last_updated')) {
        throw Exception('Backup products table missing required columns');
      }

      final colList = commonCols.join(', ');
      final hasMetaTs = commonCols.contains('meta_updated_at');
      final hasStockTs = commonCols.contains('stock_updated_at');

      final metaTables = await db.rawQuery(
        "SELECT name FROM backup_db.sqlite_master WHERE type='table' AND name='app_meta'",
      );
      final hasMetaTable = metaTables.isNotEmpty;

      await db.transaction((txn) async {
        await txn.execute('DELETE FROM products');
        await txn.execute(
          "INSERT INTO products ($colList) SELECT $colList FROM backup_db.products WHERE TRIM(barcode) <> ''",
        );
        if (!hasMetaTs || !hasStockTs) {
          await txn.execute(
            'UPDATE products SET meta_updated_at = last_updated, stock_updated_at = last_updated',
          );
        }

        if (hasMetaTable) {
          await txn.execute('DELETE FROM app_meta');
          final rows = await txn.rawQuery('SELECT key, value FROM backup_db.app_meta');
          final batch = txn.batch();
          for (final row in rows) {
            final k = row['key']?.toString();
            final v = row['value']?.toString();
            if (k == null || k.isEmpty || v == null) continue;
            restoredMeta[k] = v;
            batch.insert(
              'app_meta',
              {'key': k, 'value': v},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          await batch.commit(noResult: true);
        }
      });

      return restoredMeta;
    } finally {
      if (attached) {
        try {
          await db.execute('DETACH DATABASE backup_db');
        } catch (_) {}
      }
    }
  }
}
