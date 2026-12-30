import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/theme_preferences.dart';
import 'package:monthglass/providers/currency_providers.dart';
import 'package:monthglass/services/theme_service.dart';
import 'package:monthglass/theme/app_tokens.dart';
import 'package:monthglass/theme/theme_presets.dart';
import 'package:monthglass/widgets/rates_warning.dart';

/// Colours that are used as text must be readable where they are used.
void main() {
  Color tinted(Color color, Color on, double alpha) =>
      Color.alphaBlend(color.withValues(alpha: alpha), on);

  ThemeData themeOf(ThemePreset preset, {String? accent}) {
    final prefs = ThemePreferences(
      themePresetId: preset.id,
      customAccentColorHex: accent,
    );
    return preset.brightness == Brightness.light
        ? ThemeService().generateLightTheme(prefs)
        : ThemeService().generateDarkTheme(prefs);
  }

  testWidgets('an example in an empty field is not taken for an entry',
      (tester) async {
    for (final p in ThemePresets.all) {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(p.id),
          theme: themeOf(p),
          home: const Scaffold(
            body: TextField(decoration: InputDecoration(hintText: '0.00')),
          ),
        ),
      );
      final example = tester.widget<Text>(find.text('0.00')).style!.color!;
      expect(
        contrastRatio(example, p.textColor),
        greaterThanOrEqualTo(1.9),
        reason: '${p.id}: too close to what is typed',
      );
      expect(
        contrastRatio(example, p.cardColor),
        greaterThanOrEqualTo(4.5),
        reason: p.id,
      );
    }
  });

  testWidgets('what is wrong with a field can be read to the end',
      (tester) async {
    const error = 'Pick when this bills next so reminders land on the right day';
    await tester.pumpWidget(
      MaterialApp(
        theme: themeOf(ThemePresets.all.first),
        home: const Center(
          child: SizedBox(
            width: 400,
            child: Material(
              child: TextField(decoration: InputDecoration(errorText: error)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final text = tester.renderObject<RenderParagraph>(find.text(error));
    expect(text.didExceedMaxLines, isFalse);
  });

  test('a field with an error keeps its outline, in red', () {
    for (final p in ThemePresets.all) {
      final theme = themeOf(p);
      final fields = theme.inputDecorationTheme;
      for (final border in [fields.errorBorder, fields.focusedErrorBorder]) {
        expect(border!.borderSide.style, BorderStyle.solid, reason: p.id);
        expect(border.borderSide.color, theme.colorScheme.error);
      }
    }
  });

  test('text colours reach 4.5:1 on the light themes', () {
    for (final p in ThemePresets.all) {
      if (p.brightness != Brightness.light) continue;
      for (final (name, color) in [
        ('accent', p.accentColor),
        ('expense', p.expenseColor),
        ('income', p.incomeColor),
        ('warning', p.warningColor),
        ('subtext', p.subtextColor),
      ]) {
        expect(
          contrastRatio(color, p.backgroundColor),
          greaterThanOrEqualTo(4.5),
          reason: '${p.id} $name on the background',
        );
        if (name == 'subtext') continue;
        // Analytics tiles and the trial banner: the colour on a 10% tint.
        expect(
          contrastRatio(color, tinted(color, p.backgroundColor, 0.1)),
          greaterThanOrEqualTo(4.5),
          reason: '${p.id} $name on its own tint',
        );
      }
      // Selected Analytics tab: 20% tint on a card.
      expect(
        contrastRatio(p.accentColor, tinted(p.accentColor, p.cardColor, 0.2)),
        greaterThanOrEqualTo(4.5),
        reason: '${p.id} selected tab',
      );
    }
  });

  testWidgets('the warning about missing rates is readable in every theme',
      (tester) async {
    for (final p in ThemePresets.all) {
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(p.id),
          overrides: [conversionUnavailableProvider.overrideWithValue(true)],
          child: MaterialApp(
            theme: themeOf(p),
            home: const Scaffold(body: RatesUnavailableWarning()),
          ),
        ),
      );
      final text = find.textContaining('Rates unavailable');
      final box = tester
          .widget<Material>(
            find.ancestor(of: text, matching: find.byType(Material)).first,
          )
          .color!;
      final behind = Color.alphaBlend(box, p.backgroundColor);
      expect(
        contrastRatio(tester.widget<Text>(text).style!.color!, behind),
        greaterThanOrEqualTo(4.5),
        reason: p.id,
      );
      expect(
        contrastRatio(tester.widget<Icon>(find.byType(Icon)).color!, behind),
        greaterThanOrEqualTo(3),
        reason: '${p.id} icon',
      );
    }
  });

  test('Undo on a message is readable in every theme', () {
    for (final hex in [null, '#F4A089', '#FFFFFF', '#000000', '#FFEB3B']) {
      for (final p in ThemePresets.all) {
        final scheme = themeOf(p, accent: hex).colorScheme;
        for (final color in [scheme.onInverseSurface, scheme.inversePrimary]) {
          expect(
            contrastRatio(color, scheme.inverseSurface),
            greaterThanOrEqualTo(4.5),
            reason: '${p.id} with $hex',
          );
        }
      }
    }
  });

  test('the add button is readable with any accent colour', () {
    for (final hex in ['#F4A089', '#FFFFFF', '#000000', '#123456', '#FFEB3B']) {
      final prefs = ThemePreferences(customAccentColorHex: hex);
      for (final theme in [
        ThemeService().generateLightTheme(prefs),
        ThemeService().generateDarkTheme(prefs),
      ]) {
        final fab = theme.floatingActionButtonTheme;
        expect(
          contrastRatio(fab.foregroundColor!, fab.backgroundColor!),
          greaterThanOrEqualTo(4.5),
          reason: '$hex ${theme.brightness}',
        );
      }
    }
  });
}
