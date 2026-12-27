import 'dart:async';

import 'package:intl/intl.dart';
import 'package:kiosk/services/kiosk_display_service.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:material_ui/material_ui.dart';

class ScreenSaverController {
  ScreenSaverController._();

  static final List<VoidCallback> _activityListeners = [];
  static final List<VoidCallback> _idleListeners = [];
  static final List<VoidCallback> _pauseListeners = [];

  static int _pauseCount = 0;
  static bool Function()? hasActiveCartCallback;

  static bool get isPaused => _pauseCount > 0;

  static void pause() {
    _pauseCount++;
    _notifyPauseChanged();
  }

  static void resume() {
    if (_pauseCount > 0) {
      _pauseCount--;
    }
    _notifyPauseChanged();
  }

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

  static void _notifyPauseChanged() {
    for (final cb in List<VoidCallback>.from(_pauseListeners)) {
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
  static const int _warningTotalSeconds = 15;

  final SettingsService _settings = SettingsService();

  Timer? _timer;
  Timer? _warningTimer;
  Timer? _clockTimer;

  bool _isActive = false;
  bool _showingWarning = false;
  int _warningSecondsLeft = _warningTotalSeconds;
  DateTime _now = DateTime.now();

  Duration get _effectiveTimeout {
    if (widget.timeout != null) return widget.timeout!;
    try {
      return Duration(minutes: _settings.getIdleTimeoutMinutes());
    } catch (_) {
      return const Duration(minutes: 3);
    }
  }

  bool get _shouldDimBacklight {
    try {
      return _settings.isStandbyDimEnabled();
    } catch (_) {
      return true;
    }
  }

  @override
  void initState() {
    super.initState();
    ScreenSaverController._activityListeners.add(_handleExternalActivity);
    ScreenSaverController._pauseListeners.add(_handlePauseChanged);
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
    _warningTimer?.cancel();
    _clockTimer?.cancel();
    if (_isActive) {
      unawaited(KioskDisplayService.instance.restoreBrightness());
    }
    ScreenSaverController._activityListeners.remove(_handleExternalActivity);
    ScreenSaverController._pauseListeners.remove(_handlePauseChanged);
    SettingsService.configVersion.removeListener(_onConfigChanged);
    super.dispose();
  }

  void _onConfigChanged() {
    if (!mounted) return;
    if (!_isActive && !_showingWarning) {
      _resetTimer();
    } else {
      if (_isActive) {
        if (_shouldDimBacklight) {
          unawaited(KioskDisplayService.instance.dimForStandby());
        } else {
          unawaited(KioskDisplayService.instance.restoreBrightness());
        }
      }
      setState(() {});
    }
  }

  void _handlePauseChanged() {
    if (!mounted) return;
    if (ScreenSaverController.isPaused) {
      _timer?.cancel();
      _warningTimer?.cancel();
      if (_isActive || _showingWarning) {
        unawaited(KioskDisplayService.instance.restoreBrightness());
        setState(() {
          _isActive = false;
          _showingWarning = false;
        });
      }
    } else {
      _resetTimer();
    }
  }

  void _handleExternalActivity() {
    if (!mounted) return;
    if (_isActive) {
      _wakeUp();
    } else if (_showingWarning) {
      _dismissWarningAndContinue();
    } else {
      _resetTimer();
    }
  }

  void _resetTimer() {
    _timer?.cancel();
    if (_isActive || _showingWarning || ScreenSaverController.isPaused) return;

    _timer = Timer(_effectiveTimeout, () {
      if (!mounted || ScreenSaverController.isPaused) return;
      final hasCart = ScreenSaverController.hasActiveCartCallback?.call() ?? false;
      if (hasCart) {
        _startIdleWarning();
      } else {
        _activateScreenSaver(clearCart: false);
      }
    });
  }

  void _startIdleWarning() {
    _warningTimer?.cancel();
    setState(() {
      _showingWarning = true;
      _warningSecondsLeft = _warningTotalSeconds;
    });
    _warningTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_showingWarning || ScreenSaverController.isPaused) {
        timer.cancel();
        return;
      }
      if (_warningSecondsLeft <= 1) {
        timer.cancel();
        _activateScreenSaver(clearCart: true);
      } else {
        setState(() => _warningSecondsLeft--);
      }
    });
  }

  void _dismissWarningAndContinue() {
    _warningTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _showingWarning = false;
    });
    _resetTimer();
  }

  void _activateScreenSaver({required bool clearCart}) {
    _timer?.cancel();
    _warningTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _showingWarning = false;
      _isActive = true;
      _now = DateTime.now();
    });
    if (_shouldDimBacklight) {
      unawaited(KioskDisplayService.instance.dimForStandby());
    }
    if (clearCart) {
      ScreenSaverController._notifyIdle();
    }
  }

  void _wakeUp() {
    if (!_isActive) return;
    unawaited(KioskDisplayService.instance.restoreBrightness());
    setState(() {
      _isActive = false;
    });
    _resetTimer();
  }

  @override
  Widget build(BuildContext context) {
    var storeName = '百惠便利店';
    var kioskId = '01';
    var welcomeMsg = '直接扫描商品条码 · 或轻触屏幕开始结账';
    try {
      storeName = _settings.getStoreName();
      kioskId = _settings.getKioskId();
      final customWelcome = _settings.getWelcomeMessage();
      if (customWelcome.isNotEmpty && customWelcome != '自助结账 · 扫码或触屏开始') {
        welcomeMsg = customWelcome;
      }
    } catch (_) {}

    return Listener(
      onPointerDown: (_) {
        if (!_showingWarning && !_isActive) _resetTimer();
      },
      onPointerHover: (_) {
        if (!_showingWarning && !_isActive) _resetTimer();
      },
      onPointerMove: (_) {
        if (!_showingWarning && !_isActive) _resetTimer();
      },
      child: Stack(
        children: [
          widget.child,
          if (_showingWarning) _buildIdleWarningOverlay(context),
          if (_isActive)
            _buildStandbyScreen(
              context,
              storeName: storeName,
              kioskId: kioskId,
              welcomeMsg: welcomeMsg,
            ),
        ],
      ),
    );
  }

  Widget _buildIdleWarningOverlay(BuildContext context) {
    final k = KioskColors.of(context);
    return Positioned.fill(
      child: Material(
        color: const Color(0x9E09090B),
        child: Center(
          child: Container(
            width: 380,
            margin: const EdgeInsets.all(20),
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '继续结账？',
                        style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                        ),
                      ),
                      Text(
                        '${_warningSecondsLeft}s',
                        style: KioskTheme.mono(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: k.brand,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  height: 52,
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: k.ruleHard)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: KioskHardwareButton(
                          onTap: () => _activateScreenSaver(clearCart: true),
                          height: 52,
                          borderRadius: 0,
                          invertOnPress: true,
                          customBorder: Border(
                            right: BorderSide(color: k.ruleHard),
                          ),
                          child: Center(
                            child: Text(
                              '清空',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: k.ink2,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: KioskBrandCta(
                          onTap: _dismissWarningAndContinue,
                          height: 52,
                          borderRadius: 0,
                          child: const Center(
                            child: Text(
                              '继续',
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
      ),
    );
  }

  /// Static, zero-idle-FPS LCD standby screen paired with eDP backlight dimming.
  Widget _buildStandbyScreen(
    BuildContext context, {
    required String storeName,
    required String kioskId,
    required String welcomeMsg,
  }) {
    final clockStr = DateFormat('HH:mm').format(_now);
    final ctaLabel = (welcomeMsg.isNotEmpty &&
            welcomeMsg != '直接扫描商品条码 · 或轻触屏幕开始结账' &&
            welcomeMsg != '自助结账 · 扫码或触屏开始')
        ? welcomeMsg
        : '开始结账';

    return Positioned.fill(
      child: GestureDetector(
        onTap: _wakeUp,
        onPanDown: (_) => _wakeUp(),
        behavior: HitTestBehavior.opaque,
        child: Material(
          color: const Color(0xFF0E1015),
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF161920), Color(0xFF0E1015)],
              ),
            ),
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 700;
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isWide)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                const KioskBrandLogo(size: 68, forceDark: true),
                                const SizedBox(width: 24),
                                Text(
                                  storeName,
                                  style: const TextStyle(
                                    fontSize: 38,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFF3F4F6),
                                    letterSpacing: 0.8,
                                    height: 1.05,
                                  ),
                                ),
                                Container(
                                  width: 1,
                                  height: 70,
                                  margin: const EdgeInsets.symmetric(horizontal: 32),
                                  color: const Color(0xFF2D323E),
                                ),
                                Text(
                                  clockStr,
                                  style: KioskTheme.mono(
                                    fontSize: 66,
                                    fontWeight: FontWeight.w200,
                                    color: const Color(0xFFF3F4F6),
                                    height: 1.0,
                                    letterSpacing: -1.5,
                                  ),
                                ),
                              ],
                            )
                          else
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const KioskBrandLogo(size: 60, forceDark: true),
                                const SizedBox(height: 16),
                                Text(
                                  clockStr,
                                  style: KioskTheme.mono(
                                    fontSize: 54,
                                    fontWeight: FontWeight.w200,
                                    color: const Color(0xFFF3F4F6),
                                    height: 1.0,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  storeName,
                                  style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFF3F4F6),
                                  ),
                                ),
                              ],
                            ),
                          const SizedBox(height: 40),
                          Container(
                            height: 54,
                            padding: const EdgeInsets.symmetric(horizontal: 32),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF56B1E),
                              borderRadius: BorderRadius.circular(KioskTheme.rLg),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    ctaLabel,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                const Icon(
                                  Icons.arrow_forward_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 28),
                          const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              PaymentBrandBadge(
                                isWechat: true,
                                label: '微信',
                                textColor: Color(0xFF8B93A5),
                                fontSize: 13,
                              ),
                              SizedBox(width: 18),
                              PaymentBrandBadge(
                                isWechat: false,
                                label: '支付宝',
                                textColor: Color(0xFF8B93A5),
                                fontSize: 13,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
