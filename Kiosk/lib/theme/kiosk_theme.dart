import 'package:material_ui/material_ui.dart';

/// V5 Kiosk Design Tokens — Sharp Machined Geometry + Clean Tangerine-Orange.
///
/// Calibrated for the HST-D1 1920×1080 eDP LCD panel:
/// - Tight 4px–6px architectural chamfers (zero bubbly pills or blurry glows)
/// - Crisp daylight white mode (#FFFFFF + #F4F4F2 mist) as default
/// - LCD-calibrated deep slate dark mode (#13151A / #1A1D24) to avoid backlight
///   wash-out and white-on-pure-black halation
/// - Clean vibrant tangerine-orange accent (#EC5E12 light / #F56B1E dark)
@immutable
class KioskColors extends ThemeExtension<KioskColors> {
  final Color bg;
  final Color panel;
  final Color card;
  final Color subtle;
  final Color ink;
  final Color ink2;
  final Color ink3;
  final Color micro;
  final Color line;
  final Color lineStrong;
  final Color ruleHard;
  final Color brand;
  final Color brandHi;
  final Color brandPress;
  final Color brandTint;
  final Color brandBorder;
  final Color brandInk;
  final Color ok;
  final Color okTint;
  final Color warn;
  final Color warnTint;
  final Color err;
  final Color errTint;
  final Color disabledBg;
  final Color disabledInk;
  final Color pressBg;
  final Color pressInk;
  final Color wechat;
  final Color alipay;
  final bool isDark;

  const KioskColors({
    required this.bg,
    required this.panel,
    required this.card,
    required this.subtle,
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.micro,
    required this.line,
    required this.lineStrong,
    required this.ruleHard,
    required this.brand,
    required this.brandHi,
    required this.brandPress,
    required this.brandTint,
    required this.brandBorder,
    required this.brandInk,
    required this.ok,
    required this.okTint,
    required this.warn,
    required this.warnTint,
    required this.err,
    required this.errTint,
    required this.disabledBg,
    required this.disabledInk,
    required this.pressBg,
    required this.pressInk,
    this.wechat = const Color(0xFF07C160),
    this.alipay = const Color(0xFF1677FF),
    required this.isDark,
  });

  static const KioskColors light = KioskColors(
    bg: Color(0xFFFFFFFF),
    panel: Color(0xFFF4F4F2),
    card: Color(0xFFFFFFFF),
    subtle: Color(0xFFEAEAE6),
    ink: Color(0xFF121214),
    ink2: Color(0xFF525258),
    ink3: Color(0xFF8E8E95),
    micro: Color(0xFFADADB3),
    line: Color(0xFFE2E2DE),
    lineStrong: Color(0xFFC8C8C2),
    ruleHard: Color(0xFF18181B),
    brand: Color(0xFFEC5E12),
    brandHi: Color(0xFFF76F22),
    brandPress: Color(0xFFCE4D09),
    brandTint: Color(0xFFFFF6F0),
    brandBorder: Color(0xFFFCD5BC),
    brandInk: Color(0xFFFFFFFF),
    ok: Color(0xFF118A4B),
    okTint: Color(0xFFECF8F1),
    warn: Color(0xFFC96A09),
    warnTint: Color(0xFFFFF7EB),
    err: Color(0xFFD13426),
    errTint: Color(0xFFFEF1F0),
    disabledBg: Color(0xFFE6E6E2),
    disabledInk: Color(0xFF9A9AA0),
    pressBg: Color(0xFF141416),
    pressInk: Color(0xFFFFFFFF),
    isDark: false,
  );

