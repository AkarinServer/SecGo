import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';

class PaymentMismatchEvent {
  final int expectedFen;
  final int parsedFen;
  final String providerPackage;
  final String combinedText;

  const PaymentMismatchEvent({
    required this.expectedFen,
    required this.parsedFen,
    required this.providerPackage,
    this.combinedText = '',
  });

  double get expectedYuan => expectedFen / 100.0;
  double get parsedYuan => parsedFen / 100.0;
  double get diffYuan => (parsedFen - expectedFen) / 100.0;
}

class PaymentNotificationWatchResult {
  final bool matched;
  final bool timedOut;
  final bool amountMismatched;
  final String? mismatchText;

  const PaymentNotificationWatchResult._({
    required this.matched,
    required this.timedOut,
    required this.amountMismatched,
    this.mismatchText,
  });

  const PaymentNotificationWatchResult.matched()
      : this._(matched: true, timedOut: false, amountMismatched: false);

  const PaymentNotificationWatchResult.timedOut()
      : this._(matched: false, timedOut: true, amountMismatched: false);

  const PaymentNotificationWatchResult.amountMismatched(String text)
      : this._(
          matched: false,
          timedOut: false,
          amountMismatched: true,
          mismatchText: text,
        );
}

class PaymentNotificationWatchService {
  static const String alipayPackage = 'com.eg.android.AlipayGphone';
  static const String wechatPackage = 'com.tencent.mm';

  PaymentNotificationWatchService({
    AndroidNotificationListenerService? androidNotificationListenerService,
    DatabaseHelper? databaseHelper,
  })  : _notificationListenerService =
            androidNotificationListenerService ?? AndroidNotificationListenerService(),
        _db = databaseHelper ?? DatabaseHelper.instance;

  final AndroidNotificationListenerService _notificationListenerService;
  final DatabaseHelper _db;

  StreamSubscription<Map<String, dynamic>>? _sub;
  Timer? _timeoutTimer;
  Timer? _pollTimer;
  bool _active = false;
  final Map<String, int> _seenMaxPostTimeByKey = {};
  final Set<String> _loggedParseFailureKeys = {};

  Future<void> stop() async {
    _active = false;
    await _sub?.cancel();
    _sub = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _seenMaxPostTimeByKey.clear();
    _loggedParseFailureKeys.clear();
  }

  Future<Set<String>> buildBaselineKeys() async {
    final keys = <String>{};
    final alipaySnapshot = await _notificationListenerService.getActiveAlipayNotificationsSnapshot();
    final wechatSnapshot = await _notificationListenerService.getActiveWechatNotificationsSnapshot();
    for (final n in alipaySnapshot) {
      final key = n['key'];
      final postTime = n['postTime'];
      if (key is String && key.isNotEmpty) {
        keys.add(
          postTime is int
              ? buildNotificationFingerprint(alipayPackage, key, postTime)
              : buildProviderKey(alipayPackage, key),
        );
      }
    }
    for (final n in wechatSnapshot) {
      final key = n['key'];
      final postTime = n['postTime'];
      if (key is String && key.isNotEmpty) {
        keys.add(
          postTime is int
              ? buildNotificationFingerprint(wechatPackage, key, postTime)
              : buildProviderKey(wechatPackage, key),
        );
      }
    }
    return keys;
  }

