import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/main_screen.dart';
import 'package:kiosk/screens/pin_setup_screen.dart';
import 'package:kiosk/services/cloud_sync_service.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ),
  );
  await dotenv.load(fileName: ".env");

  final settingsService = SettingsService();
  await settingsService.init();

  // Enable Wakelock to keep screen always on
  WakelockPlus.enable();

  // Start persistent background Kiosk sync server + UDP LAN discovery if PIN is set
  await KioskServerService.instance.ensureStartedFromSettings();

  // Start mutual watchdog & OTA bridge with SecGoSupervisor
  await OtaSupervisorService.instance.start();

  // Start CloudServer Hibernation WebSocket + sync client if paired
  await CloudSyncService.instance.start();

  runApp(KioskApp(hasPin: settingsService.hasPin()));
}

class KioskApp extends StatelessWidget {
  final bool hasPin;

  const KioskApp({super.key, required this.hasPin});

  ThemeMode _resolveThemeMode() {
    try {
      final mode = SettingsService().getThemeMode();
      switch (mode) {
        case KioskThemeMode.dark:
          return ThemeMode.dark;
        case KioskThemeMode.system:
          return ThemeMode.system;
        case KioskThemeMode.light:
        default:
          return ThemeMode.light;
      }
    } catch (_) {
      return ThemeMode.light;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: SettingsService.configVersion,
      builder: (context, _, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          themeMode: _resolveThemeMode(),
          builder: (context, child) {
            return ScreenSaver(child: child!);
          },
          theme: KioskTheme.build(Brightness.light),
          darkTheme: KioskTheme.build(Brightness.dark),
          home: hasPin ? const MainScreen() : const PinSetupScreen(),
        );
      },
    );
  }
}
