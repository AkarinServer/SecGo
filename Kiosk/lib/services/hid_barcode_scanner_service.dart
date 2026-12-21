import 'package:flutter/services.dart';

/// Pure buffer that accumulates USB HID barcode scanner keystrokes and emits complete barcodes.
class HidBarcodeBuffer {
  HidBarcodeBuffer({
    this.maxInterKeyMs = 120,
    this.minLength = 3,
  });

  final int maxInterKeyMs;
  final int minLength;
  final StringBuffer _buffer = StringBuffer();
  int _lastKeyMs = 0;

  String? feed({
    required String? character,
    required bool isEnter,
    required int nowMs,
  }) {
    if (isEnter) {
      final expired = _lastKeyMs > 0 && (nowMs - _lastKeyMs) > maxInterKeyMs;
      final result = expired ? '' : _buffer.toString().trim();
      _buffer.clear();
      _lastKeyMs = 0;
      if (result.length >= minLength) {
        return result;
      }
      return null;
    }

    if (character == null || character.isEmpty) return null;
    final codeUnit = character.codeUnitAt(0);
    if (codeUnit < 32 || codeUnit == 127) return null;

    if (_lastKeyMs > 0 && (nowMs - _lastKeyMs) > maxInterKeyMs) {
      _buffer.clear();
    }
    _buffer.write(character);
    _lastKeyMs = nowMs;
    return null;
  }

  void clear() {
    _buffer.clear();
    _lastKeyMs = 0;
  }
}

class HidBarcodeScannerService {
  HidBarcodeScannerService({
    required this.onBarcode,
    this.shouldCapture,
    this.onAnyKeyActivity,
  });

  final void Function(String barcode) onBarcode;
  final bool Function()? shouldCapture;
  final VoidCallback? onAnyKeyActivity;

  final HidBarcodeBuffer _buffer = HidBarcodeBuffer();
  bool _attached = false;

  void attach() {
    if (_attached) return;
    _attached = true;
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _buffer.clear();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    onAnyKeyActivity?.call();

    if (shouldCapture != null && !shouldCapture!()) {
      _buffer.clear();
      return false;
    }

    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;

    final code = _buffer.feed(
      character: event.character,
      isEnter: isEnter,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );

    if (code != null) {
      onBarcode(code);
      return true;
    }
    return false;
  }
}
