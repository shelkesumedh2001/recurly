import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/constants.dart';
import 'theme_presets.dart';

/// Corner radius scale. Matches the app's established shape language
/// (cards 20, floating sheets 24, modal sheets 28) so new code and old
/// code agree on the same values.
abstract final class AppRadius {
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double sheet = 28;
}

/// Motion tokens: durations and curves for the whole app.
///
/// Always wrap durations in [AppMotion.of] so animations collapse to zero
/// when the user has reduced motion enabled at the OS level.
abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration base = Duration(milliseconds: 250);
  static const Duration slow = Duration(milliseconds: 400);

  static const Curve curve = Curves.easeOutCubic;
  static const Curve emphasized = Curves.easeInOutCubicEmphasized;

  /// Respect the OS reduced-motion setting.
  static Duration of(BuildContext context, Duration duration) =>
      MediaQuery.of(context).disableAnimations ? Duration.zero : duration;
}

/// Tabular figures for money and dates so digit columns align in lists.
const List<FontFeature> kTabularFigures = [FontFeature.tabularFigures()];

/// Soft accent glow — the app's emphasis/selection signature (originally
/// from the theme picker's selected card). Use sparingly: the hero, the
/// FAB, and small selected controls.
List<BoxShadow> appGlow(
  Color color, {
  double alpha = 0.3,
  double blur = 12,
  double spread = 1,
}) =>
    [
      BoxShadow(
        color: color.withValues(alpha: alpha),
        blurRadius: blur,
        spreadRadius: spread,
      ),
    ];

/// WCAG contrast between two opaque colors, 1 to 21.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// A text and icon color for [background]: [preferred] when it reads well
/// there, otherwise white or near-black, whichever stands out more.
Color readableOn(Color background, {Color preferred = Colors.white}) {
  if (contrastRatio(preferred, background) >= 4.5) return preferred;
  const dark = Color(0xFF1A1514);
  return contrastRatio(Colors.white, background) >=
          contrastRatio(dark, background)
      ? Colors.white
      : dark;
}

/// [color] in the nearest shade that reads well on [background].
Color readableShade(Color color, Color background) {
  final step = contrastRatio(Colors.black, background) >=
          contrastRatio(Colors.white, background)
      ? -0.02
      : 0.02;
  var shade = HSLColor.fromColor(color);
  while (contrastRatio(shade.toColor(), background) < 4.5) {
    final lightness = shade.lightness + step;
    if (lightness < 0 || lightness > 1) break;
    shade = shade.withLightness(lightness);
  }
  return shade.toColor();
}

/// Semantic, preset-aware design tokens.
///
/// This is the single source of truth for colors that carry meaning
/// (spend up/down, renewal urgency, charts). Widgets read it via
/// `AppTokens.of(context)` so every theme preset — and the custom accent —
/// colors the whole app, not just the Material color scheme.
@immutable
class AppTokens extends ThemeExtension<AppTokens> {
  const AppTokens({
    required this.success,
    required this.warning,
    required this.danger,
    required this.chartColors,
    required this.heatmapColors,
  });

  /// Build tokens for a theme preset. The heatmap ramp is derived from the
  /// preset's own surface and expense colors so it stays on-palette.
  factory AppTokens.fromPreset(ThemePreset preset, {required bool isDark}) {
    final heatmapBase = isDark ? preset.cardColor : preset.backgroundColor;
    return AppTokens(
      success: preset.incomeColor,
      warning: preset.warningColor,
      danger: preset.expenseColor,
      chartColors: preset.chartColors,
      heatmapColors: [
        heatmapBase,
        Color.lerp(heatmapBase, preset.expenseColor, 0.3)!,
        Color.lerp(heatmapBase, preset.expenseColor, 0.55)!,
        Color.lerp(heatmapBase, preset.expenseColor, 0.78)!,
        preset.expenseColor,
      ],
    );
  }

  /// Positive money movement (income, savings, on-track budget).
  final Color success;

