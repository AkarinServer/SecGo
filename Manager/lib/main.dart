import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:manager/l10n/app_localizations.dart';
import 'package:manager/screens/entry_screen.dart';
import 'package:manager/services/cloud_auth_service.dart';
import 'package:manager/theme/manager_theme.dart';
import 'package:material_ui/material_ui.dart';

const String _defineCloudBaseUrl = String.fromEnvironment('CLOUD_BASE_URL');
const String _defineGoogleClientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
const String _defineMicrosoftClientId = String.fromEnvironment('MICROSOFT_CLIENT_ID');
const String _defineMicrosoftTenantId =
    String.fromEnvironment('MICROSOFT_TENANT_ID', defaultValue: 'common');

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await dotenv.load(fileName: '.env');
  } catch (_) {
    // Optional on Flutter Web / Cloudflare Workers Static Assets
  }

  String envOrDefine(String key, String fallback) {
    if (fallback.isNotEmpty) return fallback;
    if (dotenv.isInitialized) {
      return (dotenv.env[key] ?? '').trim();
    }
    return '';
  }

  await Future.wait([
    ManagerThemeController.instance.init(),
    CloudAuthService.instance.init(
      defaultBaseUrl: envOrDefine('CLOUD_BASE_URL', _defineCloudBaseUrl),
      defaultGoogleClientId: envOrDefine('GOOGLE_CLIENT_ID', _defineGoogleClientId),
      defaultMicrosoftClientId: envOrDefine('MICROSOFT_CLIENT_ID', _defineMicrosoftClientId),
      defaultMicrosoftTenantId: envOrDefine('MICROSOFT_TENANT_ID', _defineMicrosoftTenantId),
    ),
  ]);

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ManagerThemeController.instance,
      builder: (context, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildManagerTheme(Brightness.light),
          darkTheme: buildManagerTheme(Brightness.dark),
          themeMode: ManagerThemeController.instance.themeMode,
          home: buildEntryScreen(),
        );
      },
    );
  }
}
