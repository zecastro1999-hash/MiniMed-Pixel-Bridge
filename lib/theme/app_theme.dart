import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Base warm Espresso tokens retained for backward-compatible fallback
/// when Material You Dynamic Color is unavailable or disabled.
class EspressoPalette {
  static const Color background = Color(0xFF17120E);
  static const Color cardEspresso = Color(0xFF211914);
  static const Color cardBrown = Color(0xFF3E291D);
  static const Color cardSubtle = Color(0xFF1B1510);
  static const Color batteryTrack = Color(0xFF28220B);
  static const Color batteryFill = Color(0xFF6B7732);
  static const Color creamText = Color(0xFFF6EFEA);
  static const Color peachAccent = Color(0xFFFFCCA7);
  static const Color sandAccent = Color(0xFFCBB19D);
  static const Color lightCreamPill = Color(0xFFF6E8E1);
  static const Color darkPillText = Color(0xFF231914);
  static const Color chartLine = Color(0xFFF3E2A7);
  static const Color chartFillTop = Color(0x4FC4A459);
  static const Color chartFillBottom = Color(0x00C4A459);
}

enum AppColorPreset {
  system(
    'Usar cores do sistema',
    'Material You automático no Android 12+ com fallback Espresso',
  ),
  espresso(
    'Usar tema Espresso',
    'Paleta escura clássica em tons quentes de baixa fadiga visual',
  );

  final String labelPt;
  final String descriptionPt;
  const AppColorPreset(this.labelPt, this.descriptionPt);

  static AppColorPreset fromStorage(String? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return AppColorPreset.system;
  }
}

class AppThemeController extends ChangeNotifier {
  static const String prefKeyColorPreset = 'ui_color_preset_v1';

  final Future<SharedPreferences?> Function() _prefsProvider;
  AppColorPreset _preset;

  AppThemeController({
    AppColorPreset initialPreset = AppColorPreset.system,
    Future<SharedPreferences?> Function()? prefsProvider,
  })  : _preset = initialPreset,
        _prefsProvider = prefsProvider ?? _defaultPrefs;

  AppColorPreset get preset => _preset;

  ThemeMode get themeMode =>
      _preset == AppColorPreset.espresso ? ThemeMode.dark : ThemeMode.system;

  static Future<SharedPreferences?> _defaultPrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<void> load() async {
    final prefs = await _prefsProvider();
    final stored = prefs?.getString(prefKeyColorPreset);
    final loaded = AppColorPreset.fromStorage(stored);
    if (loaded != _preset) {
      _preset = loaded;
      notifyListeners();
    }
  }

  Future<void> setPreset(AppColorPreset next) async {
    if (next == _preset) return;
    _preset = next;
    notifyListeners();
    final prefs = await _prefsProvider();
    await prefs?.setString(prefKeyColorPreset, next.name);
  }
}

