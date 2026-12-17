import 'package:material_ui/material_ui.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:kiosk/screens/main_screen.dart';
import 'package:kiosk/screens/pin_setup_screen.dart';
import 'package:kiosk/services/ota_supervisor_service.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/widgets/screen_saver.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load(fileName: ".env");

  final settingsService = SettingsService();
  await settingsService.init();

  // Enable Wakelock to keep screen always on
  WakelockPlus.enable();

  // Start persistent background Kiosk sync server + UDP LAN discovery if PIN is set
  await KioskServerService.instance.ensureStartedFromSettings();

  // Start mutual watchdog & OTA bridge with SecGoSupervisor
  await OtaSupervisorService.instance.start();

  runApp(KioskApp(hasPin: settingsService.hasPin()));
}

class KioskApp extends StatelessWidget {
  final bool hasPin;

  const KioskApp({super.key, required this.hasPin});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      themeMode: ThemeMode.system,
      builder: (context, child) {
        return ScreenSaver(child: child!);
      },
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1A6BFF),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF6F8FB),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3B82F6),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF0E1117),
      ),
      home: hasPin ? const MainScreen() : const PinSetupScreen(),
    );
  }
}