  Future<void> start({
    required String orderId,
    required double orderAmount,
    required int checkoutTimeMs,
    required Set<String> baselineKeys,
    required void Function() onMatched,
    required void Function(String message) onMismatch,
    void Function(PaymentMismatchEvent event)? onMismatchDetail,
    required void Function() onTimeout,
    Duration timeoutDuration = const Duration(minutes: 5),
  }) async {
    await stop();
    _active = true;

    final expectedFen = _amountToFen(orderAmount);
    debugPrint(
      'PaymentWatch start orderId=$orderId expectedFen=$expectedFen checkoutTimeMs=$checkoutTimeMs baselineKeys=${baselineKeys.length}',
    );
    _timeoutTimer = Timer(timeoutDuration, () async {
      if (!_active) return;
      await stop();
      debugPrint('PaymentWatch timeout orderId=$orderId');
      onTimeout();
    });

    _sub = _notificationListenerService.events().listen((event) async {
      if (!_active) return;

      final type = event['type'];
      if (type != 'posted') return;

      final payload = event['notification'];
      if (payload is! Map) return;

      await _evaluateNotification(
        notification: Map<String, dynamic>.from(payload),
        expectedFen: expectedFen,
        orderId: orderId,
        checkoutTimeMs: checkoutTimeMs,
        baselineKeys: baselineKeys,
        onMatched: onMatched,
        onMismatch: onMismatch,
        onMismatchDetail: onMismatchDetail,
      );
    });

    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!_active) return;
      final alipaySnapshot =
          await _notificationListenerService.getActiveAlipayNotificationsSnapshot();
      for (final n in alipaySnapshot) {
        if (!_active) return;
        await _evaluateNotification(
          notification: n,
          expectedFen: expectedFen,
          orderId: orderId,
          checkoutTimeMs: checkoutTimeMs,
          baselineKeys: baselineKeys,
          onMatched: onMatched,
          onMismatch: onMismatch,
          onMismatchDetail: onMismatchDetail,
        );
      }
      final wechatSnapshot =
          await _notificationListenerService.getActiveWechatNotificationsSnapshot();
      for (final n in wechatSnapshot) {
        if (!_active) return;
        await _evaluateNotification(
          notification: n,
          expectedFen: expectedFen,
          orderId: orderId,
          checkoutTimeMs: checkoutTimeMs,
          baselineKeys: baselineKeys,
          onMatched: onMatched,
          onMismatch: onMismatch,
          onMismatchDetail: onMismatchDetail,
        );
      }
    });
  }

  Future<void> _evaluateNotification({
    required Map<String, dynamic> notification,
    required int expectedFen,
    required String orderId,
    required int checkoutTimeMs,
    required Set<String> baselineKeys,
    required void Function() onMatched,
    required void Function(String message) onMismatch,
    void Function(PaymentMismatchEvent event)? onMismatchDetail,
  }) async {
    if (!_active) return;
    final packageName = notification['package'];
    if (packageName != alipayPackage && packageName != wechatPackage) return;
    final providerPackage = packageName as String;

    final key = notification['key'];
    if (key is! String || key.isEmpty) return;
    final providerKey = buildProviderKey(providerPackage, key);

    final postTime = notification['postTime'];
    if (postTime is! int) return;
    if (postTime <= checkoutTimeMs) return;

    final fingerprint = buildNotificationFingerprint(providerPackage, key, postTime);
    if (baselineKeys.contains(fingerprint)) return;

    final category = _toStrOrNull(notification['category'])?.toLowerCase();
    if (category != null && _disallowedCategories.contains(category)) return;

    final seenPostTime = _seenMaxPostTimeByKey[providerKey];
    if (seenPostTime != null && postTime <= seenPostTime) return;
    _seenMaxPostTimeByKey[providerKey] = postTime;

    final title = _toStrOrNull(notification['title']);
    final text = _toStrOrNull(notification['text']);
    final bigText = _toStrOrNull(notification['bigText']);
    final combined = [title, text, bigText].whereType<String>().join(' ');
    final parsedFen = providerPackage == alipayPackage
        ? parseAlipaySuccessAmountFen(combined)
        : parseWeChatSuccessAmountFen(combined);
    if (parsedFen == null) {
      if (_loggedParseFailureKeys.add(fingerprint)) {
        debugPrint(
          'PaymentWatch parseFailed orderId=$orderId provider=$providerPackage key=$key postTime=$postTime combined=$combined',
        );
      }
      return;
    }

    if (parsedFen != expectedFen) {
      debugPrint(
        'PaymentWatch mismatch orderId=$orderId provider=$providerPackage key=$key postTime=$postTime expectedFen=$expectedFen parsedFen=$parsedFen text=${text ?? bigText ?? ""}',
      );
      onMismatch('mismatch: expectedFen=$expectedFen parsedFen=$parsedFen');
      onMismatchDetail?.call(
        PaymentMismatchEvent(
          expectedFen: expectedFen,
          parsedFen: parsedFen,
          providerPackage: providerPackage,
          combinedText: combined,
        ),
      );
      return;
    }

    final used = providerPackage == alipayPackage
        ? await _db.isAlipayNotificationKeyAlreadyUsed(key, postTimeMs: postTime)
        : await _db.isWechatNotificationKeyAlreadyUsed(key, postTimeMs: postTime);
    if (used) return;

    debugPrint(
      'PaymentWatch matched orderId=$orderId provider=$providerPackage key=$key postTime=$postTime fen=$parsedFen',
    );
    final updated = providerPackage == alipayPackage
        ? await _db.updateOrderAlipayMatch(
            orderId: orderId,
            checkoutTimeMs: checkoutTimeMs,
            matchedKey: key,
            matchedPostTimeMs: postTime,
            matchedTitle: title,
            matchedText: text ?? bigText,
            matchedParsedAmountFen: parsedFen,
          )
        : await _db.updateOrderWechatMatch(
            orderId: orderId,
            checkoutTimeMs: checkoutTimeMs,
            matchedKey: key,
            matchedPostTimeMs: postTime,
            matchedTitle: title,
            matchedText: text ?? bigText,
            matchedParsedAmountFen: parsedFen,
          );

    if (!updated) {
      debugPrint(
        'PaymentWatch ignored match because order update affected 0 rows orderId=$orderId key=$key',
      );
      return;
    }

    await stop();
    onMatched();
  }

  static const Set<String> _disallowedCategories = {
    'call',
    'alarm',
    'transport',
    'progress',
    'system',
    'email',
    'social',
  };

  static const List<String> _negativeKeywords = [
    '未成功',
    '失败',
    '退款',
    '已退',
    '退回',
    '撤销',
    '取消',
    '未到账',
    '待付款',
    '付款给',
    '支付给',
  ];

  static bool _containsNegativeKeyword(String s) {
    for (final kw in _negativeKeywords) {
      if (s.contains(kw)) return true;
    }
    return false;
  }

  static String buildProviderKey(String packageName, String key) {
    return '$packageName|$key';
  }

  static String buildNotificationFingerprint(
    String packageName,
    String key,
    int postTimeMs,
  ) {
    return '$packageName|$key|$postTimeMs';
  }

  static String? _toStrOrNull(Object? v) {
    if (v == null) return null;
    if (v is String) return v;
    return v.toString();
  }

  static int _amountToFen(double amount) {
    final s = amount.toStringAsFixed(2);
    return _decimalStringToFen(s);
  }

  static int _decimalStringToFen(String s) {
    final cleaned = s.trim().replaceAll(',', '');
    final parts = cleaned.split('.');
    final intPart = parts.isEmpty ? '0' : parts[0].isEmpty ? '0' : parts[0];
    final frac = parts.length > 1 ? parts[1] : '';
    final frac2 = '${frac}00'.substring(0, 2);
    final fenStr = '$intPart$frac2';
    return int.parse(fenStr);
  }

  static int? parseAlipaySuccessAmountFen(String s) {
    if (_containsNegativeKeyword(s)) return null;
    final m = RegExp(
      r'成功收款\s*[¥￥]?\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?(?![0-9.])\s*元',
    ).firstMatch(s);
    if (m == null) return null;
    final intPart = (m.group(1) ?? '').replaceAll(',', '');
    if (intPart.isEmpty) return null;
    final frac = m.group(2) ?? '';
    final frac2 = '${frac}00'.substring(0, 2);
    return int.parse('$intPart$frac2');
  }

  static int? parseWeChatSuccessAmountFen(String s) {
    if (_containsNegativeKeyword(s)) return null;
    final patterns = <RegExp>[
      RegExp(
        r'收款\s*到账\s*[¥￥]\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?(?![0-9.])',
      ),
      RegExp(
        r'收款\s*到账\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?(?![0-9.])\s*元',
      ),
      RegExp(
        r'微信支付\s*收款\s*(?:到账)?\s*[¥￥]?\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?(?![0-9.])\s*元',
      ),
    ];
    for (final p in patterns) {
      final m = p.firstMatch(s);
      if (m == null) continue;
      final intPart = (m.group(1) ?? '').replaceAll(',', '');
      if (intPart.isEmpty) continue;
      final frac = m.group(2) ?? '';
      final frac2 = '${frac}00'.substring(0, 2);
      return int.parse('$intPart$frac2');
    }
    return null;
  }
}
