import 'package:kiosk/models/order.dart';
import 'package:kiosk/models/product.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;

  DatabaseHelper._init();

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
      version: 5,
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
  }

  Future<void> upsertProduct(Product product) async {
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
      final batch = txn.batch();
      if (replace) {
        batch.delete('products');
      }
      for (final product in products) {
        batch.insert(
          'products',
          product.toJson(),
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

  Future<void> decrementStockForOrderItems(List<OrderItem> items) async {
    if (items.isEmpty) return;
    final db = await instance.database;
    await db.transaction((txn) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final item in items) {
        if (item.quantity <= 0) continue;
        await txn.rawUpdate(
          '''
          UPDATE products
          SET stock = CASE WHEN stock - ? < 0 THEN 0 ELSE stock - ? END,
              last_updated = ?
          WHERE barcode = ? AND stock IS NOT NULL AND deleted = 0
          ''',
          [item.quantity, item.quantity, now, item.barcode],
        );
      }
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
      {'status': status},
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }

  Future<void> markOrderCancelled(String orderId) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'status': OrderStatus.cancelled},
      where: "id = ? AND status IN ('pending', 'timeout')",
      whereArgs: [orderId],
    );
  }

  Future<void> markOrderTimeout(String orderId) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'status': OrderStatus.timeout},
      where: "id = ? AND status = 'pending'",
      whereArgs: [orderId],
    );
  }

  Future<void> markOrderManualConfirmed({
    required String orderId,
    required int confirmedAtMs,
  }) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {
        'status': OrderStatus.paidManual,
        'manual_confirmed_at_ms': confirmedAtMs,
      },
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }

  Future<void> updateOrderAlipayMatch({
    required String orderId,
    required int checkoutTimeMs,
    required String matchedKey,
    required int matchedPostTimeMs,
    required String? matchedTitle,
    required String? matchedText,
    required int matchedParsedAmountFen,
  }) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {
        'status': OrderStatus.paidAlipay,
        'alipay_notify_checked_amount': 1,
        'alipay_checkout_time_ms': checkoutTimeMs,
        'alipay_matched_key': matchedKey,
        'alipay_matched_post_time_ms': matchedPostTimeMs,
        'alipay_matched_title': matchedTitle,
        'alipay_matched_text': matchedText,
        'alipay_matched_parsed_amount_fen': matchedParsedAmountFen,
      },
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }

  Future<bool> isAlipayNotificationKeyAlreadyUsed(String key) async {
    final db = await instance.database;
    final result = await db.query(
      'orders',
      columns: ['id'],
      where: 'alipay_notify_checked_amount = 1 AND alipay_matched_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return result.isNotEmpty;
  }

  Future<void> updateOrderWechatMatch({
    required String orderId,
    required int checkoutTimeMs,
    required String matchedKey,
    required int matchedPostTimeMs,
    required String? matchedTitle,
    required String? matchedText,
    required int matchedParsedAmountFen,
  }) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {
        'status': OrderStatus.paidWechat,
        'wechat_notify_checked_amount': 1,
        'wechat_checkout_time_ms': checkoutTimeMs,
        'wechat_matched_key': matchedKey,
        'wechat_matched_post_time_ms': matchedPostTimeMs,
        'wechat_matched_title': matchedTitle,
        'wechat_matched_text': matchedText,
        'wechat_matched_parsed_amount_fen': matchedParsedAmountFen,
      },
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }

  Future<bool> isWechatNotificationKeyAlreadyUsed(String key) async {
    final db = await instance.database;
    final result = await db.query(
      'orders',
      columns: ['id'],
      where: 'wechat_notify_checked_amount = 1 AND wechat_matched_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return result.isNotEmpty;
  }

  // Restore Logic: Transactional, column-safe products restore + optional app_meta (QRs & store config)
  Future<Map<String, String>> restoreProductsFromBackup(String backupPath) async {
    final db = await instance.database;
    final escapedPath = backupPath.replaceAll("'", "''");
    var attached = false;
    final restoredMeta = <String, String>{};

    try {
      await db.execute("ATTACH DATABASE '$escapedPath' AS backup_db");
      attached = true;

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
          !commonCols.contains('price')) {
        throw Exception('Backup products table missing required columns');
      }

      final colList = commonCols.join(', ');

      final metaTables = await db.rawQuery(
        "SELECT name FROM backup_db.sqlite_master WHERE type='table' AND name='app_meta'",
      );
      final hasMetaTable = metaTables.isNotEmpty;

      await db.transaction((txn) async {
        await txn.execute('DELETE FROM products');
        await txn.execute('INSERT INTO products ($colList) SELECT $colList FROM backup_db.products');

        if (hasMetaTable) {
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
