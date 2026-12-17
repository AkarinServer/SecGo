import 'dart:async';
import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/order.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/kiosk_audio_service.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:material_ui/material_ui.dart';

class PaymentScreen extends StatefulWidget {
  final double totalAmount;
  final String orderId;
  final int checkoutTimeMs;
  final List<String> baselineKeys;
  final bool autoConfirmEnabled;
  final VoidCallback onPaymentConfirmed;

  const PaymentScreen({
    super.key,
    required this.totalAmount,
    required this.orderId,
    required this.checkoutTimeMs,
    required this.baselineKeys,
    required this.autoConfirmEnabled,
    required this.onPaymentConfirmed,
  });

  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen> {
  static const int _watchSeconds = 300;

  final SettingsService _settingsService = SettingsService();
  final DatabaseHelper _db = DatabaseHelper.instance;
  final PaymentNotificationWatchService _watchService = PaymentNotificationWatchService();
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();

  Map<String, String> _qrs = {};
  bool _isLoading = true;
  int _adminTapCount = 0;
  bool _autoConfirmListening = false;
  bool _confirmed = false;
  bool _showPaymentSuccess = false;
  int _remainingSeconds = _watchSeconds;
  Timer? _countdownTimer;
  String? _mismatchBanner;

  @override
  void initState() {
    super.initState();
    unawaited(_settingsService.setPendingPaymentOrderId(widget.orderId));
    _loadQrCode();
    unawaited(KioskAudioService.instance.announceCheckout(widget.totalAmount));
    _startAutoConfirm();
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

  Future<void> _confirmPayment({required bool manual}) async {
    if (_confirmed) return;
    _confirmed = true;
    _countdownTimer?.cancel();
    await _watchService.stop();
    await _settingsService.setPendingPaymentOrderId(null);

    if (manual) {
      await _db.markOrderManualConfirmed(
        orderId: widget.orderId,
        confirmedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    }

    // Atomically decrement product stock for items that track inventory
    final order = await _db.getOrderById(widget.orderId);
    if (order != null) {
      await _db.decrementStockForOrderItems(order.items);
    }

    unawaited(KioskAudioService.instance.announcePaymentSuccess());

    if (mounted) {
      setState(() => _showPaymentSuccess = true);
    }
    unawaited(
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted) return;
        widget.onPaymentConfirmed();
      }),
    );
  }