@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  final Brightness brightness;
  final Color scaffoldBg;
  final Color cardPrimary;
  final Color cardHero;
  final Color cardSubtle;
  final Color borderSubtle;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color onAccent;
  final Color pillSurface;
  final Color onPillSurface;
  final Color chartLine;
  final Color chartFillTop;
  final Color chartFillBottom;
  final Color inRangeColor;
  final Color inRangeTrack;
  // Invariant clinical alert semantics (always recognizable across themes)
  final Color hypoAlert;
  final Color hypoSurface;
  final Color hypoText;
  final Color hyperAlert;
  final Color hyperSurface;
  final Color hyperText;
  final Color okGreen;

  const AppPalette({
    required this.brightness,
    required this.scaffoldBg,
    required this.cardPrimary,
    required this.cardHero,
    required this.cardSubtle,
    required this.borderSubtle,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.onAccent,
    required this.pillSurface,
    required this.onPillSurface,
    required this.chartLine,
    required this.chartFillTop,
    required this.chartFillBottom,
    required this.inRangeColor,
    required this.inRangeTrack,
    required this.hypoAlert,
    required this.hypoSurface,
    required this.hypoText,
    required this.hyperAlert,
    required this.hyperSurface,
    required this.hyperText,
    required this.okGreen,
  });

  static const AppPalette espressoDark = AppPalette(
    brightness: Brightness.dark,
    scaffoldBg: EspressoPalette.background,
    cardPrimary: EspressoPalette.cardEspresso,
    cardHero: EspressoPalette.cardBrown,
    cardSubtle: EspressoPalette.cardSubtle,
    borderSubtle: Color(0x28D5B195),
    textPrimary: EspressoPalette.creamText,
    textSecondary: EspressoPalette.sandAccent,
    textMuted: Color(0xFFA18C7B),
    accent: EspressoPalette.peachAccent,
    onAccent: EspressoPalette.darkPillText,
    pillSurface: EspressoPalette.lightCreamPill,
    onPillSurface: EspressoPalette.darkPillText,
    chartLine: EspressoPalette.chartLine,
    chartFillTop: EspressoPalette.chartFillTop,
    chartFillBottom: EspressoPalette.chartFillBottom,
    inRangeColor: Color(0xFF7B8E42),
    inRangeTrack: EspressoPalette.batteryTrack,
    hypoAlert: Color(0xFFFF8A80),
    hypoSurface: Color(0xFF3E1E1B),
    hypoText: Color(0xFFFFDAD6),
    hyperAlert: Color(0xFFFFCA80),
    hyperSurface: Color(0xFF3D2A15),
    hyperText: Color(0xFFFFE5C2),
    okGreen: Color(0xFF8FB569),
  );

  static const AppPalette espressoLight = AppPalette(
    brightness: Brightness.light,
    scaffoldBg: Color(0xFFFAF6F2),
    cardPrimary: Color(0xFFF3ECE6),
    cardHero: Color(0xFFEBE0D6),
    cardSubtle: Color(0xFFFFFBF8),
    borderSubtle: Color(0x286D5240),
    textPrimary: Color(0xFF231914),
    textSecondary: Color(0xFF5D493C),
    textMuted: Color(0xFF7D6759),
    accent: Color(0xFF8C4E27),
    onAccent: Color(0xFFFFFFFF),
    pillSurface: Color(0xFFEBD9CE),
    onPillSurface: Color(0xFF2B1C14),
    chartLine: Color(0xFF8C5A2B),
    chartFillTop: Color(0x388C5A2B),
    chartFillBottom: Color(0x008C5A2B),
    inRangeColor: Color(0xFF4F7B2E),
    inRangeTrack: Color(0xFFE2D8CE),
    hypoAlert: Color(0xFFC62828),
    hypoSurface: Color(0xFFFDECEA),
    hypoText: Color(0xFF7F1D1D),
    hyperAlert: Color(0xFFD97706),
    hyperSurface: Color(0xFFFFF4E5),
    hyperText: Color(0xFF7C3E06),
    okGreen: Color(0xFF3D7A3A),
  );

  factory AppPalette.fromDynamicScheme(
    ColorScheme dynamicScheme, {
    required Brightness brightness,
  }) {
    if (brightness == Brightness.dark) {
      final bg = Color.alphaBlend(
        const Color(0xCC121110),
        dynamicScheme.surface,
      );
      final cardPrimary = Color.alphaBlend(
        dynamicScheme.surfaceContainer.withValues(alpha: 0.92),
        const Color(0xFF1D1B1A),
      );
      final cardHero = Color.alphaBlend(
        dynamicScheme.primaryContainer.withValues(alpha: 0.36),
        const Color(0xFF282320),
      );
      final accent = dynamicScheme.primary;
      final chart = dynamicScheme.tertiary;

      return AppPalette(
        brightness: Brightness.dark,
        scaffoldBg: bg,
        cardPrimary: cardPrimary,
        cardHero: cardHero,
        cardSubtle: dynamicScheme.surfaceContainerLowest,
        borderSubtle: dynamicScheme.outlineVariant.withValues(alpha: 0.28),
        textPrimary: dynamicScheme.onSurface,
        textSecondary: dynamicScheme.onSurfaceVariant,
        textMuted: dynamicScheme.onSurfaceVariant.withValues(alpha: 0.78),
        accent: accent,
        onAccent: dynamicScheme.onPrimary,
        pillSurface: dynamicScheme.secondaryContainer,
        onPillSurface: dynamicScheme.onSecondaryContainer,
        chartLine: chart,
        chartFillTop: chart.withValues(alpha: 0.28),
        chartFillBottom: chart.withValues(alpha: 0.0),
        inRangeColor: const Color(0xFF7FA655),
        inRangeTrack: dynamicScheme.surfaceContainerHighest,
        // Keep medical alerts invariantly crisp & recognizable
        hypoAlert: const Color(0xFFFF8A80),
        hypoSurface: const Color(0xFF3E1E1B),
        hypoText: const Color(0xFFFFDAD6),
        hyperAlert: const Color(0xFFFFCA80),
        hyperSurface: const Color(0xFF3D2A15),
        hyperText: const Color(0xFFFFE5C2),
        okGreen: const Color(0xFF8FB569),
      );
    }

    // Refined light Material You mode (when ThemeMode.system is light & System preset active)
    final bg = dynamicScheme.surfaceContainerLowest;
    final cardPrimary = dynamicScheme.surfaceContainerLow;
    final cardHero = dynamicScheme.primaryContainer.withValues(alpha: 0.42);
    final chart = dynamicScheme.primary;

    return AppPalette(
      brightness: Brightness.light,
      scaffoldBg: bg,
      cardPrimary: cardPrimary,
      cardHero: Color.alphaBlend(cardHero, Colors.white),
      cardSubtle: dynamicScheme.surfaceContainer,
      borderSubtle: dynamicScheme.outlineVariant.withValues(alpha: 0.38),
      textPrimary: dynamicScheme.onSurface,
      textSecondary: dynamicScheme.onSurfaceVariant,
      textMuted: dynamicScheme.onSurfaceVariant.withValues(alpha: 0.8),
      accent: dynamicScheme.primary,
      onAccent: dynamicScheme.onPrimary,
      pillSurface: dynamicScheme.secondaryContainer,
      onPillSurface: dynamicScheme.onSecondaryContainer,
      chartLine: chart,
      chartFillTop: chart.withValues(alpha: 0.24),
      chartFillBottom: chart.withValues(alpha: 0.0),
      inRangeColor: const Color(0xFF4F7B2E),
      inRangeTrack: dynamicScheme.surfaceContainerHighest,
      hypoAlert: const Color(0xFFC62828),
      hypoSurface: const Color(0xFFFDECEA),
      hypoText: const Color(0xFF7F1D1D),
      hyperAlert: const Color(0xFFD97706),
      hyperSurface: const Color(0xFFFFF4E5),
      hyperText: const Color(0xFF7C3E06),
      okGreen: const Color(0xFF3D7A3A),
    );
  }

  static AppPalette of(BuildContext context) {
    return Theme.of(context).extension<AppPalette>() ?? espressoDark;
  }

  @override
  AppPalette copyWith({
    Brightness? brightness,
    Color? scaffoldBg,
    Color? cardPrimary,
    Color? cardHero,
    Color? cardSubtle,
    Color? borderSubtle,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? onAccent,
    Color? pillSurface,
    Color? onPillSurface,
    Color? chartLine,
    Color? chartFillTop,
    Color? chartFillBottom,
    Color? inRangeColor,
    Color? inRangeTrack,
    Color? hypoAlert,
    Color? hypoSurface,
    Color? hypoText,
    Color? hyperAlert,
    Color? hyperSurface,
    Color? hyperText,
    Color? okGreen,
  }) {
    return AppPalette(
      brightness: brightness ?? this.brightness,
      scaffoldBg: scaffoldBg ?? this.scaffoldBg,
      cardPrimary: cardPrimary ?? this.cardPrimary,
      cardHero: cardHero ?? this.cardHero,
      cardSubtle: cardSubtle ?? this.cardSubtle,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      pillSurface: pillSurface ?? this.pillSurface,
      onPillSurface: onPillSurface ?? this.onPillSurface,
      chartLine: chartLine ?? this.chartLine,
      chartFillTop: chartFillTop ?? this.chartFillTop,
      chartFillBottom: chartFillBottom ?? this.chartFillBottom,
      inRangeColor: inRangeColor ?? this.inRangeColor,
      inRangeTrack: inRangeTrack ?? this.inRangeTrack,
      hypoAlert: hypoAlert ?? this.hypoAlert,
      hypoSurface: hypoSurface ?? this.hypoSurface,
      hypoText: hypoText ?? this.hypoText,
      hyperAlert: hyperAlert ?? this.hyperAlert,
      hyperSurface: hyperSurface ?? this.hyperSurface,
      hyperText: hyperText ?? this.hyperText,
      okGreen: okGreen ?? this.okGreen,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      scaffoldBg: Color.lerp(scaffoldBg, other.scaffoldBg, t)!,
      cardPrimary: Color.lerp(cardPrimary, other.cardPrimary, t)!,
      cardHero: Color.lerp(cardHero, other.cardHero, t)!,
      cardSubtle: Color.lerp(cardSubtle, other.cardSubtle, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      pillSurface: Color.lerp(pillSurface, other.pillSurface, t)!,
      onPillSurface: Color.lerp(onPillSurface, other.onPillSurface, t)!,
      chartLine: Color.lerp(chartLine, other.chartLine, t)!,
      chartFillTop: Color.lerp(chartFillTop, other.chartFillTop, t)!,
      chartFillBottom: Color.lerp(chartFillBottom, other.chartFillBottom, t)!,
      inRangeColor: Color.lerp(inRangeColor, other.inRangeColor, t)!,
      inRangeTrack: Color.lerp(inRangeTrack, other.inRangeTrack, t)!,
      hypoAlert: Color.lerp(hypoAlert, other.hypoAlert, t)!,
      hypoSurface: Color.lerp(hypoSurface, other.hypoSurface, t)!,
      hypoText: Color.lerp(hypoText, other.hypoText, t)!,
      hyperAlert: Color.lerp(hyperAlert, other.hyperAlert, t)!,
      hyperSurface: Color.lerp(hyperSurface, other.hyperSurface, t)!,
      hyperText: Color.lerp(hyperText, other.hyperText, t)!,
      okGreen: Color.lerp(okGreen, other.okGreen, t)!,
    );
  }
}

