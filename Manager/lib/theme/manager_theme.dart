import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Unified SecGo Manager Design Tokens (shared 100% across Flutter Web WASM and Native Apps).
///
/// Mirrors SecGo Kiosk's architectural tangerine-orange & warm-slate visual language:
/// - Clean hairline borders (`1px`) instead of muddy drop shadows
/// - Crisp light canvas (`#F6F6F4`) + pure card (`#FFFFFF`)
/// - Calibrated deep slate dark mode (`#111318` canvas / `#181B22` panel / `#1F232C` card)
/// - Signature SecGo tangerine-orange accent (`#EC5E12` light / `#F56B1E` dark)
@immutable
class ManagerPalette extends ThemeExtension<ManagerPalette> {
  final Color canvas;
  final Color panel;
  final Color card;
  final Color subtle;
  final Color ink;
  final Color ink2;
  final Color ink3;
  final Color line;
  final Color lineStrong;
  final Color brand;
  final Color brandTint;
  final Color brandBorder;
  final Color ok;
  final Color okTint;
  final Color warn;
  final Color warnTint;
  final Color err;
  final Color errTint;
  final Color info;
  final Color infoTint;
  final Color alipay;
  final Color wechat;
  final bool isDark;

  const ManagerPalette({
    required this.canvas,
    required this.panel,
    required this.card,
    required this.subtle,
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.line,
    required this.lineStrong,
    required this.brand,
    required this.brandTint,
    required this.brandBorder,
    required this.ok,
    required this.okTint,
    required this.warn,
    required this.warnTint,
    required this.err,
    required this.errTint,
    required this.info,
    required this.infoTint,
    this.alipay = const Color(0xFF1677FF),
    this.wechat = const Color(0xFF07C160),
    required this.isDark,
  });

  static const ManagerPalette light = ManagerPalette(
    canvas: Color(0xFFF6F6F4),
    panel: Color(0xFFEFEEEB),
    card: Color(0xFFFFFFFF),
    subtle: Color(0xFFF1F1EE),
    ink: Color(0xFF121316),
    ink2: Color(0xFF525560),
    ink3: Color(0xFF8A8E99),
    line: Color(0xFFE3E3DE),
    lineStrong: Color(0xFFCACAC3),
    brand: Color(0xFFEC5E12),
    brandTint: Color(0xFFFFF4ED),
    brandBorder: Color(0xFFFCD4BC),
    ok: Color(0xFF118A4B),
    okTint: Color(0xFFECF8F1),
    warn: Color(0xFFC96A09),
    warnTint: Color(0xFFFFF7EB),
    err: Color(0xFFD13426),
    errTint: Color(0xFFFEF1F0),
    info: Color(0xFF2563EB),
    infoTint: Color(0xFFEFF6FF),
    isDark: false,
  );

  static const ManagerPalette dark = ManagerPalette(
    canvas: Color(0xFF111318),
    panel: Color(0xFF171A21),
    card: Color(0xFF1D212B),
    subtle: Color(0xFF262B37),
    ink: Color(0xFFF3F4F6),
    ink2: Color(0xFFA6AEBD),
    ink3: Color(0xFF767F91),
    line: Color(0xFF2C3240),
    lineStrong: Color(0xFF3E4658),
    brand: Color(0xFFF56B1E),
    brandTint: Color(0xFF2B1D16),
    brandBorder: Color(0xFF6B361B),
    ok: Color(0xFF34D399),
    okTint: Color(0xFF132920),
    warn: Color(0xFFFBBF24),
    warnTint: Color(0xFF2B2212),
    err: Color(0xFFF87171),
    errTint: Color(0xFF2E1719),
    info: Color(0xFF60A5FA),
    infoTint: Color(0xFF172235),
    isDark: true,
  );

