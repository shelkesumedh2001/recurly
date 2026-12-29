import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/services/app_icon_service.dart';
import 'package:monthglass/widgets/app_icon_picker.dart';

void main() {
  late String stored;
  late List<String> selected;
  late bool fail;

  setUp(() {
    stored = 'hourglass';
    selected = [];
    fail = false;
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(AppIconService.channel, (call) async {
      if (call.method == 'getIcon') return stored;
      if (fail) throw PlatformException(code: 'switch_failed');
      stored = call.arguments as String;
      selected.add(stored);
      return null;
    });
  });

  Future<void> openPicker(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppIconPicker(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('choosing the other icon switches to it and closes',
      (tester) async {
    await openPicker(tester);
    await tester.tap(find.text('Calendar'));
    await tester.pumpAndSettle();

    expect(selected, ['calendar']);
    expect(find.byType(AppIconPicker), findsNothing);
    expect(await const AppIconService().current(), AppIcon.calendar);
  });

  testWidgets('choosing the current icon changes nothing', (tester) async {
    await openPicker(tester);
    await tester.tap(find.text('Hourglass'));
    await tester.pumpAndSettle();

    expect(selected, isEmpty);
    expect(find.byType(AppIconPicker), findsNothing);
  });

  testWidgets('a failed switch keeps the picker open', (tester) async {
    fail = true;
    await openPicker(tester);
    await tester.tap(find.text('Calendar'));
    await tester.pump(const Duration(seconds: 10));

    expect(selected, isEmpty);
    expect(find.byType(AppIconPicker), findsOneWidget);
  });

  test('an unknown stored icon falls back to the default', () async {
    stored = 'retired';
    expect(await const AppIconService().current(), AppIcon.hourglass);
  });

  test('reminders open the app itself, not one of its launcher icons', () {
    // A reminder keeps what it opened when it was shown, and choosing the
    // other icon switches the first one off.
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final activity = RegExp('<activity .*?</activity>', dotAll: true)
        .firstMatch(manifest.replaceAll(RegExp(r'\s+'), ' '))!
        .group(0)!;
    expect(activity, contains('android:name=".AppActivity"'));
    expect(activity, contains('android.intent.action.MAIN'));
    expect(activity, contains('android.intent.category.INFO'));
    expect(activity, isNot(contains('android.intent.category.LAUNCHER')));
  });

  test('the app gets its own theme from every launcher icon', () {
    // Flutter looks for it in the entry the app was opened with, and would
    // stay with the launch theme.
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final icons = RegExp('<activity-alias .*?</activity-alias>', dotAll: true)
        .allMatches(manifest.replaceAll(RegExp(r'\s+'), ' '))
        .map((match) => match.group(0)!);
    expect(icons, hasLength(2));
    expect(
      icons,
      everyElement(
        contains(
          'android:name="io.flutter.embedding.android.NormalTheme" '
          'android:resource="@style/NormalTheme"',
        ),
      ),
    );
  });
}
