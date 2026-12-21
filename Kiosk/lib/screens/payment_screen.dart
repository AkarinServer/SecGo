import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/order.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/cloud_sync_service.dart';
import 'package:kiosk/services/kiosk_audio_service.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';

class PaymentScreen extends StatefulWidget {
  final double totalAmount;
  final String orderId;
  final int checkoutTimeMs;
  final List<String> baselineKeys;
  final bool autoConfirmEnabled;
  final List<OrderItem> items;
  final VoidCallback onPaymentConfirmed;

  const PaymentScreen({
    super.key,
    required this.totalAmount,
    required this.orderId,
    required this.checkoutTimeMs,
    required this.baselineKeys,
    required this.autoConfirmEnabled,
    this.items = const [],
    required this.onPaymentConfirmed,
  });

  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen> {
  static const int _watchSeconds = 300;
  static const int _successCountdownStart = 3;

  final SettingsService _settingsService = SettingsService();
  final DatabaseHelper _db = DatabaseHelper.instance;
  final PaymentNotificationWatchService _watchService =
      PaymentNotificationWatchService();
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();

  Map<String, Uint8List> _decodedQrs = {};
  List<OrderItem> _items = [];
  bool _isLoading = true;
  int _adminTapCount = 0;
  bool _autoConfirmListening = false;
  bool _confirmed = false;
  bool _showPaymentSuccess = false;
  bool _finishedCallbackFired = false;
  int _remainingSeconds = _watchSeconds;
  int _successSecondsLeft = _successCountdownStart;
  Timer? _countdownTimer;
  Timer? _successTimer;
  String? _mismatchBanner;

  @override
  void initState() {
    super.initState();
    ScreenSaverController.pause();
    _items = List<OrderItem>.from(widget.items);
    unawaited(_settingsService.setPendingPaymentOrderId(widget.orderId));
    _loadQrCode();
    if (_items.isEmpty) {
      unawaited(_loadOrderItemsFromDb());
    }
    unawaited(KioskAudioService.instance.announceCheckout(widget.totalAmount));
    _startAutoConfirm();
  }

  Future<void> _loadOrderItemsFromDb() async {
    try {
      final order = await _db.getOrderById(widget.orderId);
      if (order != null && mounted && _items.isEmpty) {
        setState(() => _items = order.items);
      }
    } catch (_) {}
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    setState(() => _remainingSeconds = _watchSeconds);
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _confirmed) {
        timer.cancel();
        return;
      }
      if (_remainingSeconds <= 1) {
        timer.cancel();
        setState(() => _remainingSeconds = 0);
      } else {
        setState(() => _remainingSeconds--);
      }
    });
  }

  void _finishNow() {
    if (_finishedCallbackFired) return;
    _finishedCallbackFired = true;
    _successTimer?.cancel();
    if (mounted) {
      widget.onPaymentConfirmed();
    }
  }

  Future<void> _confirmPayment({required bool manual}) async {
    if (_confirmed) return;
    _confirmed = true;
    _countdownTimer?.cancel();
    await _watchService.stop();

    if (manual) {
      var updated = false;
      try {
        updated = await _db.markOrderManualConfirmed(
          orderId: widget.orderId,
          confirmedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
      } catch (e) {
        debugPrint('Manual order confirmation failed: $e');
        updated = false;
      }
      if (!updated) {
        _confirmed = false;
        if (mounted) {
          setState(() {
            _mismatchBanner = '订单状态异常或已取消，核销未生效，请检查订单后重试';
          });
        }
        return;
      }
    }

    await _settingsService.setPendingPaymentOrderId(null);

    unawaited(CloudSyncService.instance.notifyOrderSettled(stockChanged: true));
    unawaited(KioskAudioService.instance.announcePaymentSuccess());

    if (mounted) {
      setState(() {
        _showPaymentSuccess = true;
        _successSecondsLeft = _successCountdownStart;
      });
    }

    _successTimer?.cancel();
    _successTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_successSecondsLeft <= 1) {
        timer.cancel();
        _finishNow();
      } else {
        setState(() => _successSecondsLeft--);
      }
    });
  }

  Future<void> _startAutoConfirm({bool resetCheckoutBaseline = false}) async {
    final enabled = await _notificationListenerService.isEnabled();
    if (!mounted) return;
    if (!enabled) {
      setState(() => _autoConfirmListening = false);
      return;
    }

    final effectiveCheckoutMs = resetCheckoutBaseline
        ? DateTime.now().millisecondsSinceEpoch
        : widget.checkoutTimeMs;
    final baseline = widget.baselineKeys.toSet();

    final alipaySnapshot =
        await _notificationListenerService.getActiveAlipayNotificationsSnapshot();
    for (final n in alipaySnapshot) {
      final key = n['key'];
      final postTime = n['postTime'];
      final packageName = n['package'];
      if (packageName is! String || packageName.isEmpty) continue;
      if (key is! String || key.isEmpty) continue;
      if (postTime is int && postTime <= effectiveCheckoutMs) {
        baseline.add(
          PaymentNotificationWatchService.buildNotificationFingerprint(
            packageName,
            key,
            postTime,
          ),
        );
      }
    }
    final wechatSnapshot =
        await _notificationListenerService.getActiveWechatNotificationsSnapshot();
    for (final n in wechatSnapshot) {
      final key = n['key'];
      final postTime = n['postTime'];
      final packageName = n['package'];
      if (packageName is! String || packageName.isEmpty) continue;
      if (key is! String || key.isEmpty) continue;
      if (postTime is int && postTime <= effectiveCheckoutMs) {
        baseline.add(
          PaymentNotificationWatchService.buildNotificationFingerprint(
            packageName,
            key,
            postTime,
          ),
        );
      }
    }

    if (!mounted) return;
    setState(() {
      _autoConfirmListening = true;
      _mismatchBanner = null;
    });
    _startCountdown();

    await _watchService.start(
      orderId: widget.orderId,
      orderAmount: widget.totalAmount,
      checkoutTimeMs: effectiveCheckoutMs,
      baselineKeys: baseline,
      timeoutDuration: const Duration(seconds: _watchSeconds),
      onMatched: () {
        if (!mounted) return;
        unawaited(_confirmPayment(manual: false));
      },
      onMismatch: (_) {},
      onMismatchDetail: (event) {
        if (!mounted) return;
        final expected = event.expectedYuan.toStringAsFixed(2);
        final actual = event.parsedYuan.toStringAsFixed(2);
        final diff = event.diffYuan.abs().toStringAsFixed(2);
        final dir = event.diffYuan < 0 ? '少付' : '多付';
        final msg = '检测到实收 ¥$actual，与应收 ¥$expected 不符（$dir ¥$diff），仍在等待正确付款…';
        setState(() => _mismatchBanner = msg);
      },
      onTimeout: () async {
        if (!mounted || _confirmed) return;
        _countdownTimer?.cancel();
        setState(() => _autoConfirmListening = false);
        await _db.markOrderTimeout(widget.orderId);
        unawaited(CloudSyncService.instance.notifyOrderSettled(stockChanged: false));
        if (!mounted) return;

        final l10n = AppLocalizations.of(context)!;
        var autoCancelSecondsLeft = 60;
        Timer? autoCancelTimer;
        final choice = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          barrierColor: const Color(0x9E09090B),
          builder: (dialogContext) => StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              autoCancelTimer ??= Timer.periodic(const Duration(seconds: 1), (t) {
                if (!dialogContext.mounted) {
                  t.cancel();
                  return;
                }
                if (autoCancelSecondsLeft <= 1) {
                  t.cancel();
                  Navigator.pop(dialogContext, 'auto_cancel');
                } else {
                  setDialogState(() => autoCancelSecondsLeft--);
                }
              });
              return AlertDialog(
                title: Text(l10n.paymentTimeoutTitle),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.paymentTimeoutContent),
                    const SizedBox(height: 10),
                    Text(
                      '若无人操作，将于 ${autoCancelSecondsLeft}s 后自动取消订单、清空购物车并返回待机。',
                      style: const TextStyle(fontSize: 12.5, color: Colors.orange),
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, 'back'),
                    child: const Text('返回购物车'),
                  ),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(dialogContext, 'admin'),
                    child: Text(l10n.adminConfirm),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, 'continue'),
                    child: const Text('继续等待 5 分钟'),
                  ),
                ],
              );
            },
          ),
        );
        autoCancelTimer?.cancel();

        if (!mounted) return;
        if (choice == 'continue') {
          await _db.markOrderStatus(widget.orderId, OrderStatus.pending);
          await _startAutoConfirm(resetCheckoutBaseline: false);
        } else if (choice == 'admin') {
          await _showAdminPinDialog();
        } else if (choice == 'auto_cancel') {
          Navigator.of(context).pop('auto_cancel');
        } else if (choice == 'back') {
          Navigator.of(context).pop();
        }
      },
    );
  }

  @override
  void dispose() {
    ScreenSaverController.resume();
    _countdownTimer?.cancel();
    _successTimer?.cancel();
    _watchService.stop();
    if (!_confirmed) {
      unawaited(
        _db
            .markOrderCancelled(widget.orderId)
            .then((_) => CloudSyncService.instance.notifyOrderSettled(stockChanged: false))
            .catchError((_) {}),
      );
      final pendingId = _settingsService.getPendingPaymentOrderId();
      if (pendingId == widget.orderId) {
        unawaited(_settingsService.setPendingPaymentOrderId(null));
      }
    }
    super.dispose();
  }

  Future<void> _loadQrCode() async {
    final qrs = _settingsService.getPaymentQrs();
    final decoded = <String, Uint8List>{};
    for (final entry in qrs.entries) {
      try {
        decoded[entry.key] = base64Decode(entry.value);
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _decodedQrs = decoded;
        _isLoading = false;
      });
    }
  }

  void _handleAdminTap() {
    _adminTapCount++;
    if (_adminTapCount >= 5) {
      _adminTapCount = 0;
      unawaited(_showAdminPinDialog());
    }
  }

  Future<void> _showAdminPinDialog() async {
    final expectedPin = _settingsService.getPin();
    if (expectedPin == null || expectedPin.isEmpty) {
      await _confirmPayment(manual: true);
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x9E09090B),
      builder: (_) => PinInputDialog(expectedPin: expectedPin),
    );
    if (ok == true && mounted) {
      await _confirmPayment(manual: true);
    }
  }

  String _formatCountdown(int seconds) {
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  int get _totalQty => _items.fold(0, (s, it) => s + it.quantity);

  List<String> _sortedProviders() {
    final keys = _decodedQrs.keys.toList();
    int rank(String p) {
      if (p == 'wechat') return 0;
      if (p == 'alipay') return 1;
      return 2;
    }

    keys.sort((a, b) {
      final d = rank(a) - rank(b);
      return d != 0 ? d : a.compareTo(b);
    });
    return keys;
  }

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final l10n = AppLocalizations.of(context)!;
    final kioskId = _settingsService.getKioskId();
    final providers = _sortedProviders();

    return Scaffold(
      backgroundColor: k.bg,
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                // 58dp Architectural Top Bar
                Container(
                  height: 58,
                  decoration: BoxDecoration(
                    color: k.bg,
                    border: Border(bottom: BorderSide(color: k.ruleHard)),
                  ),
                  child: Row(
                    children: [
                      KioskHardwareButton(
                        onTap: () => Navigator.of(context).pop(),
                        height: 58,
                        borderRadius: 0,
                        invertOnPress: true,
                        backgroundColor: k.card,
                        customBorder: Border(
                          right: BorderSide(color: k.ruleHard),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 22),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.arrow_back_rounded, size: 18, color: k.ink),
                            const SizedBox(width: 8),
                            Text(
                              '返回修改清单',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: k.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      const KioskBrandLogo(size: 22),
                      const SizedBox(width: 10),
                      Text(
                        '扫码支付',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                        ),
                      ),
                      const Spacer(),
                      Padding(
                        padding: const EdgeInsets.only(right: 20),
                        child: Text(
                          'UNIT $kioskId',
                          style: KioskTheme.mono(
                            fontSize: 12,
                            color: k.ink3,
                            letterSpacing: 1.8,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Main Split-Pane Content
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 780;
                      final leftWidth = constraints.maxWidth >= 1020
                          ? 440.0
                          : (constraints.maxWidth * 0.40).clamp(320.0, 440.0);

                      if (isWide) {
                        return Row(
                          children: [
                            SizedBox(
                              width: leftWidth,
                              child: _buildOrderSummaryPane(k),
                            ),
                            Expanded(
                              child: _buildQrPane(
                                k: k,
                                l10n: l10n,
                                providers: providers,
                                availableWidth: constraints.maxWidth - leftWidth,
                                availableHeight: constraints.maxHeight,
                              ),
                            ),
                          ],
                        );
                      }

                      return SingleChildScrollView(
                        child: Column(
                          children: [
                            _buildPayableCard(k),
                            Padding(
                              padding: const EdgeInsets.all(20),
                              child: _buildQrContent(
                                k: k,
                                l10n: l10n,
                                providers: providers,
                                qrSize: 190,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),

            if (_showPaymentSuccess)
              _buildSuccessOverlay(k: k, kioskId: kioskId),
          ],
        ),
      ),
    );
  }

  Widget _buildPayableCard(KioskColors k) {
    final pct = (_remainingSeconds / _watchSeconds).clamp(0.0, 1.0);
    final statusColor = _autoConfirmListening ? k.ok : k.warn;
    final statusTint = _autoConfirmListening ? k.okTint : k.warnTint;

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: k.card,
        border: Border(bottom: BorderSide(color: k.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'AMOUNT PAYABLE · 应付金额',
            style: KioskTheme.mono(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: k.ink3,
              letterSpacing: 2.0,
            ),
          ),
          const SizedBox(height: 10),
          SplitPriceText(
            amount: widget.totalAmount,
            color: k.brand,
            integerSize: 50,
            decimalSize: 26,
            currencySize: 24,
          ),
          const SizedBox(height: 16),
          // Crisp Live Listener Bar
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: statusTint,
              borderRadius: BorderRadius.circular(KioskTheme.rMd),
              border: Border.all(color: statusColor.withValues(alpha: 0.32)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(width: 8, height: 8, color: statusColor),
                        const SizedBox(width: 8),
                        Text(
                          _autoConfirmListening ? '自动核销监听中' : '等待管理员手动确认',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: statusColor,
                          ),
                        ),
                      ],
                    ),
                    if (_autoConfirmListening)
                      Text(
                        '剩余 ${_formatCountdown(_remainingSeconds)}',
                        style: KioskTheme.mono(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRect(
                  child: Container(
                    height: 3,
                    color: Colors.black.withValues(alpha: k.isDark ? 0.35 : 0.09),
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: _autoConfirmListening ? pct : 1.0,
                      child: Container(color: statusColor),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_mismatchBanner != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: k.warnTint,
                borderRadius: BorderRadius.circular(KioskTheme.rMd),
                border: Border.all(color: k.warn),
              ),
              child: Text(
                _mismatchBanner!,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: k.warn,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOrderSummaryPane(KioskColors k) {
    return Container(
      decoration: BoxDecoration(
        color: k.panel,
        border: Border(right: BorderSide(color: k.ruleHard)),
      ),
      child: Column(
        children: [
          _buildPayableCard(k),
          // Order Verification List Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            decoration: BoxDecoration(
              color: k.panel,
              border: Border(bottom: BorderSide(color: k.line)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '商品明细核对',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                  ),
                ),
                Text(
                  '共 $_totalQty 件',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                    fontFeatures: KioskTheme.tabular,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              color: k.bg,
              child: _items.isEmpty
                  ? Center(
                      child: Text(
                        '订单号 ${widget.orderId}',
                        style: KioskTheme.mono(fontSize: 12, color: k.ink3),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      itemCount: _items.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: k.line),
                      itemBuilder: (context, index) {
                        final it = _items[index];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Row(
                            children: [
                              Expanded(
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        it.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: k.ink,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '×${it.quantity}',
                                      style: KioskTheme.mono(
                                        fontSize: 12,
                                        color: k.ink3,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                '¥${(it.price * it.quantity).toStringAsFixed(2)}',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: k.ink,
                                  fontFeatures: KioskTheme.tabular,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQrPane({
    required KioskColors k,
    required AppLocalizations l10n,
    required List<String> providers,
    required double availableWidth,
    required double availableHeight,
  }) {
    final maxPerQrWidth = providers.length >= 2
        ? ((availableWidth - 108) / 2 - 34).clamp(140.0, 212.0)
        : (availableWidth - 120).clamp(180.0, 260.0);
    final maxPerQrHeight = (availableHeight - 250).clamp(140.0, 212.0);
    final qrSize = maxPerQrWidth < maxPerQrHeight ? maxPerQrWidth : maxPerQrHeight;

    return Container(
      color: k.bg,
      padding: const EdgeInsets.all(24),
      child: Center(
        child: SingleChildScrollView(
          child: _buildQrContent(
            k: k,
            l10n: l10n,
            providers: providers,
            qrSize: qrSize,
          ),
        ),
      ),
    );
  }

  Widget _buildQrContent({
    required KioskColors k,
    required AppLocalizations l10n,
    required List<String> providers,
    required double qrSize,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.scanQr,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w900,
            color: k.ink,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '付款到账后将自动语音播报并完成结账',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: k.ink2,
          ),
        ),
        const SizedBox(height: 24),
        if (_isLoading)
          const Padding(
            padding: EdgeInsets.all(40),
            child: CircularProgressIndicator(),
          )
        else if (providers.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            decoration: BoxDecoration(
              color: k.errTint,
              borderRadius: BorderRadius.circular(KioskTheme.rLg),
              border: Border.all(color: k.err),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.qr_code_2, size: 42, color: k.err),
                const SizedBox(height: 10),
                Text(
                  l10n.failedQr,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: k.err,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '请通过 Manager App 上传微信或支付宝收款码',
                  style: TextStyle(fontSize: 13, color: k.ink2),
                ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 22,
            runSpacing: 18,
            alignment: WrapAlignment.center,
            children: [
              for (final p in providers)
                _buildQrFrame(
                  k: k,
                  l10n: l10n,
                  provider: p,
                  bytes: _decodedQrs[p]!,
                  qrSize: qrSize,
                ),
            ],
          ),
        const SizedBox(height: 24),
        GestureDetector(
          onTap: _showAdminPinDialog,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              '未自动到账？管理员 PIN 手动确认',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: k.ink2.withValues(alpha: 0.7),
                decoration: TextDecoration.underline,
                decorationColor: k.ink2.withValues(alpha: 0.5),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQrFrame({
    required KioskColors k,
    required AppLocalizations l10n,
    required String provider,
    required Uint8List bytes,
    required double qrSize,
  }) {
    final isAlipay = provider == 'alipay';
    final isWechat = provider == 'wechat';

    final brandColor = isWechat
        ? k.wechat
        : isAlipay
            ? k.alipay
            : k.brand;
    final label = isWechat
        ? '微信支付'
        : isAlipay
            ? l10n.paymentMethodAlipay
            : '扫码收款';
    final codeTag = isWechat
        ? 'WECHAT'
        : isAlipay
            ? 'ALIPAY'
            : provider.toUpperCase();
    final footerHint = isWechat
        ? '打开微信扫一扫'
        : isAlipay
            ? '打开支付宝扫一扫'
            : '请扫码付款';
    final icon = isWechat
        ? Icons.chat_bubble_rounded
        : isAlipay
            ? Icons.account_balance_wallet_rounded
            : Icons.qr_code_2;

    return GestureDetector(
      onTap: _handleAdminTap,
      child: Container(
        width: qrSize + 34,
        decoration: BoxDecoration(
          color: k.card,
          borderRadius: BorderRadius.circular(KioskTheme.rLg),
          border: Border.all(color: k.ruleHard, width: 1.2),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              color: brandColor,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, color: Colors.white, size: 16),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    codeTag,
                    style: KioskTheme.mono(
                      fontSize: 10,
                      color: Colors.white.withValues(alpha: 0.85),
                      letterSpacing: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(16),
              child: Image.memory(
                bytes,
                width: qrSize,
                height: qrSize,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: k.card,
                border: Border(top: BorderSide(color: k.line)),
              ),
              child: Text(
                footerHint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: k.ink2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSuccessOverlay({
    required KioskColors k,
    required String kioskId,
  }) {
    return Positioned.fill(
      child: Container(
        color: k.bg,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: Container(
          width: 520,
          decoration: BoxDecoration(
            color: k.card,
            borderRadius: BorderRadius.circular(KioskTheme.rLg),
            border: Border.all(color: k.ruleHard, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
                decoration: BoxDecoration(
                  color: k.ok,
                  border: Border(bottom: BorderSide(color: k.ruleHard)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_rounded,
                          color: Colors.white,
                          size: 30,
                        ),
                        SizedBox(width: 12),
                        Text(
                          '支付成功',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'UNIT $kioskId',
                      style: KioskTheme.mono(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.only(bottom: 20),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: k.line)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '实付金额${_totalQty > 0 ? "（共 $_totalQty 件）" : ""}',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: k.ink2,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '感谢惠顾，请带好您的商品与随身物品',
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: k.ink3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 16),
                          SplitPriceText(
                            amount: widget.totalAmount,
                            color: k.ok,
                            integerSize: 40,
                            decimalSize: 20,
                            currencySize: 19,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        RichText(
                          text: TextSpan(
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: k.ink2,
                              fontFeatures: KioskTheme.tabular,
                            ),
                            children: [
                              TextSpan(
                                text: '${_successSecondsLeft}s',
                                style: KioskTheme.mono(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: k.brand,
                                ),
                              ),
                              const TextSpan(text: ' 后自动返回收银台'),
                            ],
                          ),
                        ),
                        KioskBrandCta(
                          onTap: _finishNow,
                          height: 46,
                          borderRadius: KioskTheme.rMd,
                          padding: const EdgeInsets.symmetric(horizontal: 28),
                          child: const Center(
                            child: Text(
                              '立即返回',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