  Future<void> _startAutoConfirm({bool resetCheckoutBaseline = false}) async {
    final enabled = await _notificationListenerService.isEnabled();
    if (!mounted) return;
    if (!enabled) {
      setState(() => _autoConfirmListening = false);
      return;
    }

    final effectiveCheckoutMs =
        resetCheckoutBaseline ? DateTime.now().millisecondsSinceEpoch : widget.checkoutTimeMs;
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
        baseline.add('$packageName|$key');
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
        baseline.add('$packageName|$key');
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 5),
          ),
        );
      },
      onTimeout: () async {
        if (!mounted || _confirmed) return;
        _countdownTimer?.cancel();
        setState(() => _autoConfirmListening = false);
        await _db.markOrderTimeout(widget.orderId);
        if (!mounted) return;

        final l10n = AppLocalizations.of(context)!;
        final choice = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.paymentTimeoutTitle),
            content: Text(l10n.paymentTimeoutContent),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'back'),
                child: const Text('返回购物车'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'admin'),
                child: Text(l10n.adminConfirm),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(dialogContext, 'continue'),
                child: const Text('继续等待 5 分钟'),
              ),
            ],
          ),
        );

        if (!mounted) return;
        if (choice == 'continue') {
          await _db.markOrderStatus(widget.orderId, OrderStatus.pending);
          await _startAutoConfirm(resetCheckoutBaseline: false);
        } else if (choice == 'admin') {
          await _showAdminPinDialog();
        } else if (choice == 'back') {
          Navigator.of(context).pop();
        }
      },
    );
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _watchService.stop();
    if (!_confirmed) {
      unawaited(_db.markOrderCancelled(widget.orderId));
      final pendingId = _settingsService.getPendingPaymentOrderId();
      if (pendingId == widget.orderId) {
        unawaited(_settingsService.setPendingPaymentOrderId(null));
      }
    }
    super.dispose();
  }

  Future<void> _loadQrCode() async {
    final qrs = _settingsService.getPaymentQrs();
    if (mounted) {
      setState(() {
        _qrs = qrs;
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

  Widget _buildQrTile(String provider, String base64Qr, {required double qrSize}) {
    final l10n = AppLocalizations.of(context)!;
    final isAlipay = provider == 'alipay';
    final isWechat = provider == 'wechat';
    final label = isAlipay
        ? l10n.paymentMethodAlipay
        : isWechat
            ? l10n.paymentMethodWechat
            : provider;
    final brandColor = isAlipay
        ? const Color(0xFF1677FF)
        : isWechat
            ? const Color(0xFF07C160)
            : Theme.of(context).colorScheme.primary;
    final brandIcon = isAlipay
        ? Icons.account_balance_wallet_outlined
        : isWechat
            ? Icons.chat_bubble_outline
            : Icons.qr_code_2;

    return GestureDetector(
      onTap: _handleAdminTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: brandColor.withValues(alpha: 0.45), width: 2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: brandColor,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(brandIcon, color: Colors.white, size: 18),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Image.memory(
                base64Decode(base64Qr),
                width: qrSize,
                height: qrSize,
                fit: BoxFit.contain,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final currencyFormat = NumberFormat.currency(symbol: '¥');
    final providers = _qrs.keys.toList()..sort();

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.payment),
        actions: [
          TextButton.icon(
            onPressed: _showAdminPinDialog,
            icon: const Icon(Icons.verified_user_outlined, size: 18),
            label: Text(l10n.adminConfirm),
          ),
        ],
      ),
      body: Stack(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final compactHeight = constraints.maxHeight < 560;
              final qrSize = compactHeight ? 185.0 : 230.0;
              Widget content;
              if (_isLoading) {
                content = const CircularProgressIndicator();
              } else if (providers.isEmpty) {
                content = Text(
                  l10n.failedQr,
                  style: TextStyle(color: theme.colorScheme.error),
                );
              } else {
                content = Wrap(
                  spacing: 28,
                  runSpacing: 20,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final p in providers) _buildQrTile(p, _qrs[p]!, qrSize: qrSize),
                  ],
                );
              }

              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: compactHeight ? 12 : 24,
                        horizontal: 20,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            currencyFormat.format(widget.totalAmount),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.displayMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: Colors.red,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                            decoration: BoxDecoration(
                              color: (_autoConfirmListening ? Colors.green : Colors.orange)
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _autoConfirmListening ? Icons.sensors : Icons.touch_app_outlined,
                                  size: 16,
                                  color: _autoConfirmListening
                                      ? Colors.green.shade700
                                      : Colors.orange.shade800,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _autoConfirmListening
                                      ? '自动核销监听中 · 剩余 ${_formatCountdown(_remainingSeconds)}'
                                      : '未开启自动核销，支付后请联系管理员确认',
                                  style: TextStyle(
                                    color: _autoConfirmListening
                                        ? Colors.green.shade800
                                        : Colors.orange.shade900,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_mismatchBanner != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.orange.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.orange),
                              ),
                              child: Text(
                                _mismatchBanner!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.orange.shade900,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 24),
                          content,
                          const SizedBox(height: 20),
                          Text(
                            l10n.scanQr,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          if (_showPaymentSuccess)
            Positioned.fill(
              child: Container(
                color: Colors.black.withValues(alpha: 0.72),
                child: Center(
                  child: AnimatedScale(
                    scale: _showPaymentSuccess ? 1 : 0.9,
                    duration: const Duration(milliseconds: 300),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.check_circle, color: Colors.green, size: 104),
                        const SizedBox(height: 16),
                        Text(
                          l10n.paymentSuccess,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.returningHome,
                          style: const TextStyle(color: Colors.white70, fontSize: 16),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
