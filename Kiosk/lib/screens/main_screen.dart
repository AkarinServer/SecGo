import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:intl/intl.dart'; // Add intl for date formatting
import 'package:native_device_orientation/native_device_orientation.dart';
import 'package:kiosk/db/database_helper.dart';
import 'package:kiosk/models/product.dart';
import 'package:kiosk/models/order.dart'
    as model; // Alias to avoid conflict if needed
import 'package:kiosk/screens/payment_screen.dart';
import 'package:kiosk/screens/manual_barcode_dialog.dart';
import 'package:kiosk/screens/pin_input_dialog.dart';
import 'package:kiosk/screens/no_barcode_products_dialog.dart';
import 'package:kiosk/screens/settings_screen.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/config/store_config.dart';
import 'package:kiosk/services/restore_notifier.dart';
import 'package:kiosk/services/android_notification_listener_service.dart';
import 'package:kiosk/services/scanner_keyboard_buffer.dart';
import 'package:kiosk/services/screen_wake_bus.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/services/add_success_sound_service.dart';
import 'package:kiosk/widgets/camera_monitor_badge.dart';
import 'package:permission_handler/permission_handler.dart';

// Helper class for cart items
class CartItem {
  final Product product;
  int quantity;

  CartItem(this.product, {this.quantity = 1});

  double get total => product.price * quantity;
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final DatabaseHelper _db = DatabaseHelper.instance;
  final SettingsService _settingsService = SettingsService();
  final Map<String, CartItem> _cartItems = {}; // Use Map for O(1) lookups
  bool _isProcessing = false;
  bool _isDialogOpen = false;
  bool _cameraBarcodeRecognitionEnabled = true;
  bool _faceWakeupEnabled = true;
  CameraController? _cameraController;
  bool _cameraReady = false;
  bool _isAnalyzingFrame = false;
  DateTime _lastFaceAnalyzeAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastFaceWakeAt = DateTime.fromMillisecondsSinceEpoch(0);
  final Duration _faceAnalyzeInterval = const Duration(milliseconds: 300);
  final Duration _faceWakeCooldown = const Duration(seconds: 10);
  final BarcodeScanner _barcodeScanner = BarcodeScanner(
    formats: const [
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upca,
      BarcodeFormat.upce,
      BarcodeFormat.code128,
      BarcodeFormat.code39,
      BarcodeFormat.code93,
      BarcodeFormat.itf,
      BarcodeFormat.codabar,
      BarcodeFormat.qrCode,
    ],
  );
  final FaceDetector _faceDetector = FaceDetector(
    options: FaceDetectorOptions(
      performanceMode: FaceDetectorMode.fast,
      enableContours: false,
      enableLandmarks: false,
      enableClassification: false,
    ),
  );
  final RestoreNotifier _restoreNotifier = RestoreNotifier.instance;
  final ScreenWakeBus _screenWakeBus = ScreenWakeBus.instance;
  final FocusNode _scannerKeyboardFocusNode = FocusNode(
    debugLabel: 'scannerKeyboardFocus',
  );
  final ScannerKeyboardBuffer _scannerKeyboardBuffer = ScannerKeyboardBuffer(
    minLength: 4,
  );
  final AndroidNotificationListenerService _notificationListenerService =
      AndroidNotificationListenerService();
  final AddSuccessSoundService _addSuccessSoundService =
      AddSuccessSoundService.withDefaultBackend();

