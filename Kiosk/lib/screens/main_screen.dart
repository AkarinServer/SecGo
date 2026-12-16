import 'dart:async';
import 'dart:io';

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
import 'package:kiosk/services/restore_notifier.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class CartItem {
  final Product product;
  int quantity;

  CartItem(this.product, {this.quantity = 1});

  double get total => product.price * quantity;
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
      ..color = Colors.green
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0;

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
  final Map<String, CartItem> _cartItems = {};
  final ScrollController _cartScrollController = ScrollController();
  final RestoreNotifier _restoreNotifier = RestoreNotifier.instance;
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();

  bool _isProcessing = false;
  String? _highlightedBarcode;
  Timer? _highlightTimer;
  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  MobileScannerController? _scannerController;
  late final HidBarcodeScannerService _hidScanner;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restoreNotifier.addListener(_handleRestore);
    SettingsService.configVersion.addListener(_handleConfigChanged);
    ScreenSaverController.addIdleListener(_handleIdleAutoClear);

    _hidScanner = HidBarcodeScannerService(
      onBarcode: (code) => unawaited(_processScannedBarcode(code, delayAfter: false)),
      onAnyKeyActivity: ScreenSaverController.notifyActivity,
      shouldCapture: () {
        if (!mounted) return false;
        if (_settingsService.getScanMode() != KioskScanMode.usbHid) return false;
        final route = ModalRoute.of(context);
        return route?.isCurrent ?? false;
      },
    );
    _hidScanner.attach();

    _reconcileCameraController();

    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now());
      }
    });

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
    _highlightTimer?.cancel();
    _cartScrollController.dispose();
    _restoreNotifier.removeListener(_handleRestore);
    SettingsService.configVersion.removeListener(_handleConfigChanged);
    ScreenSaverController.removeIdleListener(_handleIdleAutoClear);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncOtaKioskState(isForeground: state == AppLifecycleState.resumed);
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
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent != true) return;
    if (_cartItems.isNotEmpty) {
      _clearCart();
    }
  }

  void _syncOtaKioskState({bool? isForeground}) {
    OtaSupervisorService.instance.updateKioskState(
      cartEmpty: _cartItems.isEmpty,
      hasPendingPayment: _settingsService.getPendingPaymentOrderId() != null,
      isForeground: isForeground,
    );
  }

  double get _totalAmount => _cartItems.values.fold(0, (sum, item) => sum + item.total);
  int get _totalItems => _cartItems.values.fold(0, (sum, item) => sum + item.quantity);

  void _addToCart(Product product, {bool playSound = false}) {
    final isNew = !_cartItems.containsKey(product.barcode);
    setState(() {
      if (_cartItems.containsKey(product.barcode)) {
        _cartItems[product.barcode]!.quantity++;
      } else {
        _cartItems[product.barcode] = CartItem(product);
      }
      _highlightedBarcode = product.barcode;
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted && _highlightedBarcode == product.barcode) {
        setState(() => _highlightedBarcode = null);
      }
    });

    if (playSound) {
      unawaited(KioskAudioService.instance.playScanSuccess());
    }

    if (isNew) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_cartScrollController.hasClients) {
          _cartScrollController.animateTo(
            _cartScrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
        }
      });
    }

    _syncOtaKioskState();
  }

  void _removeFromCart(String barcode) {
    setState(() {
      if (_cartItems.containsKey(barcode)) {
        if (_cartItems[barcode]!.quantity > 1) {
          _cartItems[barcode]!.quantity--;
        } else {
          _cartItems.remove(barcode);
        }
      }
    });
    _syncOtaKioskState();
  }

  void _removeLineFromCart(String barcode) {
    setState(() {
      _cartItems.remove(barcode);
    });
    _syncOtaKioskState();
  }

  void _clearCart() {
    setState(() {
      _cartItems.clear();
    });
    _syncOtaKioskState();
  }

  void _clearCartWithUndo() {
    if (_cartItems.isEmpty) return;
    final backup = {
      for (final e in _cartItems.entries)
        e.key: CartItem(e.value.product, quantity: e.value.quantity),
    };
    _clearCart();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已清空购物车'),
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              if (!mounted) return;
              setState(() {
                _cartItems
                  ..clear()
                  ..addAll(backup);
              });
              _syncOtaKioskState();
            },
          ),
        ),
      );
  }

  void _addShoppingBag() {
    final price = _settingsService.getBagPrice();
    final bag = Product(
      barcode: _shoppingBagBarcode,
      name: '购物袋',
      price: price,
      lastUpdated: DateTime.now().millisecondsSinceEpoch,
      type: '包装',
    );
    _addToCart(bag, playSound: true);
  }

  void _handleRestore() {
    if (!mounted) return;
    _clearCart();
    final l10n = AppLocalizations.of(context)!;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.restoreComplete),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<bool> _confirmAdminPin() async {
    final expected = _settingsService.getPin();
    if (expected == null || expected.isEmpty) return true;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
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
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final initialQuantities = {
      for (final entry in _cartItems.entries) entry.key: entry.value.quantity,
    };
    await showDialog<void>(
      context: context,
      builder: (context) {
        return NoBarcodeProductsDialog(
          initialQuantities: initialQuantities,
          onAdd: (product) {
            _addToCart(product, playSound: true);
            messenger
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(l10n.addedProduct(product.name)),
                  duration: const Duration(milliseconds: 800),
                ),
              );
          },
        );
      },
    );
  }

  Future<void> _handleBarcodeDetect(BarcodeCapture capture) async {
    if (_isProcessing) return;
    final List<Barcode> barcodes = capture.barcodes;
    if (barcodes.isNotEmpty && barcodes.first.rawValue != null) {
      await _processScannedBarcode(barcodes.first.rawValue!, delayAfter: true);
    }
  }

  Future<void> _processScannedBarcode(String rawCode, {required bool delayAfter}) async {
    final code = rawCode.trim();
    if (code.isEmpty || _isProcessing) return;

    setState(() => _isProcessing = true);
    try {
      final product = await _db.getProduct(code);
      if (product != null) {
        _addToCart(product, playSound: true);
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(AppLocalizations.of(context)!.addedProduct(product.name)),
                duration: const Duration(milliseconds: 900),
              ),
            );
        }
      } else {
        unawaited(KioskAudioService.instance.playScanError());
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(AppLocalizations.of(context)!.productNotFound(code)),
                backgroundColor: Colors.red.shade700,
              ),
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.scanError(error))),
      );
    }
  }

  Future<void> _processPayment() async {
    if (_cartItems.isEmpty) return;
    if (_isProcessing) return;
    _isProcessing = true;
    final checkoutTimeMs = DateTime.now().millisecondsSinceEpoch;
    final order = model.Order(
      id: checkoutTimeMs.toString(),
      items: _cartItems.values
          .map((item) => model.OrderItem(
                barcode: item.product.barcode,
                name: item.product.name,
                price: item.product.price,
                quantity: item.quantity,
                costPrice: item.product.costPrice,
              ))
          .toList(),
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
                'Auto-confirm requires Notification Access. Enable it to confirm payment automatically.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, 'continue'),
                  child: Text(l10n.confirm),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, 'open'),
                  child: const Text('Open Settings'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, 'retry'),
                  child: const Text('Retry'),
                ),
              ],
            );
          },
        );

        if (action == 'open') {
          await _notificationListenerService.openSettings();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Enable notification access, then tap Retry.')),
            );
          }
          autoConfirmEnabled = await _notificationListenerService.isEnabled();
        } else if (action == 'retry') {
          autoConfirmEnabled = await _notificationListenerService.isEnabled();
        } else {
          autoConfirmEnabled = false;
        }
      }

      if (autoConfirmEnabled) {
        final alipaySnapshot =
            await _notificationListenerService.getActiveAlipayNotificationsSnapshot();
        for (final n in alipaySnapshot) {
          final key = n['key'];
          final postTime = n['postTime'];
          final packageName = n['package'];
          if (packageName is! String || packageName.isEmpty) continue;
          if (key is! String || key.isEmpty) continue;
          if (postTime is int && postTime > checkoutTimeMs) continue;
          baselineKeys.add('$packageName|$key');
        }
        final wechatSnapshot =
            await _notificationListenerService.getActiveWechatNotificationsSnapshot();
        for (final n in wechatSnapshot) {
          final key = n['key'];
          final postTime = n['postTime'];
          final packageName = n['package'];
          if (packageName is! String || packageName.isEmpty) continue;
          if (key is! String || key.isEmpty) continue;
          if (postTime is int && postTime > checkoutTimeMs) continue;
          baselineKeys.add('$packageName|$key');
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Auto confirmation unavailable. Manual confirmation required.')),
        );
      }
    }

    try {
      await _db.insertOrder(order);
    } catch (e) {
      debugPrint('Failed to save order: $e');
    }
    _isProcessing = false;

    if (!mounted) return;
    await _settingsService.setPendingPaymentOrderId(order.id);
    _syncOtaKioskState();
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentScreen(
          totalAmount: _totalAmount,
          orderId: order.id,
          checkoutTimeMs: checkoutTimeMs,
          baselineKeys: baselineKeys.toList(),
          autoConfirmEnabled: autoConfirmEnabled,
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
    ).then((_) {
      if (mounted) _syncOtaKioskState();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final storeName = _settingsService.getStoreName();
    final kioskId = _settingsService.getKioskId();
    final scanMode = _settingsService.getScanMode();
    final bagEnabled = _settingsService.isBagEnabled();
    final bagPrice = _settingsService.getBagPrice();
    final currencyFormat = NumberFormat.currency(symbol: '¥');

    return Scaffold(
      body: Stack(
        children: [
          Column(
            children: [
              // Header
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                color: Colors.red.shade700,
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Text(
                            storeName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Text(
                            l10n.kioskIdLabel(kioskId),
                            style: TextStyle(color: Colors.white.withValues(alpha: 0.85)),
                          ),
                          const SizedBox(width: 16),
                          Text(
                            DateFormat('HH:mm').format(_now),
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  scanMode == KioskScanMode.usbHid
                                      ? Icons.barcode_reader
                                      : scanMode == KioskScanMode.camera
                                          ? Icons.camera_alt_outlined
                                          : Icons.touch_app_outlined,
                                  color: Colors.white,
                                  size: 15,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  scanMode == KioskScanMode.usbHid
                                      ? '扫码枪就绪'
                                      : scanMode == KioskScanMode.camera
                                          ? '摄像头扫码'
                                          : '触屏点选',
                                  style: const TextStyle(color: Colors.white, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      TextButton(
                        onPressed: _cartItems.isEmpty ? null : _clearCartWithUndo,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          shape: const StadiumBorder(side: BorderSide(color: Colors.white70)),
                        ),
                        child: Text(l10n.clearCart),
                      ),
                    ],
                  ),
                ),
              ),

              // Body: Cart List
              Expanded(
                child: _cartItems.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.shopping_cart_outlined,
                              size: 64,
                              color: colors.onSurfaceVariant.withValues(alpha: 0.5),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              l10n.emptyCart,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              scanMode == KioskScanMode.usbHid
                                  ? '请使用扫码枪扫描商品条码，或点击下方选择无条码商品'
                                  : _settingsService.getWelcomeMessage(),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        controller: _cartScrollController,
                        padding: EdgeInsets.fromLTRB(
                          16,
                          16,
                          16,
                          scanMode == KioskScanMode.camera ? 180 : 16,
                        ),
                        itemCount: _cartItems.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final item = _cartItems.values.elementAt(index);
                          final isHighlighted = _highlightedBarcode == item.product.barcode;
                          return Dismissible(
                            key: ValueKey('cart_${item.product.barcode}'),
                            direction: DismissDirection.endToStart,
                            onDismissed: (_) => _removeLineFromCart(item.product.barcode),
                            background: Container(
                              alignment: Alignment.centerRight,
                              padding: const EdgeInsets.symmetric(horizontal: 24),
                              decoration: BoxDecoration(
                                color: Colors.red.shade600,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(Icons.delete_outline, color: Colors.white, size: 28),
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 300),
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: isHighlighted
                                    ? Colors.green.withValues(alpha: 0.16)
                                    : colors.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isHighlighted ? Colors.green : colors.outlineVariant,
                                  width: isHighlighted ? 2 : 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.product.name,
                                          style: TextStyle(
                                            fontSize: 19,
                                            fontWeight: FontWeight.bold,
                                            color: colors.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '${l10n.unit}${currencyFormat.format(item.product.price)}'
                                          '${item.product.size != null && item.product.size!.isNotEmpty ? " · ${item.product.size}" : ""}',
                                          style: TextStyle(color: colors.onSurfaceVariant),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Container(
                                    decoration: BoxDecoration(
                                      color: colors.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(22),
                                    ),
                                    child: Row(
                                      children: [
                                        IconButton(
                                          icon: const Icon(Icons.remove, size: 18),
                                          onPressed: () => _removeFromCart(item.product.barcode),
                                        ),
                                        Text(
                                          '${item.quantity}',
                                          style: TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.bold,
                                            color: colors.onSurface,
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.add, size: 18),
                                          onPressed: () => _addToCart(item.product),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  SizedBox(
                                    width: 100,
                                    child: Text(
                                      currencyFormat.format(item.total),
                                      textAlign: TextAlign.right,
                                      style: const TextStyle(
                                        fontSize: 20,
                                        color: Colors.red,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  IconButton(
                                    icon: Icon(
                                      Icons.delete_outline,
                                      color: colors.onSurfaceVariant,
                                    ),
                                    tooltip: '移除该商品',
                                    onPressed: () => _removeLineFromCart(item.product.barcode),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),

              // Footer
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  border: Border(top: BorderSide(color: colors.outlineVariant)),
                ),
                child: Row(
                  children: [
                    Row(
                      children: [
                        TextButton.icon(
                          onPressed: () async {
                            final product = await showDialog<Product>(
                              context: context,
                              builder: (context) => const ManualBarcodeDialog(),
                            );
                            if (product != null) {
                              _addToCart(product, playSound: true);
                            }
                          },
                          icon: Icon(Icons.keyboard, color: colors.onSurfaceVariant),
                          label: Text(
                            l10n.inputBarcode,
                            style: TextStyle(color: colors.onSurface),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: _openNoBarcodePicker,
                          icon: Icon(Icons.grid_view, color: colors.onSurfaceVariant),
                          label: Text(
                            l10n.noBarcodeItem,
                            style: TextStyle(color: colors.onSurface),
                          ),
                        ),
                        if (bagEnabled) ...[
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _addShoppingBag,
                            icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                            label: Text('+ 购物袋 ${currencyFormat.format(bagPrice)}'),
                          ),
                        ],
                        const SizedBox(width: 4),
                        IconButton(
                          icon: Icon(Icons.settings, color: colors.onSurfaceVariant),
                          onPressed: () async {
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
                          },
                        ),
                      ],
                    ),
                    const Spacer(),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.totalWithAmount(currencyFormat.format(_totalAmount)),
                          style: const TextStyle(
                            fontSize: 20,
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          l10n.itemsCount(_totalItems),
                          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
                        ),
                      ],
                    ),
                    const SizedBox(width: 18),
                    ElevatedButton(
                      onPressed: _cartItems.isEmpty ? null : _processPayment,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red.shade700,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 38, vertical: 18),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
                      ),
                      child: Text(
                        l10n.checkout,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          // Layer 2: Camera Overlay ONLY when scanMode == camera
          if (scanMode == KioskScanMode.camera && _scannerController != null)
            Positioned(
              left: 20,
              bottom: 100,
              child: Container(
                width: 200,
                height: 150,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: MobileScanner(
                    controller: _scannerController!,
                    onDetect: _handleBarcodeDetect,
                    onDetectError: _handleBarcodeError,
                    tapToFocus: true,
                    fit: BoxFit.cover,
                    overlayBuilder: (context, constraints) {
                      return StreamBuilder<BarcodeCapture>(
                        stream: _scannerController!.barcodes,
                        builder: (context, snapshot) {
                          if (!snapshot.hasData || snapshot.data == null) {
                            return const SizedBox();
                          }
                          return IgnorePointer(
                            child: CustomPaint(
                              painter: BarcodeOverlayPainter(
                                capture: snapshot.data!,
                                widgetSize: Size(constraints.maxWidth, constraints.maxHeight),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
