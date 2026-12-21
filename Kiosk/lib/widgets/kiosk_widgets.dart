import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:material_ui/material_ui.dart';

/// 3-Block Modular Brand Mark (matches the device boot animation & V5 identity).
class KioskBrandLogo extends StatelessWidget {
  final double size;
  final bool forceDark;

  const KioskBrandLogo({
    super.key,
    this.size = 30,
    this.forceDark = false,
  });

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final dark = forceDark || k.isDark;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _BrandLogoPainter(dark: dark),
      ),
    );
  }
}

class _BrandLogoPainter extends CustomPainter {
  final bool dark;

  const _BrandLogoPainter({required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 100.0;
    final r = Radius.circular(8.0 * s);

    final c1 = dark ? const Color(0xFFFAFAFA) : const Color(0xFF161618);
    final c2 = dark ? const Color(0xFFE4E4E7) : const Color(0xFF27272B);

    // Left tall vertical block
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(6 * s, 6 * s, 40 * s, 88 * s), r),
      Paint()..color = c1,
    );

    // Top-right square block
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(54 * s, 6 * s, 40 * s, 40 * s), r),
      Paint()..color = c2,
    );

    // Bottom-right warm tangerine-orange gradient block
    final orangeRect = Rect.fromLTWH(54 * s, 54 * s, 40 * s, 40 * s);
    final orangePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFFF822E), Color(0xFFE5580C)],
      ).createShader(orangeRect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(orangeRect, r),
      orangePaint,
    );
  }

  @override
  bool shouldRepaint(covariant _BrandLogoPainter oldDelegate) {
    return oldDelegate.dark != dark;
  }
}

/// Boot animation's 4-dot rhythmic indicator (crisp tiny 5x5 squares).
class RhythmicFourDots extends StatefulWidget {
  final Color? inactiveColor;
  final Color? activeColor;

  const RhythmicFourDots({
    super.key,
    this.inactiveColor,
    this.activeColor,
  });

  @override
  State<RhythmicFourDots> createState() => _RhythmicFourDotsState();
}

class _RhythmicFourDotsState extends State<RhythmicFourDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _dotIntensity(double t, int idx) {
    final center = 0.17 + idx * 0.25;
    final dist = (t - center).abs();
    if (dist > 0.12) return 0.0;
    return 1.0 - (dist / 0.12);
  }

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final base = widget.inactiveColor ?? k.ink3;
    final hi = widget.activeColor ?? k.brand;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 4; i++) ...[
              if (i > 0) const SizedBox(width: 5),
              Builder(
                builder: (_) {
                  final w = _dotIntensity(t, i);
                  final color = Color.lerp(base.withValues(alpha: 0.22), hi, w)!;
                  return Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(1),
                    ),
                  );
                },
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Architectural split price display: ¥ + bold integer + muted .dd decimal.
class SplitPriceText extends StatelessWidget {
  final double amount;
  final double integerSize;
  final double decimalSize;
  final double currencySize;
  final Color color;

  const SplitPriceText({
    super.key,
    required this.amount,
    required this.color,
    this.integerSize = 46,
    this.decimalSize = 23,
    this.currencySize = 21,
  });

  @override
  Widget build(BuildContext context) {
    final fixed = amount.toStringAsFixed(2);
    final parts = fixed.split('.');
    final intPart = parts[0];
    final decPart = parts.length > 1 ? parts[1] : '00';

    return RichText(
      textScaler: MediaQuery.textScalerOf(context),
      text: TextSpan(
        style: TextStyle(
          color: color,
          height: 1.0,
          letterSpacing: -0.8,
          fontFeatures: KioskTheme.tabular,
        ),
        children: [
          TextSpan(
            text: '¥',
            style: TextStyle(
              fontSize: currencySize,
              fontWeight: FontWeight.w700,
            ),
          ),
          const WidgetSpan(child: SizedBox(width: 2)),
          TextSpan(
            text: intPart,
            style: TextStyle(
              fontSize: integerSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          TextSpan(
            text: '.$decPart',
            style: TextStyle(
              fontSize: decimalSize,
              fontWeight: FontWeight.w700,
              color: color.withValues(alpha: 0.82),
            ),
          ),
        ],
      ),
    );
  }
}

/// Crisp architectural barcode illustration with tangerine scan beam for empty cart state.
class BarcodeScanGraphic extends StatelessWidget {
  final double width;
  final double height;

  const BarcodeScanGraphic({
    super.key,
    this.width = 212,
    this.height = 126,
  });

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _BarcodeScanPainter(k),
      ),
    );
  }
}