class AppTypography {
  static const String fontFamily = 'Inter';
  static const List<String> fallbackFonts = ['Roboto', 'sans-serif'];

  static TextTheme buildTextTheme(AppPalette p) {
    return TextTheme(
      // Headline principal: Glicose atual (legível, sem peso agressivo)
      displayLarge: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 58,
        fontWeight: FontWeight.w600,
        height: 1.02,
        letterSpacing: -1.4,
        color: p.textPrimary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      // Destaque secundário (previsão 30m, risco desporto, TIR)
      headlineMedium: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 21,
        fontWeight: FontWeight.w600,
        height: 1.25,
        letterSpacing: -0.3,
        color: p.textPrimary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      // Título AppBar
      titleLarge: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        height: 1.25,
        letterSpacing: -0.2,
        color: p.textPrimary,
      ),
      // Títulos de secções / cartões
      titleMedium: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 15,
        fontWeight: FontWeight.w600,
        height: 1.3,
        letterSpacing: -0.1,
        color: p.textPrimary,
      ),
      // Subtítulo claro e confortável
      bodyLarge: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.45,
        color: p.textPrimary,
      ),
      // Labels secundárias suaves
      bodyMedium: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 13.5,
        fontWeight: FontWeight.w400,
        height: 1.4,
        color: p.textSecondary,
      ),
      // Legendas / texto auxiliar discreto
      bodySmall: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 12,
        fontWeight: FontWeight.w400,
        height: 1.35,
        letterSpacing: 0.05,
        color: p.textSecondary,
      ),
      labelLarge: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        height: 1.25,
        color: p.textPrimary,
      ),
      labelMedium: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        height: 1.25,
        color: p.textSecondary,
      ),
      labelSmall: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fallbackFonts,
        fontSize: 11,
        fontWeight: FontWeight.w500,
        height: 1.25,
        letterSpacing: 0.1,
        color: p.textMuted,
      ),
    );
  }
}

