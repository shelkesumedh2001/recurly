import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../models/theme_preferences.dart';
import '../theme/app_tokens.dart';
import '../theme/theme_presets.dart';
import '../utils/constants.dart';

/// Service for managing theme preferences and generating themes
class ThemeService {
  factory ThemeService() => _instance;
  ThemeService._();
  static final ThemeService _instance = ThemeService._();

  Box<ThemePreferences>? _themeBox;
  static const String _preferencesKey = 'theme_preferences';

  /// Initialize the theme service
  Future<void> initialize() async {
    _themeBox = await Hive.openBox<ThemePreferences>(
      AppConstants.themePreferencesBox,
    );
  }

  /// Get current theme preferences
  ThemePreferences getPreferences() {
    return _themeBox?.get(_preferencesKey) ?? ThemePreferences();
  }

  /// Save theme preferences
  Future<void> savePreferences(ThemePreferences preferences) async {
    await _themeBox?.put(_preferencesKey, preferences);
  }

  /// Watch for preference changes
  Stream<BoxEvent>? watchPreferences() {
    return _themeBox?.watch(key: _preferencesKey);
  }

  /// Get the current theme mode
  ThemeMode getThemeMode(ThemePreferences preferences) {
    switch (preferences.themePresetId) {
      case 'system':
        return ThemeMode.system;
      default:
        final preset = ThemePresets.getById(preferences.themePresetId);
        return preset.brightness == Brightness.light
            ? ThemeMode.light
            : ThemeMode.dark;
    }
  }

  /// Get the effective preset based on preferences and system brightness
  ThemePreset getEffectivePreset(ThemePreferences preferences, Brightness systemBrightness) {
    if (preferences.themePresetId == 'system') {
      return ThemePresets.getSystemPreset(systemBrightness);
    }
    return ThemePresets.getById(preferences.themePresetId);
  }

  /// Parse hex color string to Color
  Color? parseHexColor(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    final cleanHex = hex.replaceFirst('#', '');
    if (cleanHex.length != 6) return null;
    try {
      return Color(int.parse('FF$cleanHex', radix: 16));
    } catch (e) {
      return null;
    }
  }

  /// Convert Color to hex string.
  ///
  /// `Color.r/g/b` are normalized 0.0–1.0 doubles (Flutter 3.27+), so they
  /// must be scaled to 0–255 — `.toInt()` on the raw channel floors every
  /// value below 1.0 to 0 and turns almost any color into #000000 (black).
  String colorToHex(Color color) {
    final r = (color.r * 255).round().toRadixString(16).padLeft(2, '0');
    final g = (color.g * 255).round().toRadixString(16).padLeft(2, '0');
    final b = (color.b * 255).round().toRadixString(16).padLeft(2, '0');
    return '#$r$g$b'.toUpperCase();
  }

  /// Generate light theme from preset
  ThemeData generateLightTheme(ThemePreferences preferences) {
    final preset = preferences.themePresetId == 'system'
        ? ThemePresets.light
        : ThemePresets.getById(preferences.themePresetId);

    final effectivePreset = preset.brightness == Brightness.light
        ? preset
        : ThemePresets.light;

    return _buildTheme(effectivePreset, preferences, Brightness.light);
  }

  /// Generate dark theme from preset
  ThemeData generateDarkTheme(ThemePreferences preferences) {
    final preset = preferences.themePresetId == 'system'
        ? ThemePresets.darkWarm
        : ThemePresets.getById(preferences.themePresetId);

    final effectivePreset = preset.brightness == Brightness.dark
        ? preset
        : ThemePresets.darkWarm;

    return _buildTheme(effectivePreset, preferences, Brightness.dark);
  }

