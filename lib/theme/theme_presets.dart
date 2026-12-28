import 'package:flutter/material.dart';

/// Theme preset definition
class ThemePreset {
  const ThemePreset({
    required this.id,
    required this.name,
    required this.description,
    required this.brightness,
    required this.backgroundColor,
    required this.cardColor,
    required this.accentColor,
    required this.expenseColor,
    required this.incomeColor,
    required this.warningColor,
    required this.textColor,
    required this.subtextColor,
    this.chartColors = defaultChartColors,
    this.widgetAccent,
    this.isSystem = false,
    this.isPremium = false,
  });

  /// Vibrant categorical palette used by the warm presets.
  static const List<Color> defaultChartColors = [
    Color(0xFFEF6F5C), // Warm coral red
    Color(0xFF8E6FBF), // Rich violet
    Color(0xFF2BBCC4), // Vibrant teal
    Color(0xFFE0608A), // Berry pink
    Color(0xFFF5A142), // Golden amber
    Color(0xFF3DAE7E), // Emerald green
  ];

  final String id;
  final String name;
  final String description;
  final Brightness brightness;
  final Color backgroundColor;
  final Color cardColor;
  final Color accentColor;
  final Color expenseColor;
  final Color incomeColor;
  final Color warningColor;
  final Color textColor;
  final Color subtextColor;

  /// Categorical chart palette tuned to this preset's hue family.
  final List<Color> chartColors;

  /// Accent for the home-screen widgets when it differs from [accentColor]
  /// (which also has to work as a text colour).
  final Color? widgetAccent;
  final bool isSystem;
  final bool isPremium;

  /// Get icon for this preset
  IconData get icon {
    switch (id) {
      case 'system':
        return Icons.brightness_auto;
      case 'monthglass':
      case 'monthglass_light':
        return Icons.hourglass_bottom;
      case 'light':
        return Icons.light_mode;
      case 'dark_warm':
        return Icons.local_fire_department;
      case 'dark_cool':
        return Icons.ac_unit;
      case 'amoled':
        return Icons.nights_stay;
      case 'sunset':
        return Icons.wb_twilight;
      case 'ocean':
        return Icons.water;
      case 'forest':
        return Icons.forest;
      default:
        return Icons.palette;
    }
  }
}

/// All available theme presets
class ThemePresets {
  // === SYSTEM THEME ===
  static const system = ThemePreset(
    id: 'system',
    name: 'System Default',
    description: 'Follow your device theme',
    brightness: Brightness.dark, // Placeholder - actual depends on system
    backgroundColor: Color(0xFF1A1514),
    cardColor: Color(0xFF2B2625),
    accentColor: Color(0xFFF4A089),
    expenseColor: Color(0xFFE74C3C),
    incomeColor: Color(0xFF48A868),
    warningColor: Color(0xFFFFB366),
    textColor: Color(0xFFF5F0EB),
    subtextColor: Color(0xFFABA6A3),
    isSystem: true,
  );

