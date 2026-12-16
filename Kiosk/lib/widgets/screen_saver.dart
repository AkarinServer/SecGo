import 'dart:async';

import 'package:intl/intl.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:material_ui/material_ui.dart';

class ScreenSaverController {
  ScreenSaverController._();

  static final List<VoidCallback> _activityListeners = [];
  static final List<VoidCallback> _idleListeners = [];

  static void notifyActivity() {
    for (final cb in List<VoidCallback>.from(_activityListeners)) {
      cb();
    }
  }

  static void _notifyIdle() {
    for (final cb in List<VoidCallback>.from(_idleListeners)) {
      cb();
    }
  }

  static void addIdleListener(VoidCallback cb) {
    if (!_idleListeners.contains(cb)) {
      _idleListeners.add(cb);
    }
  }

  static void removeIdleListener(VoidCallback cb) {
    _idleListeners.remove(cb);
  }
}

class ScreenSaver extends StatefulWidget {
  final Widget child;
  final Duration? timeout;

  const ScreenSaver({
    super.key,
    required this.child,
    this.timeout,
  });

  @override
  State<ScreenSaver> createState() => _ScreenSaverState();
}

class _ScreenSaverState extends State<ScreenSaver> {
  final SettingsService _settings = SettingsService();
  Timer? _timer;
  Timer? _clockTimer;
  bool _isActive = false;
  DateTime _now = DateTime.now();

  Duration get _effectiveTimeout {
    if (widget.timeout != null) return widget.timeout!;
    try {
      return Duration(minutes: _settings.getIdleTimeoutMinutes());
    } catch (_) {
      return const Duration(minutes: 3);
    }
  }

  @override
  void initState() {
    super.initState();
    ScreenSaverController._activityListeners.add(_handleExternalActivity);
    SettingsService.configVersion.addListener(_onConfigChanged);
    _resetTimer();
    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && _isActive) {
        setState(() => _now = DateTime.now());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _clockTimer?.cancel();
    ScreenSaverController._activityListeners.remove(_handleExternalActivity);
    SettingsService.configVersion.removeListener(_onConfigChanged);
    super.dispose();
  }

  void _onConfigChanged() {
    if (!mounted) return;
    if (!_isActive) {
      _resetTimer();
    } else {
      setState(() {});
    }
  }

  void _handleExternalActivity() {
    if (!mounted) return;
    if (_isActive) {
      _wakeUp();
    } else {
      _resetTimer();
    }
  }

  void _resetTimer() {
    _timer?.cancel();
    if (_isActive) return;

    _timer = Timer(_effectiveTimeout, () {
      if (!mounted) return;
      setState(() {
        _isActive = true;
        _now = DateTime.now();
      });
      ScreenSaverController._notifyIdle();
    });
  }

  void _wakeUp() {
    if (!_isActive) return;
    setState(() {
      _isActive = false;
    });
    _resetTimer();
  }

  @override
  Widget build(BuildContext context) {
    var storeName = 'SecGo';
    var welcomeMsg = '自助结账 · 扫码或触屏开始';
    try {
      storeName = _settings.getStoreName();
      welcomeMsg = _settings.getWelcomeMessage();
    } catch (_) {}

    return Listener(
      onPointerDown: (_) => _resetTimer(),
      onPointerHover: (_) => _resetTimer(),
      onPointerMove: (_) => _resetTimer(),
      child: Stack(
        children: [
          widget.child,
          if (_isActive)
            Positioned.fill(
              child: GestureDetector(
                onTap: _wakeUp,
                onPanDown: (_) => _wakeUp(),
                behavior: HitTestBehavior.opaque,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF141824), Color(0xFF0A0D14)],
                    ),
                  ),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            DateFormat('HH:mm').format(_now),
                            style: const TextStyle(
                              fontSize: 84,
                              fontWeight: FontWeight.w300,
                              color: Colors.white,
                              letterSpacing: 4,
                              decoration: TextDecoration.none,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            storeName,
                            style: const TextStyle(
                              fontSize: 36,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                              decoration: TextDecoration.none,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.qr_code_scanner, color: Colors.white70, size: 24),
                                const SizedBox(width: 12),
                                Text(
                                  welcomeMsg,
                                  style: const TextStyle(
                                    fontSize: 20,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w500,
                                    decoration: TextDecoration.none,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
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