class AppThemeFactory {
  static final ColorScheme _espressoDarkScheme = ColorScheme.fromSeed(
    seedColor: EspressoPalette.cardBrown,
    brightness: Brightness.dark,
    primary: EspressoPalette.peachAccent,
    onPrimary: EspressoPalette.darkPillText,
    secondary: EspressoPalette.sandAccent,
    onSecondary: EspressoPalette.darkPillText,
    surface: EspressoPalette.cardEspresso,
    onSurface: EspressoPalette.creamText,
  );

  static final ColorScheme _espressoLightScheme = ColorScheme.fromSeed(
    seedColor: EspressoPalette.cardBrown,
    brightness: Brightness.light,
    primary: AppPalette.espressoLight.accent,
    onPrimary: AppPalette.espressoLight.onAccent,
    secondary: AppPalette.espressoLight.textSecondary,
    onSecondary: Colors.white,
    surface: AppPalette.espressoLight.cardPrimary,
    onSurface: AppPalette.espressoLight.textPrimary,
  );

  static ThemeData buildTheme({
    required AppColorPreset preset,
    required Brightness brightness,
    ColorScheme? dynamicLight,
    ColorScheme? dynamicDark,
  }) {
    final ColorScheme? rawDynamic =
        brightness == Brightness.dark ? dynamicDark : dynamicLight;

    ColorScheme? alignedDynamic;
    if (preset == AppColorPreset.system && rawDynamic != null) {
      alignedDynamic = rawDynamic.brightness == brightness
          ? rawDynamic
          : ColorScheme.fromSeed(
              seedColor: rawDynamic.primary,
              brightness: brightness,
            );
    }

    final bool useDynamic = alignedDynamic != null;

    final AppPalette palette = useDynamic
        ? AppPalette.fromDynamicScheme(alignedDynamic, brightness: brightness)
        : (brightness == Brightness.dark
            ? AppPalette.espressoDark
            : AppPalette.espressoLight);

    final ColorScheme baseScheme = useDynamic
        ? alignedDynamic
        : (brightness == Brightness.dark
            ? _espressoDarkScheme
            : _espressoLightScheme);

    final ColorScheme scheme = baseScheme.copyWith(
      brightness: brightness,
      surface: palette.cardPrimary,
      onSurface: palette.textPrimary,
      primary: palette.accent,
      onPrimary: palette.onAccent,
      error: palette.hypoAlert,
    );

    assert(scheme.brightness == brightness);
    final textTheme = AppTypography.buildTextTheme(palette);

    return ThemeData(
      useMaterial3: true,
      brightness: scheme.brightness,
      fontFamily: AppTypography.fontFamily,
      fontFamilyFallback: AppTypography.fallbackFonts,
      colorScheme: scheme,
      textTheme: textTheme,
      scaffoldBackgroundColor: palette.scaffoldBg,
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: palette.scaffoldBg,
        foregroundColor: palette.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: palette.cardPrimary,
        indicatorColor: palette.cardHero,
        surfaceTintColor: Colors.transparent,
        height: 70,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return textTheme.labelSmall!.copyWith(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? palette.accent : palette.textSecondary,
          );
        }),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        side: BorderSide(color: palette.borderSubtle),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: palette.cardHero,
        contentTextStyle: textTheme.bodyMedium!.copyWith(
          color: palette.textPrimary,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      extensions: [palette],
    );
  }
}
