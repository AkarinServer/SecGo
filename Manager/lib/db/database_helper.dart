import 'package:flutter/foundation.dart';
import 'package:manager/models/kiosk.dart';
import 'package:manager/models/order.dart';
import 'package:manager/models/product.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseHelper {
  static final DatabaseHelper _instance = DatabaseHelper._init();
  static DatabaseHelper? _mockInstance;

  static DatabaseHelper get instance => _mockInstance ?? _instance;

  @visibleForTesting
  static set mockInstance(DatabaseHelper? mock) => _mockInstance = mock;

  DatabaseHelper._init();
  @visibleForTesting
  DatabaseHelper.testing();

  static Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('manager.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(
      path,
      version: 7,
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
        pinyin TEXT,
        initials TEXT,
        cost_price REAL,
        stock INTEGER,
        deleted INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await _createKiosksTable(db);
    await _createOrdersCacheTable(db);
  }

  Future<void> _createKiosksTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS kiosks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        ip TEXT NOT NULL,
        port INTEGER NOT NULL,
        pin TEXT NOT NULL,
        name TEXT,
        last_synced INTEGER,
        device_id TEXT
      )
    ''');
  }

  Future<void> _createOrdersCacheTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS orders_cache (
        id TEXT NOT NULL,
        kiosk_key TEXT NOT NULL,
        items TEXT NOT NULL,
        total_amount REAL NOT NULL,
        timestamp INTEGER NOT NULL,
        synced INTEGER NOT NULL DEFAULT 1,
        status TEXT NOT NULL DEFAULT 'pending',
        manual_confirmed_at_ms INTEGER,
        alipay_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
        wechat_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (kiosk_key, id)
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
      await _createKiosksTable(db);
    }
    if (oldVersion < 4) {
      await db.execute('ALTER TABLE kiosks ADD COLUMN device_id TEXT');
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE products ADD COLUMN pinyin TEXT');
      await db.execute('ALTER TABLE products ADD COLUMN initials TEXT');
    }
    if (oldVersion < 6) {
      await db.execute('ALTER TABLE products ADD COLUMN cost_price REAL');
      await db.execute('ALTER TABLE products ADD COLUMN stock INTEGER');
      await db.execute('ALTER TABLE products ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0');
      await _createOrdersCacheTable(db);
    }
    if (oldVersion < 7) {
      await db.execute(
        'ALTER TABLE products ADD COLUMN meta_updated_at INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE products ADD COLUMN stock_updated_at INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE products SET meta_updated_at = last_updated, stock_updated_at = last_updated',
      );
      // Migrate orders_cache to composite PRIMARY KEY (kiosk_key, id)
      await db.execute('''
        CREATE TABLE IF NOT EXISTS orders_cache_v7 (
          id TEXT NOT NULL,
          kiosk_key TEXT NOT NULL,
          items TEXT NOT NULL,
          total_amount REAL NOT NULL,
          timestamp INTEGER NOT NULL,
          synced INTEGER NOT NULL DEFAULT 1,
          status TEXT NOT NULL DEFAULT 'pending',
          manual_confirmed_at_ms INTEGER,
          alipay_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
          wechat_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (kiosk_key, id)
        )
      ''');
      await db.execute('''
        INSERT OR REPLACE INTO orders_cache_v7 (
          id, kiosk_key, items, total_amount, timestamp, synced, status,
          manual_confirmed_at_ms, alipay_notify_checked_amount, wechat_notify_checked_amount
        )
        SELECT
          id, kiosk_key, items, total_amount, timestamp, synced, status,
          manual_confirmed_at_ms, alipay_notify_checked_amount, wechat_notify_checked_amount
        FROM orders_cache
      ''');
      await db.execute('DROP TABLE orders_cache');
      await db.execute('ALTER TABLE orders_cache_v7 RENAME TO orders_cache');
    }
  }

  // Product Methods
  Future<void> upsertProduct(Product product) async {
    final db = await instance.database;
    await db.insert(
      'products',
      product.toJson(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertProductsBatch(List<Product> products) async {
    if (products.isEmpty) return;
    final db = await instance.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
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
      orderBy: 'last_updated DESC',
    );
    return maps.map((json) => Product.fromJson(json)).toList();
  }

  Future<List<String>> getDistinctCategories() async {
    final db = await instance.database;
    final rows = await db.rawQuery(
      "SELECT DISTINCT TRIM(type) AS t FROM products WHERE deleted = 0 AND type IS NOT NULL AND TRIM(type) != '' ORDER BY t ASC",
    );
    return rows.map((r) => r['t'].toString()).toList();
  }

  Future<int> softDeleteProduct(String barcode) async {
    final db = await instance.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    return await db.update(
      'products',
      {
        'deleted': 1,
        'meta_updated_at': now,
        'last_updated': now,
      },
      where: 'barcode = ?',
      whereArgs: [barcode],
    );
  }

  Future<int> deleteProduct(String barcode) async {
    return softDeleteProduct(barcode);
  }

  Future<String> getNextNoBarcodeId() async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    var candidate = 'NB-$ts';
    var suffix = 1;
    while (await getProduct(candidate, includeDeleted: true) != null) {
      candidate = 'NB-${ts}_$suffix';
      suffix++;
    }
    return candidate;
  }

  // Orders Cache Methods (Offline analytics & history)
  Future<void> cacheOrdersForKiosk(String kioskKey, List<Order> orders) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final order in orders) {
        batch.insert(
          'orders_cache',
          order.toDbMap(kioskKey),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<Order>> getCachedOrders({String? kioskKey}) async {
    final db = await instance.database;
    final rows = await db.query(
      'orders_cache',
      where: kioskKey != null ? 'kiosk_key = ?' : null,
      whereArgs: kioskKey != null ? [kioskKey] : null,
      orderBy: 'timestamp DESC',
    );
    return rows.map((r) => Order.fromJson(r)).toList();
  }

  // Kiosk Methods
  Future<int> insertKiosk(Kiosk kiosk) async {
    final db = await instance.database;
    final hasDeviceId = kiosk.deviceId != null && kiosk.deviceId!.isNotEmpty;
    final existing = await db.query(
      'kiosks',
      where: hasDeviceId ? 'device_id = ?' : 'ip = ?',
      whereArgs: [hasDeviceId ? kiosk.deviceId : kiosk.ip],
    );

    if (existing.isNotEmpty) {
      final updateMap = kiosk.toMap()..remove('id');
      return await db.update(
        'kiosks',
        updateMap,
        where: hasDeviceId ? 'device_id = ?' : 'ip = ?',
        whereArgs: [hasDeviceId ? kiosk.deviceId : kiosk.ip],
      );
    } else {
      return await db.insert('kiosks', kiosk.toMap());
    }
  }

  Future<int> updateKiosk(Kiosk kiosk) async {
    final db = await instance.database;
    if (kiosk.id == null) {
      return await insertKiosk(kiosk);
    }
    return await db.update(
      'kiosks',
      kiosk.toMap(),
      where: 'id = ?',
      whereArgs: [kiosk.id],
    );
  }

  Future<List<Kiosk>> getAllKiosks() async {
    final db = await instance.database;
    final maps = await db.query('kiosks', orderBy: 'last_synced DESC');
    return maps.map((map) => Kiosk.fromMap(map)).toList();
  }

  Future<int> deleteKiosk(int id) async {
    final db = await instance.database;
    return await db.delete('kiosks', where: 'id = ?', whereArgs: [id]);
  }
}