  /// Caution (renewal approaching, budget nearing its cap).
  final Color warning;

  /// Negative money movement (expense, urgent renewal, budget exceeded).
  final Color danger;

  /// Categorical palette for charts, in draw order.
  final List<Color> chartColors;

  /// Calendar heatmap ramp, no-activity → highest spend.
  final List<Color> heatmapColors;

  /// Color for a renewal happening in [daysUntilRenewal] days.
  Color urgency(int daysUntilRenewal) {
    if (daysUntilRenewal < AppConstants.renewalUrgentThreshold) return danger;
    if (daysUntilRenewal < AppConstants.renewalWarningThreshold) {
      return warning;
    }
    return success;
  }

  /// Categorical chart color for series/category [index].
  /// Chart colour for series [index]. Past the palette (custom categories
  /// come after the 6 built-ins) each extra colour takes the middle of the
  /// next-largest hue gap in this theme's palette, keeping the palette's
  /// tone — the palette used to wrap, so the first custom category was
  /// drawn in Entertainment's colour.
  Color chartColor(int index) {
    final n = chartColors.length;
    if (index < n) return chartColors[index];

    final hues = [for (final c in chartColors) HSLColor.fromColor(c).hue]
      ..sort();
    final gaps = <({double size, double mid})>[
      for (var i = 0; i < n; i++)
        (() {
          final a = hues[i];
          final b = i + 1 < n ? hues[i + 1] : hues[0] + 360;
          return (size: b - a, mid: (a + (b - a) / 2) % 360);
        })(),
    ]..sort((x, y) => y.size.compareTo(x.size));

    final extra = index - n;
    final gap = gaps[extra % gaps.length];
    // Later rounds nudge within the same gap so they still differ.
    final hue = (gap.mid + (extra ~/ gaps.length) * gap.size / 4) % 360;
    return HSLColor.fromColor(chartColors[index % n]).withHue(hue).toColor();
  }

  /// Subtle two-stop gradient around the chart color for [index].
  List<Color> chartGradient(int index) {
    final hsl = HSLColor.fromColor(chartColor(index));
    return [
      hsl.withLightness((hsl.lightness + 0.08).clamp(0.0, 1.0)).toColor(),
      hsl.withLightness((hsl.lightness - 0.08).clamp(0.0, 1.0)).toColor(),
    ];
  }

  /// Tokens for the current theme. Falls back to the default warm palette
  /// when a bare [ThemeData] (e.g. in a widget test) carries no extension.
  static AppTokens of(BuildContext context) =>
      Theme.of(context).extension<AppTokens>() ?? fallback;

  static const AppTokens fallback = AppTokens(
    success: Color(0xFF48A868),
    warning: Color(0xFFFFB366),
    danger: Color(0xFFE74C3C),
    chartColors: ThemePreset.defaultChartColors,
    heatmapColors: [
      Color(0xFF2B2625),
      Color(0xFF5D3A3A),
      Color(0xFF8B4545),
      Color(0xFFB84C4C),
      Color(0xFFE74C3C),
    ],
  );

  @override
  AppTokens copyWith({
    Color? success,
    Color? warning,
    Color? danger,
    List<Color>? chartColors,
    List<Color>? heatmapColors,
  }) {
    return AppTokens(
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      chartColors: chartColors ?? this.chartColors,
      heatmapColors: heatmapColors ?? this.heatmapColors,
    );
  }

  @override
  AppTokens lerp(AppTokens? other, double t) {
    if (other == null) return this;
    return AppTokens(
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      chartColors: [
        for (var i = 0; i < chartColors.length; i++)
          Color.lerp(
            chartColors[i],
            other.chartColors[i % other.chartColors.length],
            t,
          )!,
      ],
      heatmapColors: [
        for (var i = 0; i < heatmapColors.length; i++)
          Color.lerp(
            heatmapColors[i],
            other.heatmapColors[i % other.heatmapColors.length],
            t,
          )!,
      ],
    );
  }
}