  static const KioskColors dark = KioskColors(
    bg: Color(0xFF13151A),
    panel: Color(0xFF1A1D24),
    card: Color(0xFF21252E),
    subtle: Color(0xFF2B303B),
    ink: Color(0xFFF3F4F6),
    ink2: Color(0xFFA6AEBD),
    ink3: Color(0xFF7A8394),
    micro: Color(0xFF565E6E),
    line: Color(0xFF2F3542),
    lineStrong: Color(0xFF434B5C),
    ruleHard: Color(0xFF586276),
    brand: Color(0xFFF56B1E),
    brandHi: Color(0xFFFF7E33),
    brandPress: Color(0xFFD65710),
    brandTint: Color(0x26F56B1E),
    brandBorder: Color(0x75F56B1E),
    brandInk: Color(0xFFFFFFFF),
    ok: Color(0xFF22C55E),
    okTint: Color(0x2422C55E),
    warn: Color(0xFFF59E0B),
    warnTint: Color(0x26F59E0B),
    err: Color(0xFFF87171),
    errTint: Color(0x26F87171),
    disabledBg: Color(0xFF252933),
    disabledInk: Color(0xFF636B7C),
    pressBg: Color(0xFFF3F4F6),
    pressInk: Color(0xFF13151A),
    isDark: true,
  );