class _BarcodeScanPainter extends CustomPainter {
  final KioskColors k;

  const _BarcodeScanPainter(this.k);

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 212.0;
    final sy = size.height / 126.0;

    final cornerPaint = Paint()
      ..color = k.ruleHard
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2 * sx
      ..strokeCap = StrokeCap.square;

    // 4 sharp corner viewfinder brackets
    final corners = [
      [const Offset(22, 30), const Offset(22, 14), const Offset(38, 14)],
      [const Offset(174, 14), const Offset(190, 14), const Offset(190, 30)],
      [const Offset(22, 86), const Offset(22, 102), const Offset(38, 102)],
      [const Offset(174, 102), const Offset(190, 102), const Offset(190, 86)],
    ];
    for (final pts in corners) {
      final path = Path()
        ..moveTo(pts[0].dx * sx, pts[0].dy * sy)
        ..lineTo(pts[1].dx * sx, pts[1].dy * sy)
        ..lineTo(pts[2].dx * sx, pts[2].dy * sy);
      canvas.drawPath(path, cornerPaint);
    }

    // Barcode vertical bars
    final barPaint = Paint()..color = k.ink;
    const bars = <(double, double)>[
      (48, 6),
      (59, 3),
      (67, 9),
      (81, 4),
      (90, 10),
      (105, 3),
      (113, 7),
      (125, 4),
      (134, 9),
      (148, 4),
      (157, 5),
    ];
    for (final (x, w) in bars) {
      canvas.drawRect(
        Rect.fromLTWH(x * sx, 28 * sy, w * sx, 60 * sy),
        barPaint,
      );
    }

    // Subtle tangerine-orange laser halo + crisp beam
    canvas.drawRect(
      Rect.fromLTWH(28 * sx, 54 * sy, 156 * sx, 9 * sy),
      Paint()..color = k.brand.withValues(alpha: 0.16),
    );
    canvas.drawRect(
      Rect.fromLTWH(28 * sx, 57 * sy, 156 * sx, 3.5 * sy),
      Paint()..color = k.brand,
    );

    // Bottom subtle anchor bar
    canvas.drawRect(
      Rect.fromLTWH(74 * sx, 116 * sy, 64 * sx, 5 * sy),
      Paint()..color = k.lineStrong,
    );
  }

  @override
  bool shouldRepaint(covariant _BarcodeScanPainter oldDelegate) {
    return oldDelegate.k != k;
  }
}

/// Tactile hardware-key button with crisp instant inversion on press.
class KioskHardwareButton extends StatefulWidget {
  final VoidCallback? onTap;
  final Widget child;
  final Color? backgroundColor;
  final Color? borderColor;
  final Color? pressedBackgroundColor;
  final Color? pressedBorderColor;
  final double borderRadius;
  final double borderWidth;
  final EdgeInsetsGeometry padding;
  final double? width;
  final double? height;
  final bool invertOnPress;
  final Border? customBorder;

  const KioskHardwareButton({
    super.key,
    required this.onTap,
    required this.child,
    this.backgroundColor,
    this.borderColor,
    this.pressedBackgroundColor,
    this.pressedBorderColor,
    this.borderRadius = KioskTheme.rMd,
    this.borderWidth = 1.0,
    this.padding = EdgeInsets.zero,
    this.width,
    this.height,
    this.invertOnPress = false,
    this.customBorder,
  });

  @override
  State<KioskHardwareButton> createState() => _KioskHardwareButtonState();
}

class _KioskHardwareButtonState extends State<KioskHardwareButton> {
  bool _pressed = false;

