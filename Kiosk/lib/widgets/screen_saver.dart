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
            width: 460,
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
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                  decoration: BoxDecoration(
                    color: k.panel,
                    border: Border(bottom: BorderSide(color: k.line)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'IDLE TIMEOUT · 闲置提示',
                        style: KioskTheme.mono(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: k.ink2,
                          letterSpacing: 1.8,
                        ),
                      ),
                      Text(
                        '${_warningSecondsLeft}s',
                        style: KioskTheme.mono(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: k.brand,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '您还在继续结账吗？',
                        style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                        ),
                      ),
                      const SizedBox(height: 8),
                      RichText(
                        text: TextSpan(
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.6,
                            color: k.ink2,
                          ),
                          children: [
                            const TextSpan(text: '若无操作，系统将在 '),
                            TextSpan(
                              text: '$_warningSecondsLeft 秒',
                              style: KioskTheme.mono(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: k.brand,
                              ),
                            ),
                            const TextSpan(text: ' 后自动清空清单并进入待机屏保。'),
                          ],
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
                          onTap: () => _activateScreenSaver(clearCart: true),
                          height: 54,
                          borderRadius: 0,
                          invertOnPress: true,
                          customBorder: Border(
                            right: BorderSide(color: k.ruleHard),
                          ),
                          child: Center(
                            child: Text(
                              '清空并待机',
                              style: TextStyle(
                                fontSize: 14,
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
                          height: 54,
                          borderRadius: 0,
                          child: const Center(
                            child: Text(
                              '继续结账',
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
    final storeEn = deriveStoreEnglishSubtitle(storeName);
    final cornerTag = deriveStoreCornerTag(storeName);
    final clockStr = DateFormat('HH:mm').format(_now);

    return Positioned.fill(
      child: GestureDetector(
        onTap: _wakeUp,
        onPanDown: (_) => _wakeUp(),
        behavior: HitTestBehavior.opaque,
        child: Material(
          color: const Color(0xFF121419),
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF171A21), Color(0xFF101217)],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Top quiet industrial annotations
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          cornerTag,
                          style: KioskTheme.mono(
                            fontSize: 11,
                            color: const Color(0xFF6B7280),
                            letterSpacing: 2.2,
                          ),
                        ),
                        Text(
                          'DAILY SUPPLY',
                          style: KioskTheme.mono(
                            fontSize: 11,
                            color: const Color(0xFF6B7280),
                            letterSpacing: 2.2,
                          ),
                        ),
                      ],
                    ),

                    // Center hero composition (zero continuous animation -> idle RK3399 CPU/GPU)
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isWide = constraints.maxWidth >= 700;
                          return Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isWide)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.center,
                                    children: [
                                      const KioskBrandLogo(size: 84, forceDark: true),
                                      const SizedBox(width: 28),
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            storeName,
                                            style: const TextStyle(
                                              fontSize: 44,
                                              fontWeight: FontWeight.w700,
                                              color: Color(0xFFF3F4F6),
                                              letterSpacing: 1.5,
                                              height: 1.05,
                                            ),
                                          ),
                                          const SizedBox(height: 10),
                                          Text(
                                            storeEn,
                                            style: KioskTheme.mono(
                                              fontSize: 13,
                                              color: const Color(0xFF9CA3AF),
                                              letterSpacing: 3.2,
                                            ),
                                          ),
                                          const SizedBox(height: 14),
                                          _staticStandbyDots(),
                                        ],
                                      ),
                                      Container(
                                        width: 1,
                                        height: 80,
                                        margin: const EdgeInsets.symmetric(horizontal: 32),
                                        color: const Color(0xFF2E333E),
                                      ),
                                      Text(
                                        clockStr,
                                        style: KioskTheme.mono(
                                          fontSize: 68,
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
                                      const KioskBrandLogo(size: 64, forceDark: true),
                                      const SizedBox(height: 16),
                                      Text(
                                        clockStr,
                                        style: KioskTheme.mono(
                                          fontSize: 56,
                                          fontWeight: FontWeight.w200,
                                          color: const Color(0xFFF3F4F6),
                                          height: 1.0,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        storeName,
                                        style: const TextStyle(
                                          fontSize: 30,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFFF3F4F6),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      _staticStandbyDots(),
                                    ],
                                  ),
                                const SizedBox(height: 36),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 30,
                                    vertical: 16,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF56B1E),
                                    borderRadius: BorderRadius.circular(KioskTheme.rLg),
                                    border: Border(
                                      top: BorderSide(
                                        color: Colors.white.withValues(alpha: 0.2),
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          welcomeMsg,
                                          style: const TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      const Icon(
                                        Icons.arrow_forward_rounded,
                                        color: Colors.white,
                                        size: 22,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 22),
                                const Wrap(
                                  spacing: 16,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    PaymentBrandBadge(
                                      isWechat: true,
                                      label: '微信支付',
                                      textColor: Color(0xFF9CA3AF),
                                      fontSize: 13,
                                    ),
                                    Text('·', style: TextStyle(color: Color(0xFF525866))),
                                    PaymentBrandBadge(
                                      isWechat: false,
                                      label: '支付宝',
                                      textColor: Color(0xFF9CA3AF),
                                      fontSize: 13,
                                    ),
                                    Text('·', style: TextStyle(color: Color(0xFF525866))),
                                    Text(
                                      '无条码自助点选',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: Color(0xFF9CA3AF),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),

                    // Bottom quiet annotations
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          '自助便利补给',
                          style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 2.0,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                        Text(
                          'UNIT $kioskId +',
                          style: KioskTheme.mono(
                            fontSize: 11,
                            color: const Color(0xFF6B7280),
                            letterSpacing: 2.0,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _staticStandbyDots() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 5,
          height: 5,
          decoration: BoxDecoration(
            color: const Color(0xFFF56B1E),
            borderRadius: BorderRadius.circular(1),
          ),
        ),
        for (var i = 0; i < 3; i++) ...[
          const SizedBox(width: 5),
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: const Color(0xFF4B5563),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        ],
      ],
    );
  }
}
