import 'dart:async';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'screens/dashboard_screen.dart';
import 'services/background_service.dart';
import 'theme/app_theme.dart';

export 'theme/app_theme.dart' show EspressoPalette, AppColorPreset, AppPalette, AppThemeController;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Parallel fast local bootstrap so first frame renders immediately
  final themeController = AppThemeController();
  await Future.wait([
    SharedPreferences.getInstance().then<void>((_) {}).catchError((Object e) {
      debugPrint('SharedPreferences pre-warm warning: $e');
    }),
    themeController.load(),
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
  ]);

  runApp(MinimedPixelBridgeApp(themeController: themeController));

  // Schedule Workmanager after first frame so cold start is instant
  unawaited(BackgroundSyncService.initializeAndSchedule());
}

class MinimedPixelBridgeApp extends StatelessWidget {
  final AppThemeController themeController;

  MinimedPixelBridgeApp({
    super.key,
    AppThemeController? themeController,
  }) : themeController = themeController ?? AppThemeController();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: themeController,
      builder: (context, _) {
        return DynamicColorBuilder(
          builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
            final lightTheme = AppThemeFactory.buildTheme(
              preset: themeController.preset,
              brightness: Brightness.light,
              dynamicLight: lightDynamic,
              dynamicDark: darkDynamic,
            );
            final darkTheme = AppThemeFactory.buildTheme(
              preset: themeController.preset,
              brightness: Brightness.dark,
              dynamicLight: lightDynamic,
              dynamicDark: darkDynamic,
            );

            return MaterialApp(
              title: 'MiniMed Pixel Bridge',
              debugShowCheckedModeBanner: false,
              themeMode: themeController.themeMode,
              theme: lightTheme,
              darkTheme: darkTheme,
              themeAnimationDuration: const Duration(milliseconds: 320),
              themeAnimationCurve: Curves.easeOutCubic,
              home: DashboardScreen(themeController: themeController),
            );
          },
        );
      },
    );
  }
}
