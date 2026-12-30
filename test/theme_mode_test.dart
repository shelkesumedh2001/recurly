import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/theme_preferences.dart';
import 'package:monthglass/services/theme_service.dart';
import 'package:monthglass/theme/theme_presets.dart';

void main() {
  test('every theme runs in its own brightness', () {
    for (final preset in ThemePresets.all) {
      final mode = ThemeService()
          .getThemeMode(ThemePreferences(themePresetId: preset.id));
      expect(
        mode,
        preset.isSystem
            ? ThemeMode.system
            : preset.brightness == Brightness.light
                ? ThemeMode.light
                : ThemeMode.dark,
        reason: preset.id,
      );
    }
  });
}