  @override
  void initState() {
    super.initState();
    _loadScannerSettings();
    _restoreNotifier.addListener(_handleRestore);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestScannerKeyboardFocus();
      _resumePendingPaymentIfAny();
      _initCameraPipeline();
    });
  }

  @override
  void dispose() {
    final controller = _cameraController;
    if (controller != null) {
      if (controller.value.isStreamingImages) {
        unawaited(controller.stopImageStream());
      }
      unawaited(controller.dispose());
    }
    _barcodeScanner.close();
    _faceDetector.close();
    _scannerKeyboardFocusNode.dispose();
    unawaited(_addSuccessSoundService.dispose());
    _restoreNotifier.removeListener(_handleRestore);
    super.dispose();
  }

  Future<void> _loadScannerSettings() async {
    final barcodeEnabled = _settingsService
        .getCameraBarcodeRecognitionEnabled();
    final faceWakeEnabled = _settingsService.getFaceWakeupEnabled();
    if (!mounted) return;
    setState(() {
      _cameraBarcodeRecognitionEnabled = barcodeEnabled;
      _faceWakeupEnabled = faceWakeEnabled;
    });
  }

  Future<void> _initCameraPipeline() async {
    try {
      final status = await Permission.camera.status;
      if (!status.isGranted) {
        final next = await Permission.camera.request();
        if (!next.isGranted) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('相机权限未授予，无法启用摄像头')));
          }
          return;
        }
      }
      final cameras = await availableCameras();
      if (cameras.isEmpty) return;
      final CameraDescription selected = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        selected,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );
      await controller.initialize();
      await controller.startImageStream(_analyzeFrame);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _cameraController = controller;
        _cameraReady = true;
      });
    } catch (e) {
      debugPrint('Camera init failed: $e');
    }
  }

  Future<void> _analyzeFrame(CameraImage image) async {
    if (!mounted || _isAnalyzingFrame) return;
    if (!_cameraBarcodeRecognitionEnabled && !_faceWakeupEnabled) return;
    final controller = _cameraController;
    if (controller == null) return;

    final inputImage = _buildInputImage(image, controller);
    if (inputImage == null) return;

    _isAnalyzingFrame = true;
    try {
      if (_cameraBarcodeRecognitionEnabled) {
        final barcodes = await _barcodeScanner.processImage(inputImage);
        if (barcodes.isNotEmpty) {
          final raw = barcodes.first.rawValue;
          if (raw != null) {
            await _processBarcodeCode(raw);
          }
        }
      }

      if (_faceWakeupEnabled) {
        final now = DateTime.now();
        if (now.difference(_lastFaceAnalyzeAt) >= _faceAnalyzeInterval) {
          _lastFaceAnalyzeAt = now;
          final faces = await _faceDetector.processImage(inputImage);
          if (faces.isNotEmpty && _canWakeByFace(now)) {
            _lastFaceWakeAt = now;
            _screenWakeBus.requestWake();
          }
        }
      }
    } catch (e) {
      debugPrint('Camera frame analyze failed: $e');
    } finally {
      _isAnalyzingFrame = false;
    }
  }

  bool _canWakeByFace(DateTime now) {
    if (!_faceWakeupEnabled) return false;
    if (_isDialogOpen) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    return now.difference(_lastFaceWakeAt) >= _faceWakeCooldown;
  }

  InputImage? _buildInputImage(CameraImage image, CameraController controller) {
    try {
      final description = controller.description;
      InputImageRotation? rotation;
      if (Platform.isIOS) {
        rotation = InputImageRotationValue.fromRawValue(
          description.sensorOrientation,
        );
      } else if (Platform.isAndroid) {
        const orientationToDegrees = <DeviceOrientation, int>{
          DeviceOrientation.portraitUp: 0,
          DeviceOrientation.landscapeLeft: 90,
          DeviceOrientation.portraitDown: 180,
          DeviceOrientation.landscapeRight: 270,
        };
        final deviceDegrees =
            orientationToDegrees[controller.value.deviceOrientation];
        if (deviceDegrees == null) return null;
        final sensor = description.sensorOrientation;
        final compensated =
            description.lensDirection == CameraLensDirection.front
            ? (sensor + deviceDegrees) % 360
            : (sensor - deviceDegrees + 360) % 360;
        rotation = InputImageRotationValue.fromRawValue(compensated);
      }
      if (rotation == null) return null;
      final format = InputImageFormatValue.fromRawValue(image.format.raw);
      if (format == null) return null;
      if ((Platform.isAndroid && format != InputImageFormat.nv21) ||
          (Platform.isIOS && format != InputImageFormat.bgra8888)) {
        return null;
      }
      if (image.planes.length != 1) return null;
      final plane = image.planes.first;
      final metadata = InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      );
      return InputImage.fromBytes(bytes: plane.bytes, metadata: metadata);
    } catch (e) {
      debugPrint('Build input image failed: $e');
      return null;
    }
  }

  Widget _buildAdaptiveCameraPreview(BoxConstraints constraints) {
    if (!_cameraReady || _cameraController == null) {
      return const ColoredBox(color: Colors.black);
    }

    return NativeDeviceOrientationReader(
      useSensor: true,
      builder: (context) {
        final controller = _cameraController!;
        final sensor = controller.description.sensorOrientation;
        final nativeOrientation = NativeDeviceOrientationReader.orientation(context);

        // 将设备方向转换为度数
        final deviceDegrees = switch (nativeOrientation) {
          NativeDeviceOrientation.portraitUp => 0,
          NativeDeviceOrientation.landscapeRight => 90,
          NativeDeviceOrientation.portraitDown => 180,
          NativeDeviceOrientation.landscapeLeft => 270,
          _ => 0,
        };

        // 计算补偿旋转（前置摄像头需要镜像补偿）
        final isFront = controller.description.lensDirection == CameraLensDirection.front;
        final quarterTurns = isFront
            ? ((sensor + deviceDegrees) ~/ 90) % 4
            : ((sensor - deviceDegrees + 360) ~/ 90) % 4;

        final rotated = quarterTurns.isOdd;
        final aspect = controller.value.aspectRatio;
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;

        double previewWidth = w;
        double previewHeight = w / aspect;

        if (rotated) {
          previewWidth = h * aspect;
          previewHeight = h;
        }

        Widget preview = CameraPreview(controller);
        if (quarterTurns != 0) {
          preview = RotatedBox(quarterTurns: quarterTurns, child: preview);
        }

        return SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: previewWidth,
              height: previewHeight,
              child: preview,
            ),
          ),
        );
      },
    );
  }

  void _requestScannerKeyboardFocus() {
    if (!mounted) return;
    if (!_scannerKeyboardFocusNode.hasFocus) {
      _scannerKeyboardFocusNode.requestFocus();
    }
  }

  double get _totalAmount =>
      _cartItems.values.fold(0, (sum, item) => sum + item.total);
  int get _totalItems =>
      _cartItems.values.fold(0, (sum, item) => sum + item.quantity);

  void _addToCart(Product product) {
    setState(() {
      if (_cartItems.containsKey(product.barcode)) {
        _cartItems[product.barcode]!.quantity++;
      } else {
        _cartItems[product.barcode] = CartItem(product);
      }
    });
  }

  void _handleAddSuccess(
    Product product, {
    bool showSnackBar = false,
    Duration? snackBarDuration,
  }) {
    _addToCart(product);
    unawaited(_addSuccessSoundService.play());
    if (!showSnackBar || !mounted) return;
    final l10n = AppLocalizations.of(context)!;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.addedProduct(product.name)),
        duration: snackBarDuration ?? const Duration(milliseconds: 1000),
      ),
    );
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
  }

  void _clearCart() {
    setState(() {
      _cartItems.clear();
    });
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

    _isDialogOpen = true;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PinInputDialog(expectedPin: expected),
    );
    _isDialogOpen = false;
    _requestScannerKeyboardFocus();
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
    final paid =
        order.alipayNotifyCheckedAmount || order.wechatNotifyCheckedAmount;
    if (paid) {
      await _settingsService.setPendingPaymentOrderId(null);
      return;
    }
    final checkoutTimeMs =
        order.alipayCheckoutTimeMs ??
        order.wechatCheckoutTimeMs ??
        order.timestamp;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - checkoutTimeMs > const Duration(minutes: 30).inMilliseconds) {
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
            navigator.popUntil((route) => route.isFirst);
          },
        ),
      ),
    );
  }

  Future<void> _openNoBarcodePicker() async {
    _isDialogOpen = true;
    await showDialog<void>(
      context: context,
      builder: (context) {
        return NoBarcodeProductsDialog(
          onAdd: (product) {
            _handleAddSuccess(product, showSnackBar: true);
          },
        );
      },
    );
    _isDialogOpen = false;
    _requestScannerKeyboardFocus();
  }

  Future<void> _processBarcodeCode(String rawCode) async {
    // Only process logic if not already processing
    if (_isProcessing) return;
    final code = rawCode.trim();
    if (code.length < 4) return;

    debugPrint('Detected barcode: $code');
    setState(() => _isProcessing = true);
    final product = await _db.getProduct(code);
    if (product != null) {
      _handleAddSuccess(product, showSnackBar: true);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.productNotFound(code)),
        ),
      );
    }

    await Future.delayed(const Duration(milliseconds: 300));
    if (mounted) {
      setState(() => _isProcessing = false);
    }
  }

  KeyEventResult _handleScannerKeyboardEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_isDialogOpen || !mounted) return KeyEventResult.ignored;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return KeyEventResult.ignored;

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (isEnter) {
      final code = _scannerKeyboardBuffer.commit();
      if (code != null) {
        unawaited(_processBarcodeCode(code));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    _scannerKeyboardBuffer.pushCharacter(event.character);
    return KeyEventResult.ignored;
  }

  Future<void> _processPayment() async {
    if (_cartItems.isEmpty) return;
    if (_isProcessing) return;
    _isProcessing = true;
    final checkoutTimeMs = DateTime.now().millisecondsSinceEpoch;
    final order = model.Order(
      id: checkoutTimeMs.toString(),
      items: _cartItems.values
          .map(
            (item) => model.OrderItem(
              barcode: item.product.barcode,
              name: item.product.name,
              price: item.product.price,
              quantity: item.quantity,
            ),
          )
          .toList(),
      totalAmount: _totalAmount,
      timestamp: checkoutTimeMs,
      alipayCheckoutTimeMs: checkoutTimeMs,
      wechatCheckoutTimeMs: checkoutTimeMs,
    );

    var autoConfirmEnabled = false;
    var baselineKeys = <String>{};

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
              const SnackBar(
                content: Text('Enable notification access, then tap Retry.'),
              ),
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
        final alipaySnapshot = await _notificationListenerService
            .getActiveAlipayNotificationsSnapshot();
        for (final n in alipaySnapshot) {
          final key = n['key'];
          final postTime = n['postTime'];
          final packageName = n['package'];
          if (packageName is! String || packageName.isEmpty) continue;
          if (key is! String || key.isEmpty) continue;
          if (postTime is int && postTime > checkoutTimeMs) continue;
          baselineKeys.add('$packageName|$key');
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
          baselineKeys.add('$packageName|$key');
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Auto confirmation unavailable. Manual confirmation required.',
            ),
          ),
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
            navigator.pop();
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final storeName = StoreConfig.storeName;
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;

    // Formatting currency
    final currencyFormat = NumberFormat.currency(
      symbol: '¥',
    ); // Or '$' based on locale

    return Scaffold(
      body: Focus(
        autofocus: true,
        focusNode: _scannerKeyboardFocusNode,
        onKeyEvent: _handleScannerKeyboardEvent,
        child: Stack(
          children: [
            // Layer 1: Main UI
            Column(
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  color: Colors.red, // Brand color from image
                  child: SafeArea(
                    bottom: false,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            Text(
                              storeName,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 20),
                            Text(
                              l10n.kioskIdLabel('0000'), // Placeholder ID
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.8),
                              ),
                            ),
                            const SizedBox(width: 20),
                            Text(
                              DateFormat('HH:mm').format(DateTime.now()),
                              style: const TextStyle(color: Colors.white),
                            ),
                          ],
                        ),
                        TextButton(
                          onPressed: _clearCart,
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            shape: const StadiumBorder(
                              side: BorderSide(color: Colors.white),
                            ),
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
                          child: Text(
                            l10n.emptyCart,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              color: Colors.grey,
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(16),
                          itemCount: _cartItems.length,
                          separatorBuilder: (_, __) => const Divider(),
                          itemBuilder: (context, index) {
                            final item = _cartItems.values.elementAt(index);
                            return Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(8),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.05),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.product.name,
                                          style: const TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          "${l10n.unit}${currencyFormat.format(item.product.price)}",
                                          style: TextStyle(
                                            color: Colors.grey[600],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  // Quantity Controls
                                  Container(
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: Colors.grey[300]!,
                                      ),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Row(
                                      children: [
                                        IconButton(
                                          icon: const Icon(
                                            Icons.remove,
                                            size: 16,
                                          ),
                                          onPressed: () => _removeFromCart(
                                            item.product.barcode,
                                          ),
                                        ),
                                        Text(
                                          "${item.quantity}",
                                          style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.add, size: 16),
                                          onPressed: () =>
                                              _handleAddSuccess(item.product),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 20),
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
                                ],
                              ),
                            );
                          },
                        ),
                ),

                // Footer
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.1),
                        blurRadius: 10,
                        offset: const Offset(0, -5),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      // Left Actions
                      Row(
                        children: [
                          TextButton.icon(
                            onPressed: () async {
                              _isDialogOpen = true;
                              final product = await showDialog<Product>(
                                context: context,
                                builder: (context) =>
                                    const ManualBarcodeDialog(),
                              );
                              _isDialogOpen = false;
                              _requestScannerKeyboardFocus();
                              if (product != null) {
                                _handleAddSuccess(product);
                              }
                            },
                            icon: const Icon(
                              Icons.keyboard,
                              color: Colors.grey,
                            ),
                            label: Text(
                              l10n.inputBarcode,
                              style: const TextStyle(color: Colors.grey),
                            ),
                          ),
                          const SizedBox(width: 16),
                          TextButton.icon(
                            onPressed: _openNoBarcodePicker,
                            icon: const Icon(
                              Icons.grid_view,
                              color: Colors.grey,
                            ),
                            label: Text(
                              l10n.noBarcodeItem,
                              style: const TextStyle(color: Colors.grey),
                            ),
                          ),
                          // Settings Button (Hidden access)
                          IconButton(
                            icon: const Icon(
                              Icons.settings,
                              color: Colors.grey,
                            ),
                            onPressed: () async {
                              final navigator = Navigator.of(context);
                              final ok = await _confirmAdminPin();
                              if (!ok || !mounted) return;
                              final result = await navigator.push(
                                MaterialPageRoute(
                                  builder: (_) => const SettingsScreen(),
                                ),
                              );
                              if (!mounted) return;
                              await _loadScannerSettings();
                              _requestScannerKeyboardFocus();
                              if (result == 'reset') {
                                _clearCart();
                                setState(() => _isProcessing = false);
                              }
                            },
                          ),
                        ],
                      ),
                      const Spacer(),
                      // Right Actions
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            l10n.totalWithAmount(
                              currencyFormat.format(_totalAmount),
                            ),
                            style: const TextStyle(
                              fontSize: 16,
                              color: Colors.red,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            l10n.itemsCount(_totalItems),
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 20),
                      ElevatedButton(
                        onPressed: _cartItems.isEmpty ? null : _processPayment,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 40,
                            vertical: 20,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30),
                          ),
                        ),
                        child: Text(
                          l10n.checkout,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Layer 2: Camera Overlay (Suspension at bottom-left)
            Positioned(
              left: 20,
              bottom: 100, // Above the footer
              child: Container(
                width: isLandscape ? 200 : 150,
                height: isLandscape ? 150 : 200,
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
                  child: LayoutBuilder(
                    builder: (context, constraints) => Stack(
                      fit: StackFit.expand,
                      children: [
                        _buildAdaptiveCameraPreview(constraints),
                        if (_faceWakeupEnabled)
                          const IgnorePointer(child: CameraMonitorBadge()),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