  static KioskColors of(BuildContext context) {
    final ext = Theme.of(context).extension<KioskColors>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  KioskColors copyWith({
    Color? bg,
    Color? panel,
    Color? card,
    Color? subtle,
    Color? ink,
    Color? ink2,
    Color? ink3,
    Color? micro,
    Color? line,
    Color? lineStrong,
    Color? ruleHard,
    Color? brand,
    Color? brandHi,
    Color? brandPress,
    Color? brandTint,
    Color? brandBorder,
    Color? brandInk,
    Color? ok,
    Color? okTint,
    Color? warn,
    Color? warnTint,
    Color? err,
    Color? errTint,
    Color? disabledBg,
    Color? disabledInk,
    Color? pressBg,
    Color? pressInk,
    Color? wechat,
    Color? alipay,
    bool? isDark,
  }) {
    return KioskColors(
      bg: bg ?? this.bg,
      panel: panel ?? this.panel,
      card: card ?? this.card,
      subtle: subtle ?? this.subtle,
      ink: ink ?? this.ink,
      ink2: ink2 ?? this.ink2,
      ink3: ink3 ?? this.ink3,
      micro: micro ?? this.micro,
      line: line ?? this.line,
      lineStrong: lineStrong ?? this.lineStrong,
      ruleHard: ruleHard ?? this.ruleHard,
      brand: brand ?? this.brand,
      brandHi: brandHi ?? this.brandHi,
      brandPress: brandPress ?? this.brandPress,
      brandTint: brandTint ?? this.brandTint,
      brandBorder: brandBorder ?? this.brandBorder,
      brandInk: brandInk ?? this.brandInk,
      ok: ok ?? this.ok,
      okTint: okTint ?? this.okTint,
      warn: warn ?? this.warn,
      warnTint: warnTint ?? this.warnTint,
      err: err ?? this.err,
      errTint: errTint ?? this.errTint,
      disabledBg: disabledBg ?? this.disabledBg,
      disabledInk: disabledInk ?? this.disabledInk,
      pressBg: pressBg ?? this.pressBg,
      pressInk: pressInk ?? this.pressInk,
      wechat: wechat ?? this.wechat,
      alipay: alipay ?? this.alipay,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  KioskColors lerp(ThemeExtension<KioskColors>? other, double t) {
    if (other is! KioskColors) return this;
    return KioskColors(
      bg: Color.lerp(bg, other.bg, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      card: Color.lerp(card, other.card, t)!,
      subtle: Color.lerp(subtle, other.subtle, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      ink2: Color.lerp(ink2, other.ink2, t)!,
      ink3: Color.lerp(ink3, other.ink3, t)!,
      micro: Color.lerp(micro, other.micro, t)!,
      line: Color.lerp(line, other.line, t)!,
      lineStrong: Color.lerp(lineStrong, other.lineStrong, t)!,
      ruleHard: Color.lerp(ruleHard, other.ruleHard, t)!,
      brand: Color.lerp(brand, other.brand, t)!,
      brandHi: Color.lerp(brandHi, other.brandHi, t)!,
      brandPress: Color.lerp(brandPress, other.brandPress, t)!,
      brandTint: Color.lerp(brandTint, other.brandTint, t)!,
      brandBorder: Color.lerp(brandBorder, other.brandBorder, t)!,
      brandInk: Color.lerp(brandInk, other.brandInk, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
      okTint: Color.lerp(okTint, other.okTint, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      warnTint: Color.lerp(warnTint, other.warnTint, t)!,
      err: Color.lerp(err, other.err, t)!,
      errTint: Color.lerp(errTint, other.errTint, t)!,
      disabledBg: Color.lerp(disabledBg, other.disabledBg, t)!,
      disabledInk: Color.lerp(disabledInk, other.disabledInk, t)!,
      pressBg: Color.lerp(pressBg, other.pressBg, t)!,
      pressInk: Color.lerp(pressInk, other.pressInk, t)!,
      wechat: Color.lerp(wechat, other.wechat, t)!,
      alipay: Color.lerp(alipay, other.alipay, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

class KioskTheme {
  KioskTheme._();

  static const double rSm = 3.0;
  static const double rMd = 4.0;
  static const double rLg = 6.0;

  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  static TextStyle mono({
    double fontSize = 12,
    FontWeight fontWeight = FontWeight.w600,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return TextStyle(
      fontFamily: 'monospace',
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
      fontFeatures: tabular,
    );
  }

  static ThemeData build(Brightness brightness) {
    final k = brightness == Brightness.dark ? KioskColors.dark : KioskColors.light;
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: k.brand,
      onPrimary: k.brandInk,
      primaryContainer: k.brandTint,
      onPrimaryContainer: k.brand,
      secondary: k.ink2,
      onSecondary: k.bg,
      secondaryContainer: k.subtle,
      onSecondaryContainer: k.ink,
      tertiary: k.ok,
      onTertiary: Colors.white,
      error: k.err,
      onError: Colors.white,
      errorContainer: k.errTint,
      onErrorContainer: k.err,
      surface: k.card,
      onSurface: k.ink,
      surfaceContainerLowest: k.bg,
      surfaceContainerLow: k.panel,
      surfaceContainer: k.panel,
      surfaceContainerHigh: k.subtle,
      surfaceContainerHighest: k.subtle,
      onSurfaceVariant: k.ink2,
      outline: k.lineStrong,
      outlineVariant: k.line,
      shadow: Colors.black,
      scrim: const Color(0x9E09090B),
      inverseSurface: k.pressBg,
      onInverseSurface: k.pressInk,
      inversePrimary: k.brandHi,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: k.bg,
      canvasColor: k.bg,
      dividerColor: k.line,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      extensions: [k],
      dialogTheme: DialogThemeData(
        backgroundColor: k.card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(rLg),
          side: BorderSide(color: k.ruleHard, width: 2),
        ),
        titleTextStyle: TextStyle(
          color: k.ink,
          fontSize: 19,
          fontWeight: FontWeight.w800,
        ),
        contentTextStyle: TextStyle(
          color: k.ink2,
          fontSize: 14,
          height: 1.5,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: k.panel,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(rMd),
          borderSide: BorderSide(color: k.lineStrong),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(rMd),
          borderSide: BorderSide(color: k.lineStrong),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(rMd),
          borderSide: BorderSide(color: k.brand, width: 1.8),
        ),
        labelStyle: TextStyle(color: k.ink2, fontSize: 13),
        hintStyle: TextStyle(color: k.ink3, fontSize: 13),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: k.pressBg,
        contentTextStyle: TextStyle(
          color: k.pressInk,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(rMd),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          backgroundColor: k.brand,
          foregroundColor: k.brandInk,
          disabledBackgroundColor: k.disabledBg,
          disabledForegroundColor: k.disabledInk,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rMd)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          backgroundColor: k.brand,
          foregroundColor: k.brandInk,
          disabledBackgroundColor: k.disabledBg,
          disabledForegroundColor: k.disabledInk,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rMd)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: k.ink,
          side: BorderSide(color: k.lineStrong),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rMd)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: k.ink2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(rMd)),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