  /// Safe lookup that works even in widget tests using a plain `MaterialApp()`.
  static ManagerPalette of(BuildContext context) {
    final ext = Theme.of(context).extension<ManagerPalette>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  ManagerPalette copyWith({
    Color? canvas,
    Color? panel,
    Color? card,
    Color? subtle,
    Color? ink,
    Color? ink2,
    Color? ink3,
    Color? line,
    Color? lineStrong,
    Color? brand,
    Color? brandTint,
    Color? brandBorder,
    Color? ok,
    Color? okTint,
    Color? warn,
    Color? warnTint,
    Color? err,
    Color? errTint,
    Color? info,
    Color? infoTint,
    Color? alipay,
    Color? wechat,
    bool? isDark,
  }) {
    return ManagerPalette(
      canvas: canvas ?? this.canvas,
      panel: panel ?? this.panel,
      card: card ?? this.card,
      subtle: subtle ?? this.subtle,
      ink: ink ?? this.ink,
      ink2: ink2 ?? this.ink2,
      ink3: ink3 ?? this.ink3,
      line: line ?? this.line,
      lineStrong: lineStrong ?? this.lineStrong,
      brand: brand ?? this.brand,
      brandTint: brandTint ?? this.brandTint,
      brandBorder: brandBorder ?? this.brandBorder,
      ok: ok ?? this.ok,
      okTint: okTint ?? this.okTint,
      warn: warn ?? this.warn,
      warnTint: warnTint ?? this.warnTint,
      err: err ?? this.err,
      errTint: errTint ?? this.errTint,
      info: info ?? this.info,
      infoTint: infoTint ?? this.infoTint,
      alipay: alipay ?? this.alipay,
      wechat: wechat ?? this.wechat,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  ManagerPalette lerp(ThemeExtension<ManagerPalette>? other, double t) {
    if (other is! ManagerPalette) return this;
    return ManagerPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      card: Color.lerp(card, other.card, t)!,
      subtle: Color.lerp(subtle, other.subtle, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      ink2: Color.lerp(ink2, other.ink2, t)!,
      ink3: Color.lerp(ink3, other.ink3, t)!,
      line: Color.lerp(line, other.line, t)!,
      lineStrong: Color.lerp(lineStrong, other.lineStrong, t)!,
      brand: Color.lerp(brand, other.brand, t)!,
      brandTint: Color.lerp(brandTint, other.brandTint, t)!,
      brandBorder: Color.lerp(brandBorder, other.brandBorder, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
      okTint: Color.lerp(okTint, other.okTint, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      warnTint: Color.lerp(warnTint, other.warnTint, t)!,
      err: Color.lerp(err, other.err, t)!,
      errTint: Color.lerp(errTint, other.errTint, t)!,
      info: Color.lerp(info, other.info, t)!,
      infoTint: Color.lerp(infoTint, other.infoTint, t)!,
      alipay: Color.lerp(alipay, other.alipay, t)!,
      wechat: Color.lerp(wechat, other.wechat, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

/// Persisted light / dark / system theme controller shared across Web and Native.
class ManagerThemeController extends ChangeNotifier {
  ManagerThemeController._();

  static final ManagerThemeController instance = ManagerThemeController._();
  static const String _prefKey = 'secgo_manager_theme_mode';

  ThemeMode _themeMode = ThemeMode.system;

  ThemeMode get themeMode => _themeMode;

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey);
      _themeMode = switch (saved) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = switch (mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };
      await prefs.setString(_prefKey, value);
    } catch (_) {}
  }

  Future<void> cycleMode() async {
    final next = switch (_themeMode) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    await setMode(next);
  }
}

ThemeData buildManagerTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final p = isDark ? ManagerPalette.dark : ManagerPalette.light;

  final colorScheme = ColorScheme.fromSeed(
    seedColor: p.brand,
    brightness: brightness,
  ).copyWith(
    primary: p.brand,
    onPrimary: Colors.white,
    primaryContainer: p.brandTint,
    onPrimaryContainer: isDark ? const Color(0xFFFFC8A8) : const Color(0xFF7A2D05),
    surface: p.card,
    onSurface: p.ink,
    onSurfaceVariant: p.ink2,
    surfaceContainerLowest: p.card,
    surfaceContainerLow: p.panel,
    surfaceContainer: p.subtle,
    outline: p.lineStrong,
    outlineVariant: p.line,
    error: p.err,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: p.canvas,
    extensions: [p],
    dividerTheme: DividerThemeData(color: p.line, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: p.card,
      foregroundColor: p.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      shape: Border(bottom: BorderSide(color: p.line, width: 1)),
      titleTextStyle: TextStyle(
        color: p.ink,
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
      ),
    ),
    cardTheme: CardThemeData(
      color: p.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: p.line, width: 1),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: p.line, width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: isDark ? p.panel : const Color(0xFFFAFAFA),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.brand, width: 1.5),
      ),
      labelStyle: TextStyle(color: p.ink2, fontSize: 13),
      hintStyle: TextStyle(color: p.ink3, fontSize: 13),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.ink,
        side: BorderSide(color: p.lineStrong),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.card,
      selectedColor: p.brandTint,
      side: BorderSide(color: p.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      labelStyle: TextStyle(color: p.ink, fontSize: 12.5, fontWeight: FontWeight.w500),
      checkmarkColor: p.brand,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: p.card,
      indicatorColor: p.brandTint,
      selectedIconTheme: IconThemeData(color: p.brand, size: 22),
      unselectedIconTheme: IconThemeData(color: p.ink2, size: 21),
      selectedLabelTextStyle: TextStyle(
        color: p.brand,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelTextStyle: TextStyle(
        color: p.ink2,
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      indicatorColor: p.brandTint,
      height: 64,
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(color: selected ? p.brand : p.ink2, size: 22);
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          color: selected ? p.brand : p.ink2,
          fontSize: 11.5,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        );
      }),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: isDark ? const Color(0xFF2A303E) : const Color(0xFF181A20),
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: p.ink2,
      titleTextStyle: TextStyle(
        color: p.ink,
        fontSize: 14.5,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: TextStyle(
        color: p.ink2,
        fontSize: 12.5,
      ),
    ),
  );
}
