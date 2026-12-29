import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/app_preferences.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/screens/notification_settings_screen.dart';
import 'package:monthglass/services/notification_service.dart';

class _Allowed implements NotificationService {
  @override
  Future<bool> hasPermission() async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Preferences extends StateNotifier<AppPreferences>
    implements PreferencesNotifier {
  _Preferences() : super(AppPreferences());

  @override
  Future<void> toggleReminder7Days(bool enabled) async =>
      state = state.copyWith(reminder7DaysEnabled: enabled);

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  testWidgets('a reminder is switched by its whole row, named after it',
      (tester) async {
    final preferences = _Preferences();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationServiceProvider.overrideWithValue(_Allowed()),
          preferencesProvider.overrideWith((ref) => preferences),
        ],
        child: const MaterialApp(home: NotificationSettingsScreen()),
      ),
    );
    await tester.pump();
    final before = preferences.state.reminder7DaysEnabled;
    expect(
      tester.getSemantics(find.text('7 days before')),
      isSemantics(
        label: '7 days before\nEarly warning',
        hasToggledState: true,
        isToggled: before,
        hasTapAction: true,
      ),
    );

    await tester.tap(find.text('Early warning'));
    await tester.pump();
    expect(preferences.state.reminder7DaysEnabled, !before);
  });
}
