import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/models/order.dart' as model;
import 'package:kiosk/models/product.dart';
import 'package:kiosk/screens/manual_barcode_dialog.dart';
import 'package:kiosk/screens/no_barcode_products_dialog.dart';
import 'package:kiosk/screens/payment_screen.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/screens/settings_screen.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/hid_barcode_scanner_service.dart';
import 'package:kiosk/services/kiosk_audio_service.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/payment_notification_watch_service.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class CartItem {
  final Product product;
  int quantity;

  CartItem(this.product, {this.quantity = 1});

  double get total => product.price * quantity;
}

class _TickerMessage {
  final bool isError;
  final String text;
  final String sub;

  const _TickerMessage({
    required this.isError,
    required this.text,
    this.sub = '',
  });
}

class BarcodeOverlayPainter extends CustomPainter {
  final BarcodeCapture capture;
  final Size widgetSize;

  BarcodeOverlayPainter({
    required this.capture,
    required this.widgetSize,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF22C55E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    final Size imageSize = capture.size;
    if (imageSize.width == 0 || imageSize.height == 0) {
      return;
    }

    final double scaleX = widgetSize.width / imageSize.width;
    final double scaleY = widgetSize.height / imageSize.height;

    for (final barcode in capture.barcodes) {
      if (barcode.corners.isEmpty) continue;

      final path = Path();
      final first = barcode.corners.first;
      path.moveTo(first.dx * scaleX, first.dy * scaleY);
      for (int i = 1; i < barcode.corners.length; i++) {
        final point = barcode.corners[i];
        path.lineTo(point.dx * scaleX, point.dy * scaleY);
      }
      path.close();
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant BarcodeOverlayPainter oldDelegate) {
    return oldDelegate.capture != capture;
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  static const String _shoppingBagBarcode = 'NB-SHOPPING-BAG';

  final DatabaseHelper _db = DatabaseHelper.instance;
  final SettingsService _settingsService = SettingsService();
  final List<CartItem> _cartList = [];
  final ScrollController _cartScrollController = ScrollController();
  final RestoreNotifier _restoreNotifier = RestoreNotifier.instance;
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();

  bool _isProcessing = false;
  bool _isCheckingOut = false;
  bool? _hasExternalHid;
  String? _latestBarcode;
  _TickerMessage? _ticker;
  Timer? _tickerTimer;
  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  int _secretTapCount = 0;
  DateTime? _lastSecretTap;

  MobileScannerController? _scannerController;
  late final HidBarcodeScannerService _hidScanner;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restoreNotifier.addListener(_handleRestore);
    SettingsService.configVersion.addListener(_handleConfigChanged);
    ScreenSaverController.addIdleListener(_handleIdleAutoClear);
    ScreenSaverController.hasActiveCartCallback = () => _cartList.isNotEmpty;

    _hidScanner = HidBarcodeScannerService(
      onBarcode: (code) =>
          unawaited(_processScannedBarcode(code, delayAfter: false)),
      onAnyKeyActivity: ScreenSaverController.notifyActivity,
      shouldCapture: () {
        if (!mounted) return false;
        if (_settingsService.getScanMode() != KioskScanMode.usbHid) {
          return false;
        }
        final route = ModalRoute.of(context);
        return route?.isCurrent ?? false;
      },
    );
    _hidScanner.attach();

    _reconcileCameraController();

    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now());
        unawaited(_refreshHidAvailability());
      }
    });
    unawaited(_refreshHidAvailability());

    _syncOtaKioskState(isForeground: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumePendingPaymentIfAny();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hidScanner.detach();
    _scannerController?.dispose();
    _clockTimer?.cancel();
    _tickerTimer?.cancel();
    _cartScrollController.dispose();
    _restoreNotifier.removeListener(_handleRestore);
    SettingsService.configVersion.removeListener(_handleConfigChanged);
    ScreenSaverController.removeIdleListener(_handleIdleAutoClear);
    ScreenSaverController.hasActiveCartCallback = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground = state == AppLifecycleState.resumed;
    if (isForeground) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
    _syncOtaKioskState(isForeground: isForeground);
  }

  Future<void> _refreshHidAvailability() async {
    if (!Platform.isAndroid) return;
    final hasHid = await KioskAudioService.instance.hasExternalHidKeyboard();
    if (mounted && _hasExternalHid != hasHid) {
      setState(() => _hasExternalHid = hasHid);
    }
  }

  void _handleConfigChanged() {
    if (!mounted) return;
    _reconcileCameraController();
    setState(() {});
  }

  void _reconcileCameraController() {
    final wantsCamera = _settingsService.getScanMode() == KioskScanMode.camera;
    if (wantsCamera && _scannerController == null) {
      _scannerController = MobileScannerController(
        facing: CameraFacing.front,
        cameraResolution: const Size(1280, 720),
        autoZoom: true,
        formats: const [
          BarcodeFormat.ean13,
          BarcodeFormat.ean8,
          BarcodeFormat.upcA,
          BarcodeFormat.upcE,
          BarcodeFormat.code128,
          BarcodeFormat.code39,
          BarcodeFormat.code93,
          BarcodeFormat.itf14,
          BarcodeFormat.codabar,
          BarcodeFormat.qrCode,
        ],
        detectionSpeed: DetectionSpeed.normal,
        detectionTimeoutMs: 250,
        returnImage: false,
      );
    } else if (!wantsCamera && _scannerController != null) {
      _scannerController?.dispose();
      _scannerController = null;
    }
  }

  void _handleIdleAutoClear() {
    if (!mounted || _isCheckingOut) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent != true) return;
    if (_cartList.isNotEmpty) {
      _clearCart();
    }
  }

  void _syncOtaKioskState({bool? isForeground}) {
    OtaSupervisorService.instance.updateKioskState(
      cartEmpty: _cartList.isEmpty,
      hasPendingPayment: _settingsService.getPendingPaymentOrderId() != null,
      isForeground: isForeground,
    );
  }

  double get _totalAmount =>
      _cartList.fold(0, (sum, item) => sum + item.total);
  int get _totalItems =>
      _cartList.fold(0, (sum, item) => sum + item.quantity);

  int _qtyOf(String barcode) {
    for (final item in _cartList) {
      if (item.product.barcode == barcode) return item.quantity;
    }
    return 0;
  }

  int get _noBarcodeQty => _cartList
      .where(
        (i) =>
            i.product.barcode.startsWith('NB-') &&
            i.product.barcode != _shoppingBagBarcode,
      )
      .fold(0, (s, i) => s + i.quantity);

  void _showTicker({
    required bool isError,
    required String text,
    String sub = '',
    Duration duration = const Duration(milliseconds: 2800),
  }) {
    _tickerTimer?.cancel();
    setState(() {
      _ticker = _TickerMessage(isError: isError, text: text, sub: sub);
    });
    _tickerTimer = Timer(duration, () {
      if (mounted) {
        setState(() => _ticker = null);
      }
    });
  }

  void _addToCart(
    Product product, {
    bool playSound = false,
    bool showTicker = true,
  }) {
    if (_isCheckingOut) return;
    setState(() {
      final idx =
          _cartList.indexWhere((i) => i.product.barcode == product.barcode);
      if (idx >= 0) {
        final item = _cartList.removeAt(idx);
        item.quantity++;
        _cartList.insert(0, item);
      } else {
        _cartList.insert(0, CartItem(product));
      }
      _latestBarcode = product.barcode;
    });

    if (playSound) {
      unawaited(KioskAudioService.instance.playScanSuccess());
    }

    if (showTicker) {
      final qty = _qtyOf(product.barcode);
      _showTicker(
        isError: false,
        text: '已扫入 ${product.name}',
        sub: '¥${product.price.toStringAsFixed(2)} · 当前 ×$qty',
      );
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_cartScrollController.hasClients &&
          _cartScrollController.offset > 0) {
        _cartScrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });

    _syncOtaKioskState();
  }

  void _removeFromCart(String barcode) {
    if (_isCheckingOut) return;
    setState(() {
      final idx = _cartList.indexWhere((i) => i.product.barcode == barcode);
      if (idx == -1) return;
      if (_cartList[idx].quantity > 1) {
        _cartList[idx].quantity--;
        _latestBarcode = barcode;
      } else {
        _cartList.removeAt(idx);
        if (_latestBarcode == barcode) _latestBarcode = null;
      }
    });
    _syncOtaKioskState();
  }

  void _removeLineFromCart(String barcode) {
    if (_isCheckingOut) return;
    setState(() {
      _cartList.removeWhere((i) => i.product.barcode == barcode);
      if (_latestBarcode == barcode) _latestBarcode = null;
    });
    _syncOtaKioskState();
  }

  void _clearCart() {
    setState(() {
      _cartList.clear();
      _latestBarcode = null;
    });
    _syncOtaKioskState();
  }

  Future<void> _confirmClearCart() async {
    if (_cartList.isEmpty || _isCheckingOut) return;
    final k = KioskColors.of(context);
    final count = _totalItems;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x9409090B),
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(20),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KioskTheme.rLg),
          side: BorderSide(color: k.ruleHard, width: 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 28,
                ),
                child: Column(
                  children: [
                    Text(
                      '确认清空全部商品？',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: k.ink,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '当前清单中的 $count 件商品将被移除',
                      style: TextStyle(
                        fontSize: 14,
                        color: k.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                height: 54,
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: k.ruleHard)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: KioskHardwareButton(
                        onTap: () => Navigator.pop(ctx, false),
                        height: 54,
                        borderRadius: 0,
                        invertOnPress: true,
                        customBorder: Border(
                          right: BorderSide(color: k.ruleHard),
                        ),
                        child: Center(
                          child: Text(
                            '取消',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: k.ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: KioskBrandCta(
                        onTap: () => Navigator.pop(ctx, true),
                        height: 54,
                        borderRadius: 0,
                        child: const Center(
                          child: Text(
                            '确认清空',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (confirmed == true && mounted) {
      _clearCart();
    }
  }

  void _addShoppingBag() {
    if (_isCheckingOut) return;
    final price = _settingsService.getBagPrice();
    final bag = Product(
      barcode: _shoppingBagBarcode,
      name: '环保购物袋',
      price: price,
      lastUpdated: DateTime.now().millisecondsSinceEpoch,
      size: '中号背心袋',
      type: '包装',
    );
    _addToCart(bag, playSound: true);
  }

  void _handleRestore() {
    if (!mounted) return;
    _clearCart();
    final l10n = AppLocalizations.of(context)!;
    _showTicker(
      isError: false,
      text: l10n.restoreComplete,
      sub: l10n.returningHome,
    );
  }

  void _handleSecretAdminTap() {
    final now = DateTime.now();
    if (_lastSecretTap != null &&
        now.difference(_lastSecretTap!) > const Duration(seconds: 2)) {
      _secretTapCount = 0;
    }
    _lastSecretTap = now;
    _secretTapCount++;
    if (_secretTapCount >= 3) {
      _secretTapCount = 0;
      unawaited(_openSettingsWithPin());
    }
  }

  Future<void> _openSettingsWithPin() async {
    final navigator = Navigator.of(context);
    final ok = await _confirmAdminPin();
    if (!ok || !mounted) return;
    final result = await navigator.push(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
    if (!mounted) return;
    if (result == 'reset') {
      _clearCart();
      setState(() => _isProcessing = false);
    }
  }

  Future<bool> _confirmAdminPin() async {
    final expected = _settingsService.getPin();
    if (expected == null || expected.isEmpty) return true;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x9E09090B),
      builder: (dialogContext) => PinInputDialog(expectedPin: expected),
    );
    return result ?? false;
  }

  Future<void> _resumePendingPaymentIfAny() async {
    if (!mounted) return;
    final pendingId = _settingsService.getPendingPaymentOrderId();
    if (pendingId == null) return;
    final order = await _db.getOrderById(pendingId);
    if (order == null) {
      await _settingsService.setPendingPaymentOrderId(null);
      return;
    }
    if (order.isPaid || order.status == model.OrderStatus.cancelled) {
      await _settingsService.setPendingPaymentOrderId(null);
      return;
    }
    final checkoutTimeMs =
        order.alipayCheckoutTimeMs ?? order.wechatCheckoutTimeMs ?? order.timestamp;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - checkoutTimeMs > const Duration(minutes: 30).inMilliseconds) {
      await _db.markOrderTimeout(order.id);
      await _settingsService.setPendingPaymentOrderId(null);
      return;
    }
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentScreen(
          totalAmount: order.totalAmount,
          orderId: order.id,
          checkoutTimeMs: checkoutTimeMs,
          baselineKeys: const [],
          autoConfirmEnabled: true,
          items: order.items,
          onPaymentConfirmed: () {
            if (!mounted) return;
            final navigator = Navigator.of(context);
            unawaited(_settingsService.setPendingPaymentOrderId(null));
            _clearCart();
            navigator.popUntil((route) => route.isFirst);
          },
        ),
      ),
    ).then((_) {
      if (mounted) _syncOtaKioskState();
    });
  }

  Future<void> _openNoBarcodePicker() async {
    if (_isCheckingOut) return;
    final initialQuantities = {
      for (final item in _cartList) item.product.barcode: item.quantity,
    };
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x9409090B),
      builder: (context) {
        return NoBarcodeProductsDialog(
          initialQuantities: initialQuantities,
          onAdd: (product) {
            _addToCart(product, playSound: true, showTicker: false);
          },
          onRemove: (product) {
            _removeFromCart(product.barcode);
          },
        );
      },
    );
  }

  Future<void> _openManualBarcodeDialog() async {
    if (_isCheckingOut) return;
    final product = await showDialog<Product>(
      context: context,
      barrierColor: const Color(0x9409090B),
      builder: (context) => const ManualBarcodeDialog(),
    );
    if (product != null && mounted) {
      _addToCart(product, playSound: true);
    }
  }

  Future<void> _handleBarcodeDetect(BarcodeCapture capture) async {
    if (_isProcessing || _isCheckingOut) return;
    final List<Barcode> barcodes = capture.barcodes;
    if (barcodes.isNotEmpty && barcodes.first.rawValue != null) {
      await _processScannedBarcode(barcodes.first.rawValue!, delayAfter: true);
    }
  }

  Future<void> _processScannedBarcode(
    String rawCode, {
    required bool delayAfter,
  }) async {
    final code = rawCode.trim();
    if (code.isEmpty || _isProcessing || _isCheckingOut) return;

    setState(() => _isProcessing = true);
    try {
      final product = await _db.getProduct(code);
      if (product != null) {
        _addToCart(product, playSound: true);
      } else {
        unawaited(KioskAudioService.instance.playScanError());
        if (mounted) {
          _showTicker(
            isError: true,
            text: '未找到条码：$code',
            sub: '请核对商品或点右侧「无条码商品」',
            duration: const Duration(milliseconds: 3400),
          );
        }
      }

      if (delayAfter) {
        await Future.delayed(const Duration(seconds: 1));
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  void _handleBarcodeError(Object error, StackTrace stackTrace) {
    debugPrint('Barcode scan error: $error');
    if (mounted) {
      final l10n = AppLocalizations.of(context)!;
      _showTicker(
        isError: true,
        text: l10n.scanError(error),
      );
    }
  }

  Future<void> _processPayment() async {
    if (_cartList.isEmpty) return;
    if (_isProcessing || _isCheckingOut) return;
    setState(() {
      _isProcessing = true;
      _isCheckingOut = true;
    });

    try {
      final checkoutTimeMs = DateTime.now().millisecondsSinceEpoch;
      final orderItems = _cartList
          .map(
            (item) => model.OrderItem(
              barcode: item.product.barcode,
              name: item.product.name,
              price: item.product.price,
              quantity: item.quantity,
              costPrice: item.product.costPrice,
            ),
          )
          .toList();

      final order = model.Order(
        id: checkoutTimeMs.toString(),
        items: orderItems,
        totalAmount: _totalAmount,
        timestamp: checkoutTimeMs,
        status: model.OrderStatus.pending,
        alipayCheckoutTimeMs: checkoutTimeMs,
        wechatCheckoutTimeMs: checkoutTimeMs,
      );

      var autoConfirmEnabled = false;
      final baselineKeys = <String>{};

      if (Platform.isAndroid) {
        autoConfirmEnabled = await _notificationListenerService.isEnabled();
        if (!autoConfirmEnabled && mounted) {
          final l10n = AppLocalizations.of(context)!;
          final action = await showDialog<String>(
            context: context,
            barrierDismissible: true,
            builder: (context) {
              return AlertDialog(
                title: Text(l10n.payment),
                content: const Text(
                  '自动收款核销需要开启「通知使用权」。开启后系统将自动识别微信/支付宝到账通知。',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, 'continue'),
                    child: Text(l10n.confirm),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, 'open'),
                    child: const Text('前往授权'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, 'retry'),
                    child: const Text('重试检测'),
                  ),
                ],
              );
            },
          );

          if (action == 'open') {
            await _notificationListenerService.openSettings();
            autoConfirmEnabled = await _notificationListenerService.isEnabled();
          } else if (action == 'retry') {
            autoConfirmEnabled = await _notificationListenerService.isEnabled();
          } else {
            autoConfirmEnabled = false;
          }
        }

        if (autoConfirmEnabled) {
          final alipaySnapshot = await _notificationListenerService
              .getActiveAlipayNotificationsSnapshot();
          for (final n in alipaySnapshot) {
            final key = n['key'];
            final postTime = n['postTime'];
            final packageName = n['package'];
            if (packageName is! String || packageName.isEmpty) continue;
            if (key is! String || key.isEmpty) continue;
            if (postTime is int && postTime > checkoutTimeMs) continue;
            baselineKeys.add(
              postTime is int
                  ? PaymentNotificationWatchService.buildNotificationFingerprint(
                      packageName,
                      key,
                      postTime,
                    )
                  : PaymentNotificationWatchService.buildProviderKey(
                      packageName,
                      key,
                    ),
            );
          }
          final wechatSnapshot = await _notificationListenerService
              .getActiveWechatNotificationsSnapshot();
          for (final n in wechatSnapshot) {
            final key = n['key'];
            final postTime = n['postTime'];
            final packageName = n['package'];
            if (packageName is! String || packageName.isEmpty) continue;
            if (key is! String || key.isEmpty) continue;
            if (postTime is int && postTime > checkoutTimeMs) continue;
            baselineKeys.add(
              postTime is int
                  ? PaymentNotificationWatchService.buildNotificationFingerprint(
                      packageName,
                      key,
                      postTime,
                    )
                  : PaymentNotificationWatchService.buildProviderKey(
                      packageName,
                      key,
                    ),
            );
          }
        }
      }

      try {
        await _db.insertOrder(order);
        final saved = await _db.getOrderById(order.id);
        if (saved == null) {
          throw StateError('Order ${order.id} not found after insert');
        }
      } catch (e) {
        debugPrint('Failed to save order: $e');
        if (mounted) {
          _showTicker(
            isError: true,
            text: '创建订单失败，请重试',
            sub: '本地数据库写入异常，暂未进入付款页',
            duration: const Duration(milliseconds: 3500),
          );
        }
        return;
      }

      if (!mounted) return;
      await _settingsService.setPendingPaymentOrderId(order.id);
      _syncOtaKioskState();
      if (!mounted) return;
      final paymentResult = await Navigator.push<Object?>(
        context,
        MaterialPageRoute(
          builder: (_) => PaymentScreen(
            totalAmount: order.totalAmount,
            orderId: order.id,
            checkoutTimeMs: checkoutTimeMs,
            baselineKeys: baselineKeys.toList(),
            autoConfirmEnabled: autoConfirmEnabled,
            items: orderItems,
            onPaymentConfirmed: () {
              if (!mounted) return;
              final navigator = Navigator.of(context);

              unawaited(_settingsService.setPendingPaymentOrderId(null));
              _clearCart();
              _syncOtaKioskState();
              navigator.pop();
            },
          ),
        ),
      );
      if (paymentResult == 'auto_cancel' && mounted) {
        _clearCart();
      }
      if (mounted) _syncOtaKioskState();
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _isCheckingOut = false;
        });
      } else {
        _isProcessing = false;
        _isCheckingOut = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final storeName = _settingsService.getStoreName();
    final kioskId = _settingsService.getKioskId();
    final scanMode = _settingsService.getScanMode();
    final bagEnabled = _settingsService.isBagEnabled();
    final bagPrice = _settingsService.getBagPrice();

    return Scaffold(
      backgroundColor: k.bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape = constraints.maxWidth >= 760;
            final rightWidth = constraints.maxWidth >= 1020
                ? 390.0
                : (constraints.maxWidth * 0.36).clamp(300.0, 390.0);

            return Column(
              children: [
                _buildTopBar(
                  k: k,
                  storeName: storeName,
                  kioskId: kioskId,
                  scanMode: scanMode,
                  compact: !isLandscape,
                ),
                Expanded(
                  child: isLandscape
                      ? Row(
                          children: [
                            Expanded(
                              child: _buildLeftZone(
                                k: k,
                                storeName: storeName,
                                scanMode: scanMode,
                              ),
                            ),
                            SizedBox(
                              width: rightWidth,
                              child: _buildRightConsole(
                                k: k,
                                scanMode: scanMode,
                                bagEnabled: bagEnabled,
                                bagPrice: bagPrice,
                              ),
                            ),
                          ],
                        )
                      : Column(
                          children: [
                            Expanded(
                              child: _buildLeftZone(
                                k: k,
                                storeName: storeName,
                                scanMode: scanMode,
                              ),
                            ),
                            _buildCompactBottomConsole(
                              k: k,
                              bagEnabled: bagEnabled,
                              bagPrice: bagPrice,
                            ),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopBar({
    required KioskColors k,
    required String storeName,
    required String kioskId,
    required String scanMode,
    required bool compact,
  }) {
    final empty = _cartList.isEmpty;
    final storeEn = deriveStoreEnglishSubtitle(storeName);

    final (modeLabel, modeDot) = switch (scanMode) {
      KioskScanMode.camera => ('摄像头扫码', k.brand),
      KioskScanMode.manualOnly => ('触屏点选', k.warn),
      _ => _hasExternalHid == true
          ? ('扫码枪就绪', k.ok)
          : (_hasExternalHid == false ? ('未检测到扫码枪', k.warn) : ('扫码枪监听中', k.ok)),
    };

    return Container(
      height: 58,
      decoration: BoxDecoration(
        color: k.bg,
        border: Border(bottom: BorderSide(color: k.ruleHard, width: 1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                const SizedBox(width: 22),
                const KioskBrandLogo(size: 30),
                const SizedBox(width: 12),
                Flexible(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        storeName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                          height: 1.05,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        storeEn,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: KioskTheme.mono(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          color: k.ink3,
                          letterSpacing: 2.0,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 1,
                  height: 20,
                  margin: const EdgeInsets.symmetric(horizontal: 14),
                  color: k.line,
                ),
                // Secret 3-tap UNIT badge -> Admin PIN -> Settings
                KioskHardwareButton(
                  onTap: _handleSecretAdminTap,
                  backgroundColor: k.panel,
                  borderColor: k.line,
                  borderRadius: KioskTheme.rSm,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Text(
                    'UNIT $kioskId',
                    style: KioskTheme.mono(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: k.ink2,
                      letterSpacing: 1.5,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
              ],
            ),
          ),
          if (!compact) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 8, height: 8, color: modeDot),
                  const SizedBox(width: 8),
                  Text(
                    modeLabel,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: k.ink,
                    ),
                  ),
                ],
              ),
            ),
            Container(width: 1, height: 20, color: k.line),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                DateFormat('HH:mm').format(_now),
                style: KioskTheme.mono(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: k.ink,
                ),
              ),
            ),
          ],
          // Flush edge-anchored Clear Cart button
          KioskHardwareButton(
            onTap: empty ? null : _confirmClearCart,
            height: 58,
            borderRadius: 0,
            invertOnPress: true,
            backgroundColor: empty ? k.panel : k.card,
            customBorder: Border(
              left: BorderSide(
                color: empty ? k.line : k.ruleHard,
                width: 1,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: Center(
              child: Text(
                '清空清单',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: empty ? k.disabledInk : k.ink,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftZone({
    required KioskColors k,
    required String storeName,
    required String scanMode,
  }) {
    return Container(
      color: k.bg,
      child: Column(
        children: [
          if (_ticker != null) _buildTickerBanner(k, _ticker!),
          Expanded(
            child: _cartList.isEmpty
                ? _buildEmptyState(
                    k: k,
                    storeName: storeName,
                    scanMode: scanMode,
                  )
                : _buildCartLedger(k),
          ),
        ],
      ),
    );
  }

  Widget _buildTickerBanner(KioskColors k, _TickerMessage ticker) {
    final fg = ticker.isError ? k.err : k.ok;
    final bg = ticker.isError ? k.errTint : k.okTint;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          bottom: BorderSide(color: fg.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Container(width: 8, height: 8, color: fg),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    ticker.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                ),
                if (ticker.sub.isNotEmpty) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      ticker.sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: fg.withValues(alpha: 0.85),
                        fontFeatures: KioskTheme.tabular,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          GestureDetector(
            onTap: () {
              _tickerTimer?.cancel();
              setState(() => _ticker = null);
            },
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Text(
                '关闭',
                style: KioskTheme.mono(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: fg.withValues(alpha: 0.72),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState({
    required KioskColors k,
    required String storeName,
    required String scanMode,
  }) {
    final cornerTag = deriveStoreCornerTag(storeName);
    final hintText = switch (scanMode) {
      KioskScanMode.camera => '将商品条码对准右侧摄像头取景框，或在右侧点选无条码商品',
      KioskScanMode.manualOnly => '请点击右侧「无条码商品」或「输入条码」自助选购',
      _ => '将商品条码对准扫码口，或点击右侧「无条码商品」直接选购',
    };

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                cornerTag,
                style: KioskTheme.mono(
                  fontSize: 10,
                  color: k.micro,
                  letterSpacing: 2.2,
                ),
              ),
              Text(
                'DAILY SUPPLY',
                style: KioskTheme.mono(
                  fontSize: 10,
                  color: k.micro,
                  letterSpacing: 2.2,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BarcodeScanGraphic(width: 212, height: 126),
                  const SizedBox(height: 22),
                  Text(
                    '请扫描商品条码',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w900,
                      color: k.ink,
                      letterSpacing: -0.6,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    hintText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: k.ink2,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const RhythmicFourDots(),
                ],
              ),
            ),
          ),
        ),
        // Flush Architectural Step Bar (48dp)
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: k.panel,
            border: Border(top: BorderSide(color: k.line)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Wrap(
                  spacing: 22,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _stepChip(k, '01', '扫描商品'),
                    _stepChip(k, '02', '核对清单'),
                    _stepChip(k, '03', '扫码自动结账'),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const PaymentBrandBadge(isWechat: true, label: '微信支付'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text('/', style: TextStyle(color: k.lineStrong)),
                  ),
                  const PaymentBrandBadge(isWechat: false, label: '支付宝'),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _stepChip(KioskColors k, String numStr, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          numStr,
          style: KioskTheme.mono(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: k.brand,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: k.ink2,
          ),
        ),
      ],
    );
  }

  Widget _buildCartLedger(KioskColors k) {
    return Column(
      children: [
        // Crisp 42dp Table Header
        Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: k.panel,
            border: Border(bottom: BorderSide(color: k.line)),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 36,
                child: Text(
                  '#',
                  style: KioskTheme.mono(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  '商品名称 / 规格',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              SizedBox(
                width: 78,
                child: Text(
                  '单价',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 128,
                child: Text(
                  '数量',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                  ),
                ),
              ),
              SizedBox(
                width: 96,
                child: Text(
                  '小计',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 40,
                child: Text(
                  '移除',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: k.ink2,
                  ),
                ),
              ),
            ],
          ),
        ),
        // Scannable Ledger List
        Expanded(
          child: ListView.separated(
            controller: _cartScrollController,
            itemCount: _cartList.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: k.line),
            itemBuilder: (context, index) {
              final item = _cartList[index];
              final p = item.product;
              final isLatest = p.barcode == _latestBarcode;
              final rowNum =
                  (_cartList.length - index).toString().padLeft(2, '0');

              return Dismissible(
                key: ValueKey('cart_${p.barcode}'),
                direction: DismissDirection.endToStart,
                onDismissed: (_) => _removeLineFromCart(p.barcode),
                background: Container(
                  color: k.err,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: const Icon(
                    Icons.delete_outline,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 80),
                  color: isLatest ? k.brandTint : k.bg,
                  child: Stack(
                    children: [
                      if (isLatest)
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: 4,
                          child: Container(color: k.brand),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 36,
                              child: Text(
                                rowNum,
                                style: KioskTheme.mono(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: isLatest ? k.brand : k.ink3,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(right: 12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      p.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700,
                                        color: k.ink,
                                        height: 1.25,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Row(
                                      children: [
                                        if (p.size != null &&
                                            p.size!.trim().isNotEmpty) ...[
                                          Text(
                                            p.size!.trim(),
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: k.ink2,
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                            ),
                                            child: Text(
                                              '·',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: k.ink3,
                                              ),
                                            ),
                                          ),
                                        ],
                                        Flexible(
                                          child: Text(
                                            p.barcode.startsWith('NB-')
                                                ? '无条码商品'
                                                : p.barcode,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: KioskTheme.mono(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: k.ink3,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 78,
                              child: Text(
                                '¥${p.price.toStringAsFixed(2)}',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: k.ink2,
                                  fontFeatures: KioskTheme.tabular,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            // Sharp 38x38 Machined Steppers
                            SizedBox(
                              width: 128,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  KioskHardwareButton(
                                    onTap: () => _removeFromCart(p.barcode),
                                    width: 38,
                                    height: 38,
                                    invertOnPress: true,
                                    child: Center(
                                      child: Text(
                                        '−',
                                        style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w700,
                                          color: k.ink,
                                          height: 1.0,
                                        ),
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 40,
                                    child: Text(
                                      '${item.quantity}',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 19,
                                        fontWeight: FontWeight.w800,
                                        color: k.ink,
                                        fontFeatures: KioskTheme.tabular,
                                      ),
                                    ),
                                  ),
                                  KioskHardwareButton(
                                    onTap: () => _addToCart(
                                      p,
                                      showTicker: false,
                                    ),
                                    width: 38,
                                    height: 38,
                                    invertOnPress: true,
                                    child: Center(
                                      child: Text(
                                        '+',
                                        style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w700,
                                          color: k.ink,
                                          height: 1.0,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(
                              width: 96,
                              child: Text(
                                '¥${item.total.toStringAsFixed(2)}',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: isLatest ? k.brand : k.ink,
                                  fontFeatures: KioskTheme.tabular,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SizedBox(
                              width: 40,
                              child: Center(
                                child: KioskHardwareButton(
                                  onTap: () => _removeLineFromCart(p.barcode),
                                  width: 32,
                                  height: 32,
                                  borderColor: k.line,
                                  invertOnPress: true,
                                  child: Center(
                                    child: Icon(
                                      Icons.close,
                                      size: 16,
                                      color: k.ink3,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRightConsole({
    required KioskColors k,
    required String scanMode,
    required bool bagEnabled,
    required double bagPrice,
  }) {
    final empty = _cartList.isEmpty;
    final bagQty = _qtyOf(_shoppingBagBarcode);
    final nbCnt = _noBarcodeQty;
    final showCamera =
        scanMode == KioskScanMode.camera && _scannerController != null;

    return Container(
      decoration: BoxDecoration(
        color: k.panel,
        border: Border(left: BorderSide(color: k.ruleHard, width: 1)),
      ),
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showCamera) ...[
                    _IntegratedCameraSlot(
                      controller: _scannerController!,
                      onDetect: _handleBarcodeDetect,
                      onDetectError: _handleBarcodeError,
                    ),
                    const SizedBox(height: 12),
                  ],
                  // Modular 2-column Sharp Machined Keys
                  Row(
                    children: [
                      Expanded(
                        child: KioskHardwareButton(
                          onTap: _openNoBarcodePicker,
                          height: 116,
                          borderRadius: KioskTheme.rLg,
                          padding: const EdgeInsets.all(13),
                          invertOnPress: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Container(
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: k.brandTint,
                                      borderRadius: BorderRadius.circular(
                                        KioskTheme.rMd,
                                      ),
                                      border: Border.all(color: k.brandBorder),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      Icons.grid_view_rounded,
                                      size: 20,
                                      color: k.brand,
                                    ),
                                  ),
                                  if (nbCnt > 0)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: k.brand,
                                        borderRadius: BorderRadius.circular(
                                          KioskTheme.rSm,
                                        ),
                                      ),
                                      child: Text(
                                        '×$nbCnt',
                                        style: KioskTheme.mono(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '无条码商品',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                      color: k.ink,
                                      height: 1.15,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '熟食 · 鲜果 · 饮品',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: k.ink3,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: KioskHardwareButton(
                          onTap: _openManualBarcodeDialog,
                          height: 116,
                          borderRadius: KioskTheme.rLg,
                          padding: const EdgeInsets.all(13),
                          invertOnPress: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: k.panel,
                                  borderRadius:
                                      BorderRadius.circular(KioskTheme.rMd),
                                  border: Border.all(color: k.line),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.dialpad_rounded,
                                  size: 20,
                                  color: k.ink,
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '输入条码',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                      color: k.ink,
                                      height: 1.15,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '破损码 / 尾号查',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: k.ink3,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (bagEnabled) ...[
                    const SizedBox(height: 10),
                    KioskHardwareButton(
                      onTap: _addShoppingBag,
                      height: 62,
                      borderRadius: KioskTheme.rLg,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      invertOnPress: true,
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: k.panel,
                              borderRadius:
                                  BorderRadius.circular(KioskTheme.rMd),
                              border: Border.all(color: k.line),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.shopping_bag_outlined,
                              size: 20,
                              color: k.ink,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '加购购物袋',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: k.ink,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '中号环保袋 · ¥${bagPrice.toStringAsFixed(2)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: k.ink3,
                                    fontFeatures: KioskTheme.tabular,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (bagQty > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: k.ink,
                                borderRadius:
                                    BorderRadius.circular(KioskTheme.rSm),
                              ),
                              child: Text(
                                '×$bagQty',
                                style: KioskTheme.mono(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: k.bg,
                                ),
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                borderRadius:
                                    BorderRadius.circular(KioskTheme.rSm),
                                border: Border.all(color: k.lineStrong),
                              ),
                              child: Text(
                                '+1',
                                style: KioskTheme.mono(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: k.ink2,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // Flush Anchored Architectural Checkout Block
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: k.card,
              border: Border(top: BorderSide(color: k.ruleHard, width: 1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'TOTAL DUE',
                            style: KioskTheme.mono(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: k.ink3,
                              letterSpacing: 1.8,
                            ),
                          ),
                          const SizedBox(height: 4),
                          RichText(
                            text: TextSpan(
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: k.ink2,
                                fontFeatures: KioskTheme.tabular,
                              ),
                              children: [
                                const TextSpan(text: '共 '),
                                TextSpan(
                                  text: '$_totalItems',
                                  style: TextStyle(color: k.ink),
                                ),
                                const TextSpan(text: ' 件商品'),
                              ],
                            ),
                          ),
                        ],
                      ),
                      SplitPriceText(
                        amount: _totalAmount,
                        color: empty ? k.disabledInk : k.ink,
                        integerSize: 46,
                        decimalSize: 23,
                        currencySize: 21,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                KioskBrandCta(
                  onTap: empty ? null : _processPayment,
                  height: 72,
                  borderRadius: KioskTheme.rLg,
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '去结算',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2,
                              height: 1.0,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            empty ? '请先添加商品' : '支持微信 / 支付宝扫码',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: (empty ? k.disabledInk : k.brandInk)
                                  .withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                      const Icon(Icons.arrow_forward_rounded, size: 26),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactBottomConsole({
    required KioskColors k,
    required bool bagEnabled,
    required double bagPrice,
  }) {
    final empty = _cartList.isEmpty;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: k.panel,
        border: Border(top: BorderSide(color: k.ruleHard)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: KioskHardwareButton(
                  onTap: _openNoBarcodePicker,
                  height: 44,
                  child: Center(
                    child: Text(
                      '无条码商品',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KioskHardwareButton(
                  onTap: _openManualBarcodeDialog,
                  height: 44,
                  child: Center(
                    child: Text(
                      '输入条码',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ),
              if (bagEnabled) ...[
                const SizedBox(width: 8),
                KioskHardwareButton(
                  onTap: _addShoppingBag,
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Center(
                    child: Text(
                      '+袋 ¥${bagPrice.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SplitPriceText(
                  amount: _totalAmount,
                  color: empty ? k.disabledInk : k.ink,
                  integerSize: 34,
                  decimalSize: 18,
                  currencySize: 16,
                ),
              ),
              KioskBrandCta(
                onTap: empty ? null : _processPayment,
                height: 54,
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '去结算',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    SizedBox(width: 8),
                    Icon(Icons.arrow_forward_rounded, size: 20),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _IntegratedCameraSlot extends StatefulWidget {
  final MobileScannerController controller;
  final void Function(BarcodeCapture) onDetect;
  final void Function(Object, StackTrace) onDetectError;

  const _IntegratedCameraSlot({
    required this.controller,
    required this.onDetect,
    required this.onDetectError,
  });

  @override
  State<_IntegratedCameraSlot> createState() => _IntegratedCameraSlotState();
}

class _IntegratedCameraSlotState extends State<_IntegratedCameraSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _laserController;

  @override
  void initState() {
    super.initState();
    _laserController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _laserController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    return Container(
      height: 114,
      decoration: BoxDecoration(
        color: const Color(0xFF0A0A0C),
        borderRadius: BorderRadius.circular(KioskTheme.rMd),
        border: Border.all(color: k.ruleHard),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: widget.controller,
            onDetect: widget.onDetect,
            onDetectError: widget.onDetectError,
            tapToFocus: true,
            fit: BoxFit.cover,
            overlayBuilder: (context, constraints) {
              return StreamBuilder<BarcodeCapture>(
                stream: widget.controller.barcodes,
                builder: (context, snapshot) {
                  if (!snapshot.hasData || snapshot.data == null) {
                    return const SizedBox.shrink();
                  }
                  return IgnorePointer(
                    child: CustomPaint(
                      painter: BarcodeOverlayPainter(
                        capture: snapshot.data!,
                        widgetSize:
                            Size(constraints.maxWidth, constraints.maxHeight),
                      ),
                    ),
                  );
                },
              );
            },
          ),
          // Crisp corner reticle & animated tangerine laser line
          IgnorePointer(
            child: Center(
              child: SizedBox(
                width: 210,
                height: 68,
                child: AnimatedBuilder(
                  animation: _laserController,
                  builder: (context, _) {
                    return CustomPaint(
                      painter: _CameraReticlePainter(
                        progress: _laserController.value,
                        brandColor: k.brand,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            left: 10,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                color: Colors.black.withValues(alpha: 0.55),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(width: 6, height: 6, color: k.brand),
                    const SizedBox(width: 6),
                    Text(
                      'CAM ACTIVE',
                      style: KioskTheme.mono(
                        fontSize: 10,
                        color: Colors.white.withValues(alpha: 0.85),
                        letterSpacing: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraReticlePainter extends CustomPainter {
  final double progress;
  final Color brandColor;

  const _CameraReticlePainter({
    required this.progress,
    required this.brandColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final bracketPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.82)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.square;

    const len = 14.0;
    final w = size.width;
    final h = size.height;

    // 4 corners
    canvas.drawPath(
      Path()
        ..moveTo(0, len)
        ..lineTo(0, 0)
        ..lineTo(len, 0)
        ..moveTo(w - len, 0)
        ..lineTo(w, 0)
        ..lineTo(w, len)
        ..moveTo(0, h - len)
        ..lineTo(0, h)
        ..lineTo(len, h)
        ..moveTo(w - len, h)
        ..lineTo(w, h)
        ..lineTo(w, h - len),
      bracketPaint,
    );

    final y = 6.0 + (h - 12.0) * progress;
    canvas.drawRect(
      Rect.fromLTWH(8, y, w - 16, 2),
      Paint()..color = brandColor,
    );
  }

  @override
  bool shouldRepaint(covariant _CameraReticlePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.brandColor != brandColor;
  }
}
