import 'dart:convert';

class OrderStatus {
  static const String pending = 'pending';
  static const String paidAlipay = 'paid_alipay';
  static const String paidWechat = 'paid_wechat';
  static const String paidManual = 'paid_manual';
  static const String cancelled = 'cancelled';
  static const String timeout = 'timeout';

  static bool isPaid(String status) {
    return status == paidAlipay || status == paidWechat || status == paidManual;
  }
}

class OrderItem {
  final String barcode;
  final String name;
  final double price;
  final int quantity;
  final double? costPrice;

  OrderItem({
    required this.barcode,
    required this.name,
    required this.price,
    required this.quantity,
    this.costPrice,
  });

  Map<String, dynamic> toJson() {
    return {
      'barcode': barcode,
      'name': name,
      'price': price,
      'quantity': quantity,
      if (costPrice != null) 'cost_price': costPrice,
    };
  }

  factory OrderItem.fromJson(Map<String, dynamic> json) {
    final rawCost = json['cost_price'];
    return OrderItem(
      barcode: json['barcode']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      price: (json['price'] as num).toDouble(),
      quantity: (json['quantity'] as num).toInt(),
      costPrice: rawCost is num ? rawCost.toDouble() : double.tryParse(rawCost?.toString() ?? ''),
    );
  }
}

class Order {
  final String id;
  final String? deviceId;
  final List<OrderItem> items;
  final double totalAmount;
  final int timestamp;
  final bool synced;
  final String status;
  final int? manualConfirmedAtMs;
  final bool alipayNotifyCheckedAmount;
  final bool wechatNotifyCheckedAmount;

  Order({
    required this.id,
    this.deviceId,
    required this.items,
    required this.totalAmount,
    required this.timestamp,
    this.synced = false,
    String? status,
    this.manualConfirmedAtMs,
    this.alipayNotifyCheckedAmount = false,
    this.wechatNotifyCheckedAmount = false,
  }) : status = _resolveStatus(
          explicitStatus: status,
          alipayPaid: alipayNotifyCheckedAmount,
          wechatPaid: wechatNotifyCheckedAmount,
          manualConfirmedAtMs: manualConfirmedAtMs,
        );

  bool get isPaid => OrderStatus.isPaid(status);

  static String _resolveStatus({
    required String? explicitStatus,
    required bool alipayPaid,
    required bool wechatPaid,
    required int? manualConfirmedAtMs,
  }) {
    if (explicitStatus != null && explicitStatus.trim().isNotEmpty) {
      return explicitStatus.trim();
    }
    if (alipayPaid) return OrderStatus.paidAlipay;
    if (wechatPaid) return OrderStatus.paidWechat;
    if (manualConfirmedAtMs != null) return OrderStatus.paidManual;
    return OrderStatus.pending;
  }

  factory Order.fromJson(Map<String, dynamic> json) {
    bool asBool(Object? v) {
      if (v == null) return false;
      if (v is bool) return v;
      if (v is num) return v != 0;
      final s = v.toString().trim().toLowerCase();
      if (s == 'true') return true;
      final n = num.tryParse(s);
      if (n != null) return n != 0;
      return false;
    }

    final rawItems = json['items'];
    final itemsList = rawItems is String
        ? (jsonDecode(rawItems) as List)
        : (rawItems as List? ?? const []);

    final rawDevice = json['device_id'] ?? json['deviceId'] ?? json['kiosk_key'];
    final parsedDevice = rawDevice?.toString().trim();

    return Order(
      id: json['id']?.toString() ?? '',
      deviceId: (parsedDevice != null && parsedDevice.isNotEmpty) ? parsedDevice : null,
      items: itemsList
          .map((i) => OrderItem.fromJson(Map<String, dynamic>.from(i as Map)))
          .toList(),
      totalAmount: (json['total_amount'] as num).toDouble(),
      timestamp: (json['timestamp'] as num).toInt(),
      synced: json['synced'] == true || json['synced'] == 1,
      status: json['status']?.toString(),
      manualConfirmedAtMs: (json['manual_confirmed_at_ms'] as num?)?.toInt(),
      alipayNotifyCheckedAmount: asBool(json['alipay_notify_checked_amount']),
      wechatNotifyCheckedAmount: asBool(json['wechat_notify_checked_amount']),
    );
  }

  Map<String, dynamic> toDbMap(String kioskKey) {
    return {
      'id': id,
      'kiosk_key': kioskKey,
      'items': jsonEncode(items.map((i) => i.toJson()).toList()),
      'total_amount': totalAmount,
      'timestamp': timestamp,
      'synced': synced ? 1 : 0,
      'status': status,
      'manual_confirmed_at_ms': manualConfirmedAtMs,
      'alipay_notify_checked_amount': alipayNotifyCheckedAmount ? 1 : 0,
      'wechat_notify_checked_amount': wechatNotifyCheckedAmount ? 1 : 0,
    };
  }
}