  void _setPressed(bool v) {
    if (_pressed == v) return;
    setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final enabled = widget.onTap != null;
    final active = _pressed && enabled;

    final baseBg = widget.backgroundColor ?? k.card;
    final baseBorder = widget.borderColor ?? k.lineStrong;
    final bg = active
        ? (widget.pressedBackgroundColor ??
            (widget.invertOnPress ? k.pressBg : k.subtle))
        : baseBg;
    final border = active
        ? (widget.pressedBorderColor ??
            (widget.invertOnPress ? k.pressBg : k.ruleHard))
        : baseBorder;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: enabled ? (_) => _setPressed(true) : null,
      onTapUp: enabled ? (_) => _setPressed(false) : null,
      onTapCancel: enabled ? () => _setPressed(false) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 65),
        curve: Curves.linear,
        width: widget.width,
        height: widget.height,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: widget.customBorder == null
              ? BorderRadius.circular(widget.borderRadius)
              : null,
          border: widget.customBorder ??
              Border.all(color: border, width: widget.borderWidth),
        ),
        child: widget.invertOnPress && active
            ? IconTheme.merge(
                data: IconThemeData(color: k.pressInk),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: k.pressInk),
                  child: widget.child,
                ),
              )
            : widget.child,
      ),
    );
  }
}

/// Solid architectural tangerine-orange CTA button — crisp, sharp, zero blurry glow.
class KioskBrandCta extends StatefulWidget {
  final VoidCallback? onTap;
  final Widget child;
  final double? width;
  final double? height;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final Color? pressedColor;

  const KioskBrandCta({
    super.key,
    required this.onTap,
    required this.child,
    this.width,
    this.height,
    this.borderRadius = KioskTheme.rLg,
    this.padding = const EdgeInsets.symmetric(horizontal: 20),
    this.color,
    this.pressedColor,
  });

  @override
  State<KioskBrandCta> createState() => _KioskBrandCtaState();
}

class _KioskBrandCtaState extends State<KioskBrandCta> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final enabled = widget.onTap != null;
    final bg = !enabled
        ? k.disabledBg
        : _pressed
            ? (widget.pressedColor ?? k.brandPress)
            : (widget.color ?? k.brand);
    final fg = enabled ? k.brandInk : k.disabledInk;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 65),
        curve: Curves.linear,
        width: widget.width,
        height: widget.height,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: enabled
              ? Border(
                  top: BorderSide(
                    color: Colors.white.withValues(alpha: 0.18),
                    width: 1,
                  ),
                )
              : null,
        ),
        child: IconTheme.merge(
          data: IconThemeData(color: fg),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: fg),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Crisp rectangular architectural toggle switch (46x24, 3px radius).
class KioskSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const KioskSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final enabled = onChanged != null;

    return GestureDetector(
      onTap: enabled ? () => onChanged!(!value) : null,
      behavior: HitTestBehavior.opaque,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 48,
          height: 26,
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            color: value ? k.brand : k.subtle,
            borderRadius: BorderRadius.circular(KioskTheme.rSm),
            border: Border.all(
              color: value ? k.brand : k.lineStrong,
              width: 1,
            ),
          ),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 19,
            height: 19,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }
}

/// Derives a crisp uppercase English micro-subtitle for the store header/screensaver.
String deriveStoreEnglishSubtitle(String storeName) {
  if (storeName.contains('百惠')) {
    return 'BAIHUI CONVENIENCE';
  }
  return 'SELF-CHECKOUT KIOSK';
}

/// Derives a short top-left corner industrial annotation.
String deriveStoreCornerTag(String storeName) {
  if (storeName.contains('百惠')) {
    return '+ BAIHUI MART';
  }
  return '+ SECGO KIOSK';
}

/// Crisp WeChat / Alipay payment method badge.
class PaymentBrandBadge extends StatelessWidget {
  final bool isWechat;
  final String label;
  final Color? textColor;
  final double fontSize;

  const PaymentBrandBadge({
    super.key,
    required this.isWechat,
    required this.label,
    this.textColor,
    this.fontSize = 12.5,
  });

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final brandColor = isWechat ? k.wechat : k.alipay;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: brandColor,
            borderRadius: BorderRadius.circular(3),
          ),
          alignment: Alignment.center,
          child: Icon(
            isWechat ? Icons.chat_bubble_rounded : Icons.account_balance_wallet_rounded,
            size: 10,
            color: Colors.white,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            color: textColor ?? k.ink2,
          ),
        ),
      ],
    );
  }
}
