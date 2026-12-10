import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minimed_pixel_bridge/main.dart';
import 'package:minimed_pixel_bridge/models/pump_telemetry.dart';
import 'package:minimed_pixel_bridge/theme/app_theme.dart';
import 'package:minimed_pixel_bridge/widgets/glucose_chart_card.dart';
import 'package:minimed_pixel_bridge/widgets/motion_widgets.dart';
import 'package:minimed_pixel_bridge/widgets/tir_ring_painter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('AppThemeController persists system vs espresso preset cleanly', () async {
    final controller = AppThemeController();
    await controller.load();
    expect(controller.preset, AppColorPreset.system);
    expect(controller.themeMode, ThemeMode.system);

    await controller.setPreset(AppColorPreset.espresso);
    expect(controller.preset, AppColorPreset.espresso);
    expect(controller.themeMode, ThemeMode.dark);

    final reloaded = AppThemeController();
    await reloaded.load();
    expect(reloaded.preset, AppColorPreset.espresso);
    expect(reloaded.themeMode, ThemeMode.dark);
  });

  test('Material You and Espresso themes maintain Inter typography and invariant alert contrast', () {
    final dynamicSample = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4C7A68),
      brightness: Brightness.dark,
    );

    final dynamicTheme = AppThemeFactory.buildTheme(
      preset: AppColorPreset.system,
      brightness: Brightness.dark,
      dynamicDark: dynamicSample,
    );
    final espressoTheme = AppThemeFactory.buildTheme(
      preset: AppColorPreset.espresso,
      brightness: Brightness.dark,
    );
    final fallbackTheme = AppThemeFactory.buildTheme(
      preset: AppColorPreset.system,
      brightness: Brightness.dark,
      dynamicDark: null,
    );

    final dynPalette = dynamicTheme.extension<AppPalette>()!;
    final espPalette = espressoTheme.extension<AppPalette>()!;
    final fbPalette = fallbackTheme.extension<AppPalette>()!;

    // Fallback without Dynamic Color drops seamlessly to Espresso
    expect(fbPalette.scaffoldBg, espPalette.scaffoldBg);
    // Clinical alert semantics remain clear & invariant across themes
    expect(dynPalette.hypoAlert, espPalette.hypoAlert);
    expect(dynPalette.hyperAlert, espPalette.hyperAlert);
    // Typography uses classic Inter with fallback chain
    expect(dynamicTheme.textTheme.displayLarge?.fontFamily, 'Inter');
    expect(espressoTheme.textTheme.displayLarge?.fontFamily, 'Inter');
  });

  testWidgets('Animated TirRingWidget & GlucoseChartCard settle cleanly at 120Hz',
      (tester) async {
    final now = DateTime.utc(2026, 11, 18, 17, 0);
    final readings = [
      SgReading(sg: 142, timestamp: now.subtract(const Duration(hours: 3))),
      SgReading(sg: 130, timestamp: now.subtract(const Duration(hours: 2))),
      SgReading(sg: 118, timestamp: now.subtract(const Duration(hours: 1))),
      SgReading(sg: 124, timestamp: now),
    ];

    int selectedHours = 6;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.buildTheme(
          preset: AppColorPreset.espresso,
          brightness: Brightness.dark,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                AnimatedSectionEntrance(
                  child: GlucoseChartCard(
                    sgHistory: readings,
                    mealMarkers: const [],
                    chartHours: selectedHours,
                    targetRange: TargetRangeConfig.defaultRange,
                    asOf: now,
                    onHoursChanged: (h) => selectedHours = h,
                  ),
                ),
                const TirRingWidget(
                  inRangePercent: 82.0,
                  belowPercent: 4.0,
                  abovePercent: 14.0,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('Curva de glicose'), findsOneWidget);
    expect(find.text('82%'), findsOneWidget);

    await tester.tap(find.text('12h'));
    await tester.pumpAndSettle();
    expect(selectedHours, 12);
  });

  test('ThemeData.brightness always equals ColorScheme.brightness across light/dark and dynamic/espresso', () {
    final dynamicLight = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4C7A68),
      brightness: Brightness.light,
    );
    final dynamicDark = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4C7A68),
      brightness: Brightness.dark,
    );

    final matrix = <ThemeData>[
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.system,
        brightness: Brightness.light,
        dynamicLight: dynamicLight,
        dynamicDark: dynamicDark,
      ),
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.system,
        brightness: Brightness.dark,
        dynamicLight: dynamicLight,
        dynamicDark: dynamicDark,
      ),
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.system,
        brightness: Brightness.light,
        dynamicLight: null,
        dynamicDark: null,
      ),
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.system,
        brightness: Brightness.dark,
        dynamicLight: null,
        dynamicDark: null,
      ),
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.espresso,
        brightness: Brightness.light,
        dynamicLight: dynamicLight,
        dynamicDark: dynamicDark,
      ),
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.espresso,
        brightness: Brightness.dark,
        dynamicLight: dynamicLight,
        dynamicDark: dynamicDark,
      ),
      // Even mismatched dynamic schemes passed to light/dark MUST align safely
      AppThemeFactory.buildTheme(
        preset: AppColorPreset.system,
        brightness: Brightness.light,
        dynamicLight: dynamicDark,
        dynamicDark: dynamicLight,
      ),
    ];

    for (final theme in matrix) {
      expect(theme.brightness, theme.colorScheme.brightness);
      final ext = theme.extension<AppPalette>()!;
      expect(ext.brightness, theme.brightness);
    }
  });

  testWidgets('MinimedPixelBridgeApp switches cleanly between Light, Dark, Material You, and Espresso without errors',
      (tester) async {
    final controller = AppThemeController(initialPreset: AppColorPreset.system);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(MinimedPixelBridgeApp(themeController: controller));
    await tester.pump();
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Toggle system dark mode in Material You mode
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    // Switch to Espresso preset while in Light system mode and back to System
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await controller.setPreset(AppColorPreset.espresso);
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    await controller.setPreset(AppColorPreset.system);
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
  });
}
