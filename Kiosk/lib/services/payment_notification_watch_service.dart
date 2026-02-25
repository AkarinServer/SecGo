import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';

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
  }) : _notificationListenerService =
           androidNotificationListenerService ??
           AndroidNotificationListenerService(),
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
    final alipaySnapshot = await _notificationListenerService
        .getActiveAlipayNotificationsSnapshot();
    final wechatSnapshot = await _notificationListenerService
        .getActiveWechatNotificationsSnapshot();
    for (final n in alipaySnapshot) {
      final key = n['key'];
      if (key is String && key.isNotEmpty) {
        keys.add(buildProviderKey(alipayPackage, key));
      }
    }
    for (final n in wechatSnapshot) {
      final key = n['key'];
      if (key is String && key.isNotEmpty) {
        keys.add(buildProviderKey(wechatPackage, key));
      }
    }
    return keys;
  }

  Future<void> start({
    required String orderId,
    required double orderAmount,
    required int checkoutTimeMs,
    required Set<String> baselineKeys,
    Map<String, double> providerDiscountFolds = const {},
    required void Function() onMatched,
    required void Function(String message) onMismatch,
    required void Function() onTimeout,
  }) async {
    await stop();
    _active = true;

    final expectedFen = _amountToFen(orderAmount);
    final expectedFenByPackage = <String, int>{
      alipayPackage: expectedFenForPackage(
        orderAmount: orderAmount,
        packageName: alipayPackage,
        providerDiscountFolds: providerDiscountFolds,
      ),
      wechatPackage: expectedFenForPackage(
        orderAmount: orderAmount,
        packageName: wechatPackage,
        providerDiscountFolds: providerDiscountFolds,
      ),
    };
    debugPrint(
      'PaymentWatch start orderId=$orderId expectedFen=$expectedFen expectedFenByPackage=$expectedFenByPackage checkoutTimeMs=$checkoutTimeMs baselineKeys=${baselineKeys.length}',
    );
    _timeoutTimer = Timer(const Duration(minutes: 5), () async {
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
        expectedFenByPackage: expectedFenByPackage,
        orderId: orderId,
        checkoutTimeMs: checkoutTimeMs,
        baselineKeys: baselineKeys,
        onMatched: onMatched,
        onMismatch: onMismatch,
      );
    });

    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!_active) return;
      final alipaySnapshot = await _notificationListenerService
          .getActiveAlipayNotificationsSnapshot();
      final wechatSnapshot = await _notificationListenerService
          .getActiveWechatNotificationsSnapshot();
      final latestAlipayPayment =
          await _notificationListenerService.getLatestAlipayPaymentNotification();
      final latestWechatPayment =
          await _notificationListenerService.getLatestWechatPaymentNotification();

      final polledNotifications = buildPolledNotifications(
        alipaySnapshot: alipaySnapshot,
        wechatSnapshot: wechatSnapshot,
        latestAlipayPayment: latestAlipayPayment,
        latestWechatPayment: latestWechatPayment,
      );

      for (final n in polledNotifications) {
        if (!_active) return;
        await _evaluateNotification(
          notification: n,
          expectedFen: expectedFen,
          expectedFenByPackage: expectedFenByPackage,
          orderId: orderId,
          checkoutTimeMs: checkoutTimeMs,
          baselineKeys: baselineKeys,
          onMatched: onMatched,
          onMismatch: onMismatch,
        );
      }
    });
  }

  static List<Map<String, dynamic>> buildPolledNotifications({
    required List<Map<String, dynamic>> alipaySnapshot,
    required List<Map<String, dynamic>> wechatSnapshot,
    required Map<String, dynamic>? latestAlipayPayment,
    required Map<String, dynamic>? latestWechatPayment,
  }) {
    final result = <Map<String, dynamic>>[];
    final dedupKeys = <String>{};

    void addNotification(Map<String, dynamic>? n) {
      if (n == null) return;
      final pkg = n['package'];
      final key = n['key'];
      final postTime = n['postTime'];
      final dedup = '$pkg|$key|$postTime';
      if (dedupKeys.add(dedup)) {
        result.add(n);
      }
    }

    for (final n in alipaySnapshot) {
      addNotification(n);
    }
    for (final n in wechatSnapshot) {
      addNotification(n);
    }
    addNotification(latestAlipayPayment);
    addNotification(latestWechatPayment);
    return result;
  }

  Future<void> _evaluateNotification({
    required Map<String, dynamic> notification,
    required int expectedFen,
    required Map<String, int> expectedFenByPackage,
    required String orderId,
    required int checkoutTimeMs,
    required Set<String> baselineKeys,
    required void Function() onMatched,
    required void Function(String message) onMismatch,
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
      if (_loggedParseFailureKeys.add(providerKey)) {
        debugPrint(
          'PaymentWatch parseFailed orderId=$orderId provider=$providerPackage key=$key postTime=$postTime combined=$combined',
        );
      }
      return;
    }

    final providerExpectedFen =
        expectedFenByPackage[providerPackage] ?? expectedFen;
    if (parsedFen != providerExpectedFen) {
      debugPrint(
        'PaymentWatch mismatch orderId=$orderId provider=$providerPackage key=$key postTime=$postTime expectedFen=$providerExpectedFen parsedFen=$parsedFen text=${text ?? bigText ?? ""}',
      );
      onMismatch(
        'mismatch: expectedFen=$providerExpectedFen parsedFen=$parsedFen',
      );
      return;
    }

    final used = providerPackage == alipayPackage
        ? await _db.isAlipayNotificationKeyAlreadyUsed(key)
        : await _db.isWechatNotificationKeyAlreadyUsed(key);
    if (used) return;

    debugPrint(
      'PaymentWatch matched orderId=$orderId provider=$providerPackage key=$key postTime=$postTime fen=$parsedFen',
    );
    if (providerPackage == alipayPackage) {
      await _db.updateOrderAlipayMatch(
        orderId: orderId,
        checkoutTimeMs: checkoutTimeMs,
        matchedKey: key,
        matchedPostTimeMs: postTime,
        matchedTitle: title,
        matchedText: text ?? bigText,
        matchedParsedAmountFen: parsedFen,
      );
    } else {
      await _db.updateOrderWechatMatch(
        orderId: orderId,
        checkoutTimeMs: checkoutTimeMs,
        matchedKey: key,
        matchedPostTimeMs: postTime,
        matchedTitle: title,
        matchedText: text ?? bigText,
        matchedParsedAmountFen: parsedFen,
      );
    }

    await stop();
    onMatched();
  }

  static String buildProviderKey(String packageName, String key) {
    return '$packageName|$key';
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

  static int expectedFenForPackage({
    required double orderAmount,
    required String packageName,
    required Map<String, double> providerDiscountFolds,
  }) {
    final orderFen = _amountToFen(orderAmount);
    final providerKey = _providerKeyForPackage(packageName);
    if (providerKey == null) return orderFen;
    final fold = providerDiscountFolds[providerKey];
    if (fold == null || !fold.isFinite || fold <= 0 || fold > 10) {
      return orderFen;
    }
    final basisPoints = (fold * 1000).round();
    return (orderFen * basisPoints) ~/ 10000;
  }

  static String? _providerKeyForPackage(String packageName) {
    if (packageName == alipayPackage) return 'alipay';
    if (packageName == wechatPackage) return 'wechat';
    return null;
  }

  static int _decimalStringToFen(String s) {
    final cleaned = s.trim().replaceAll(',', '');
    final parts = cleaned.split('.');
    final intPart = parts.isEmpty
        ? '0'
        : parts[0].isEmpty
        ? '0'
        : parts[0];
    final frac = parts.length > 1 ? parts[1] : '';
    final frac2 = '${frac}00'.substring(0, 2);
    final fenStr = '$intPart$frac2';
    return int.parse(fenStr);
  }

  static int? parseAlipaySuccessAmountFen(String s) {
    final m = RegExp(
      r'成功收款\s*[¥￥]?\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?\s*元',
    ).firstMatch(s);
    if (m == null) return null;
    final intPart = (m.group(1) ?? '').replaceAll(',', '');
    if (intPart.isEmpty) return null;
    final frac = m.group(2) ?? '';
    final frac2 = '${frac}00'.substring(0, 2);
    return int.parse('$intPart$frac2');
  }

  static int? parseWeChatSuccessAmountFen(String s) {
    final patterns = <RegExp>[
      RegExp(r'收款\s*到账\s*[¥￥]\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?'),
      RegExp(
        r'(?:微信支付)?\s*收款\s*(?:到账)?\s*[¥￥]?\s*([0-9][0-9,]*)(?:\.([0-9]{1,2}))?\s*(?:元)?',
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