  // === MONTHGLASS (the app icon's colours) ===
  static const monthglass = ThemePreset(
    id: 'monthglass',
    name: 'Monthglass',
    description: 'Amber on deep pine',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF0C2F2E),
    cardColor: Color(0xFF133E3C),
    accentColor: Color(0xFFF5B133),
    expenseColor: Color(0xFFFF7A66),
    incomeColor: Color(0xFF6FCF97),
    warningColor: Color(0xFFFFD27A),
    textColor: Color(0xFFFBF3E4),
    subtextColor: Color(0xFF9DB5AF),
  );

  static const monthglassLight = ThemePreset(
    id: 'monthglass_light',
    name: 'Monthglass Light',
    description: 'Pine and amber on cream',
    brightness: Brightness.light,
    backgroundColor: Color(0xFFFBF6EC),
    cardColor: Color(0xFFFFFFFF),
    // Amber is unreadable as text on cream, so pine leads here and the
    // widgets keep the amber.
    accentColor: Color(0xFF12615C),
    widgetAccent: Color(0xFFF5B133),
    expenseColor: Color(0xFFB23A25),
    incomeColor: Color(0xFF1F7040),
    warningColor: Color(0xFF8F5200),
    textColor: Color(0xFF0B2625),
    subtextColor: Color(0xFF5F6F6C),
  );

  // === LIGHT THEME ===
  static const light = ThemePreset(
    id: 'light',
    name: 'Light',
    description: 'Clean and bright',
    brightness: Brightness.light,
    backgroundColor: Color(0xFFFAF8F5),
    cardColor: Color(0xFFFFFFFF),
    // Peach is unreadable as text on white, so a deeper terracotta leads
    // here and the widgets keep the peach.
    accentColor: Color(0xFFA0452A),
    widgetAccent: Color(0xFFF4A089),
    expenseColor: Color(0xFFB23A25),
    incomeColor: Color(0xFF1F7040),
    warningColor: Color(0xFF8F5200),
    textColor: Color(0xFF1A1514),
    subtextColor: Color(0xFF6B6866),
  );

  // === DARK WARM (Current Default) ===
  static const darkWarm = ThemePreset(
    id: 'dark_warm',
    name: 'Dark Warm',
    description: 'Cozy brown tones',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF1A1514),
    cardColor: Color(0xFF2B2625),
    accentColor: Color(0xFFF4A089),
    expenseColor: Color(0xFFE74C3C),
    incomeColor: Color(0xFF48A868),
    warningColor: Color(0xFFFFB366),
    textColor: Color(0xFFF5F0EB),
    subtextColor: Color(0xFFABA6A3),
  );

  // === DARK COOL ===
  static const darkCool = ThemePreset(
    id: 'dark_cool',
    name: 'Dark Cool',
    description: 'Modern blue tones',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF12151A),
    cardColor: Color(0xFF1E2228),
    accentColor: Color(0xFF64B5F6),
    expenseColor: Color(0xFFEF5350),
    incomeColor: Color(0xFF66BB6A),
    warningColor: Color(0xFFFFB74D),
    textColor: Color(0xFFE8EAED),
    subtextColor: Color(0xFF9AA0A6),
    chartColors: [
      Color(0xFF64B5F6), // Sky blue
      Color(0xFF9575CD), // Soft violet
      Color(0xFF4DB6AC), // Teal
      Color(0xFFF06292), // Rose
      Color(0xFFFFB74D), // Amber
      Color(0xFF81C784), // Green
    ],
  );

  // === AMOLED BLACK ===
  static const amoled = ThemePreset(
    id: 'amoled',
    name: 'AMOLED Black',
    description: 'Pure black for OLED',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF000000),
    cardColor: Color(0xFF121212),
    accentColor: Color(0xFFF4A089),
    expenseColor: Color(0xFFFF5252),
    incomeColor: Color(0xFF69F0AE),
    warningColor: Color(0xFFFFD740),
    textColor: Color(0xFFFFFFFF),
    subtextColor: Color(0xFFB3B3B3),
  );

  // === SUNSET ===
  static const sunset = ThemePreset(
    id: 'sunset',
    name: 'Sunset',
    description: 'Warm orange gradients',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF1A1210),
    cardColor: Color(0xFF2B201A),
    accentColor: Color(0xFFFF8A65),
    expenseColor: Color(0xFFFF5252),
    incomeColor: Color(0xFF81C784),
    warningColor: Color(0xFFFFCA28),
    textColor: Color(0xFFFFF3E0),
    subtextColor: Color(0xFFBCAAA4),
    isPremium: false,
  );

  // === OCEAN ===
  static const ocean = ThemePreset(
    id: 'ocean',
    name: 'Ocean',
    description: 'Deep sea blues',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF0D1B2A),
    cardColor: Color(0xFF1B2838),
    accentColor: Color(0xFF4DD0E1),
    expenseColor: Color(0xFFFF7043),
    incomeColor: Color(0xFF80CBC4),
    warningColor: Color(0xFFFFE082),
    textColor: Color(0xFFE0F7FA),
    // Blue-grey, not cyan: unselected nav tabs read as selected when
    // this sat next to the aqua accent.
    subtextColor: Color(0xFF90A4AE),
    chartColors: [
      Color(0xFF4DD0E1), // Aqua
      Color(0xFF7986CB), // Indigo
      Color(0xFF66BB6A), // Sea green (was #80CBC4 — too close to Aqua)
      Color(0xFFBA68C8), // Orchid
      Color(0xFFFFD54F), // Sand
      Color(0xFFFF8A65), // Coral
    ],
    isPremium: false,
  );

  // === FOREST ===
  static const forest = ThemePreset(
    id: 'forest',
    name: 'Forest',
    description: 'Natural green tones',
    brightness: Brightness.dark,
    backgroundColor: Color(0xFF121A14),
    cardColor: Color(0xFF1E2920),
    accentColor: Color(0xFF81C784),
    expenseColor: Color(0xFFE57373),
    incomeColor: Color(0xFFA5D6A7),
    warningColor: Color(0xFFFFD54F),
    textColor: Color(0xFFE8F5E9),
    // Grey-green, not leaf green — same issue as Ocean.
    subtextColor: Color(0xFFA3ADA5),
    chartColors: [
      Color(0xFF81C784), // Leaf green
      Color(0xFFAED581), // Spring green
      Color(0xFF4DB6AC), // Teal
      Color(0xFFFFB74D), // Amber
      Color(0xFFA1887F), // Bark
      Color(0xFF7986CB), // Bluebell
    ],
    isPremium: false,
  );

  /// Get all available presets
  static List<ThemePreset> get all => [
    system,
    monthglass,
    monthglassLight,
    light,
    darkWarm,
    darkCool,
    amoled,
    sunset,
    ocean,
    forest,
  ];

  /// Get preset by ID
  static ThemePreset getById(String id) {
    return all.firstWhere(
      (preset) => preset.id == id,
      orElse: () => darkWarm,
    );
  }

  /// Get the effective preset for system theme
  static ThemePreset getSystemPreset(Brightness systemBrightness) {
    return systemBrightness == Brightness.dark ? darkWarm : light;
  }
}
