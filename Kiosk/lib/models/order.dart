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
  final List<OrderItem> items;
  final double totalAmount;
  final int timestamp;
  final bool synced;
  final String status;
  final int? manualConfirmedAtMs;
  final int? alipayCheckoutTimeMs;
  final bool alipayNotifyCheckedAmount;
  final String? alipayMatchedKey;
  final int? alipayMatchedPostTimeMs;
  final String? alipayMatchedTitle;
  final String? alipayMatchedText;
  final int? alipayMatchedParsedAmountFen;
  final int? wechatCheckoutTimeMs;
  final bool wechatNotifyCheckedAmount;
  final String? wechatMatchedKey;
  final int? wechatMatchedPostTimeMs;
  final String? wechatMatchedTitle;
  final String? wechatMatchedText;
  final int? wechatMatchedParsedAmountFen;

  Order({
    required this.id,
    required this.items,
    required this.totalAmount,
    required this.timestamp,
    this.synced = false,
    String? status,
    this.manualConfirmedAtMs,
    this.alipayCheckoutTimeMs,
    this.alipayNotifyCheckedAmount = false,
    this.alipayMatchedKey,
    this.alipayMatchedPostTimeMs,
    this.alipayMatchedTitle,
    this.alipayMatchedText,
    this.alipayMatchedParsedAmountFen,
    this.wechatCheckoutTimeMs,
    this.wechatNotifyCheckedAmount = false,
    this.wechatMatchedKey,
    this.wechatMatchedPostTimeMs,
    this.wechatMatchedTitle,
    this.wechatMatchedText,
    this.wechatMatchedParsedAmountFen,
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

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'items': jsonEncode(items.map((i) => i.toJson()).toList()),
      'total_amount': totalAmount,
      'timestamp': timestamp,
      'synced': synced ? 1 : 0,
      'status': status,
      'manual_confirmed_at_ms': manualConfirmedAtMs,
      'alipay_checkout_time_ms': alipayCheckoutTimeMs,
      'alipay_notify_checked_amount': alipayNotifyCheckedAmount ? 1 : 0,
      'alipay_matched_key': alipayMatchedKey,
      'alipay_matched_post_time_ms': alipayMatchedPostTimeMs,
      'alipay_matched_title': alipayMatchedTitle,
      'alipay_matched_text': alipayMatchedText,
      'alipay_matched_parsed_amount_fen': alipayMatchedParsedAmountFen,
      'wechat_checkout_time_ms': wechatCheckoutTimeMs,
      'wechat_notify_checked_amount': wechatNotifyCheckedAmount ? 1 : 0,
      'wechat_matched_key': wechatMatchedKey,
      'wechat_matched_post_time_ms': wechatMatchedPostTimeMs,
      'wechat_matched_title': wechatMatchedTitle,
      'wechat_matched_text': wechatMatchedText,
      'wechat_matched_parsed_amount_fen': wechatMatchedParsedAmountFen,
    };
  }

  factory Order.fromMap(Map<String, dynamic> map) {
    final alipayPaid = (map['alipay_notify_checked_amount'] ?? 0) == 1;
    final wechatPaid = (map['wechat_notify_checked_amount'] ?? 0) == 1;
    final manualConfirmedAtMs = (map['manual_confirmed_at_ms'] as num?)?.toInt();
    return Order(
      id: map['id']?.toString() ?? '',
      items: (jsonDecode(map['items'] as String) as List)
          .map((i) => OrderItem.fromJson(Map<String, dynamic>.from(i as Map)))
          .toList(),
      totalAmount: (map['total_amount'] as num).toDouble(),
      timestamp: (map['timestamp'] as num).toInt(),
      synced: (map['synced'] as num?)?.toInt() == 1,
      status: map['status']?.toString(),
      manualConfirmedAtMs: manualConfirmedAtMs,
      alipayCheckoutTimeMs: (map['alipay_checkout_time_ms'] as num?)?.toInt(),
      alipayNotifyCheckedAmount: alipayPaid,
      alipayMatchedKey: map['alipay_matched_key']?.toString(),
      alipayMatchedPostTimeMs: (map['alipay_matched_post_time_ms'] as num?)?.toInt(),
      alipayMatchedTitle: map['alipay_matched_title']?.toString(),
      alipayMatchedText: map['alipay_matched_text']?.toString(),
      alipayMatchedParsedAmountFen: (map['alipay_matched_parsed_amount_fen'] as num?)?.toInt(),
      wechatCheckoutTimeMs: (map['wechat_checkout_time_ms'] as num?)?.toInt(),
      wechatNotifyCheckedAmount: wechatPaid,
      wechatMatchedKey: map['wechat_matched_key']?.toString(),
      wechatMatchedPostTimeMs: (map['wechat_matched_post_time_ms'] as num?)?.toInt(),
      wechatMatchedTitle: map['wechat_matched_title']?.toString(),
      wechatMatchedText: map['wechat_matched_text']?.toString(),
      wechatMatchedParsedAmountFen: (map['wechat_matched_parsed_amount_fen'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'items': items.map((i) => i.toJson()).toList(),
      'total_amount': totalAmount,
      'timestamp': timestamp,
      'synced': synced,
      'status': status,
      'manual_confirmed_at_ms': manualConfirmedAtMs,
      'alipay_checkout_time_ms': alipayCheckoutTimeMs,
      'alipay_notify_checked_amount': alipayNotifyCheckedAmount,
      'alipay_matched_key': alipayMatchedKey,
      'alipay_matched_post_time_ms': alipayMatchedPostTimeMs,
      'alipay_matched_title': alipayMatchedTitle,
      'alipay_matched_text': alipayMatchedText,
      'alipay_matched_parsed_amount_fen': alipayMatchedParsedAmountFen,
      'wechat_checkout_time_ms': wechatCheckoutTimeMs,
      'wechat_notify_checked_amount': wechatNotifyCheckedAmount,
      'wechat_matched_key': wechatMatchedKey,
      'wechat_matched_post_time_ms': wechatMatchedPostTimeMs,
      'wechat_matched_title': wechatMatchedTitle,
      'wechat_matched_text': wechatMatchedText,
      'wechat_matched_parsed_amount_fen': wechatMatchedParsedAmountFen,
    };
  }
}