  /// Build theme from preset and preferences
  ThemeData _buildTheme(
    ThemePreset preset,
    ThemePreferences preferences,
    Brightness brightness,
  ) {
    final isDark = brightness == Brightness.dark;

    // Use custom accent color if provided, otherwise use preset's accent
    final accentColor = parseHexColor(preferences.customAccentColorHex) ?? preset.accentColor;

    final colorScheme = isDark
        ? _buildDarkColorScheme(preset, accentColor)
        : _buildLightColorScheme(preset, accentColor);

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: preset.backgroundColor,
      brightness: brightness,

      // Semantic, preset-aware tokens (urgency, charts, heatmap)
      extensions: <ThemeExtension<dynamic>>[
        AppTokens.fromPreset(preset, isDark: isDark),
      ],

      // Typography
      textTheme: _buildTextTheme(colorScheme, preset),

      // Card theme
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: isDark
                ? preset.cardColor.withValues(alpha: 0.5)
                : colorScheme.outline.withValues(alpha: 0.1),
            width: 1,
          ),
        ),
        color: preset.cardColor,
        margin: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacing16,
          vertical: AppConstants.spacing8,
        ),
      ),

      // FAB theme
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
        elevation: 4,
        backgroundColor: accentColor,
        foregroundColor: colorScheme.onPrimary,
      ),

      // Bottom sheet theme
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: preset.cardColor,
        modalBackgroundColor: preset.cardColor,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(28),
            topRight: Radius.circular(28),
          ),
        ),
        // showDragHandle deliberately NOT set here: most sheets draw their
        // own handle inside a floating card, and the framework handle would
        // stack a second one above it. Sheets without a hand-rolled handle
        // pass showDragHandle: true at the call site.
        dragHandleColor: preset.subtextColor.withValues(alpha: 0.3),
      ),

      // Input decoration theme
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark
            ? preset.cardColor.withValues(alpha: 0.7)
            : colorScheme.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: colorScheme.outline.withValues(alpha: 0.1),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: accentColor.withValues(alpha: 0.8),
            width: 2,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colorScheme.error, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
        hintStyle: TextStyle(color: preset.subtextColor),
        helperMaxLines: 3,
        errorMaxLines: 3,
      ),

      // App bar theme
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: preset.backgroundColor,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: preset.textColor,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          letterSpacing: -0.5,
        ),
        iconTheme: IconThemeData(color: preset.textColor),
      ),

      // Navigation bar theme
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: preset.backgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        indicatorColor: accentColor.withValues(alpha: 0.2),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: accentColor,
            );
          }
          return TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: preset.subtextColor,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: accentColor, size: 24);
          }
          return IconThemeData(color: preset.subtextColor, size: 24);
        }),
      ),

      // Navigation rail (wide windows) — same look as the bottom bar.
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: preset.backgroundColor,
        elevation: 0,
        indicatorColor: accentColor.withValues(alpha: 0.2),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
        selectedLabelTextStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: accentColor,
        ),
        unselectedLabelTextStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: preset.subtextColor,
        ),
        selectedIconTheme: IconThemeData(color: accentColor, size: 24),
        unselectedIconTheme:
            IconThemeData(color: preset.subtextColor, size: 24),
      ),

      // List tile theme
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacing20,
          vertical: 4,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        tileColor: Colors.transparent,
      ),

      // Divider theme
      dividerTheme: DividerThemeData(
        color: colorScheme.outline.withValues(alpha: 0.1),
        thickness: 1,
        space: 1,
      ),

      // Switch theme
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return accentColor;
          }
          return preset.subtextColor;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return accentColor.withValues(alpha: 0.3);
          }
          return preset.subtextColor.withValues(alpha: 0.2);
        }),
      ),

      // Page transitions
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
    );
  }

  ColorScheme _buildDarkColorScheme(ThemePreset preset, Color accentColor) {
    return ColorScheme(
      brightness: Brightness.dark,
      primary: accentColor,
      // A custom accent can be any color, dark ones included.
      onPrimary: readableOn(accentColor, preferred: preset.backgroundColor),
      primaryContainer: accentColor.withValues(alpha: 0.2),
      onPrimaryContainer: accentColor,
      secondary: preset.incomeColor,
      onSecondary: Colors.white,
      secondaryContainer: preset.incomeColor.withValues(alpha: 0.2),
      onSecondaryContainer: preset.incomeColor,
      tertiary: preset.warningColor,
      onTertiary: preset.backgroundColor,
      tertiaryContainer: preset.warningColor.withValues(alpha: 0.2),
      onTertiaryContainer: preset.warningColor,
      error: preset.expenseColor,
      onError: Colors.white,
      errorContainer: preset.expenseColor.withValues(alpha: 0.2),
      // Not the red itself: on its own tint it can hardly be read.
      onErrorContainer: preset.textColor,
      surface: preset.backgroundColor,
      onSurface: preset.textColor,
      surfaceContainerHighest: preset.cardColor.withValues(alpha: 0.8),
      surfaceContainerHigh: preset.cardColor,
      surfaceContainer: preset.cardColor,
      surfaceContainerLow: preset.backgroundColor,
      surfaceContainerLowest: preset.backgroundColor,
      outline: preset.subtextColor,
      outlineVariant: preset.cardColor,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: preset.textColor,
      onInverseSurface: preset.backgroundColor,
      // "Undo" on a message.
      inversePrimary: readableShade(accentColor, preset.textColor),
    );
  }

  ColorScheme _buildLightColorScheme(ThemePreset preset, Color accentColor) {
    return ColorScheme.fromSeed(
      seedColor: accentColor,
      brightness: Brightness.light,
      surface: preset.backgroundColor,
      surfaceContainer: preset.cardColor,
      primary: accentColor,
      onPrimary: readableOn(accentColor),
      secondary: preset.incomeColor,
      tertiary: preset.warningColor,
      error: preset.expenseColor,
    );
  }

  TextTheme _buildTextTheme(ColorScheme colorScheme, ThemePreset preset) {
    return TextTheme(
      // Display/headline/title carry money and dates — tabular figures keep
      // digit columns aligned in lists and stats.
      displayLarge: TextStyle(
        fontSize: 48,
        fontWeight: FontWeight.w700,
        letterSpacing: -1.5,
        height: 1.1,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      displayMedium: TextStyle(
        fontSize: 36,
        fontWeight: FontWeight.w700,
        letterSpacing: -1,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      headlineLarge: TextStyle(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      headlineMedium: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      headlineSmall: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        letterSpacing: 0,
        fontFeatures: kTabularFigures,
        color: preset.textColor,
      ),
      titleSmall: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.1,
        color: preset.textColor,
      ),
      bodyLarge: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.normal,
        letterSpacing: 0.1,
        color: preset.textColor,
      ),
      bodyMedium: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.normal,
        letterSpacing: 0.1,
        color: preset.textColor,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.normal,
        letterSpacing: 0.2,
        color: preset.subtextColor,
      ),
      labelLarge: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.1,
        color: preset.textColor,
      ),
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.3,
        color: preset.subtextColor,
      ),
      labelSmall: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.3,
        color: preset.subtextColor,
      ),
    );
  }

  /// Close the service
  Future<void> close() async {
    await _themeBox?.close();
  }
}
