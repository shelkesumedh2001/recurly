import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:monthglass/models/app_preferences.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/screens/join_household_screen.dart';
import 'package:monthglass/services/database_service.dart';
import 'package:monthglass/services/household_service.dart';
import 'package:monthglass/services/preferences_service.dart';
import 'package:monthglass/utils/constants.dart';
import 'package:monthglass/utils/error_text.dart';

import 'helpers/fakes.dart';

const _offline = "Couldn't reach the server. Check your connection and try again.";

/// Can't be reached. Anything but the check for that is an error.
class _NoConnection extends Fake implements HouseholdService {
  @override
  Future<void> ensureOnline(String uid) async => throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
        message: 'The service is currently unavailable.',
      );
}

void main() {
  test('an error is put in words', () {
    expect(errorText(TimeoutException('', const Duration(seconds: 1))), _offline);
    expect(errorText(Exception('Invalid invite code')), 'Invalid invite code');
    expect(
      errorText(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Not allowed.',
        ),
      ),
      "That didn't work: Not allowed.",
    );
  });

  group('without a connection', () {
    setUp(() async {
      DatabaseService.registerAdapters();
      await memoryBox<AppPreferences>(AppConstants.settingsBox);
      await PreferencesService().initialize();
    });

    tearDown(Hive.close);

    testWidgets('joining says so, and leaves the subscriptions alone',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          currentFirebaseUserProvider.overrideWithValue(FakeUser('uid-me')),
          householdServiceProvider.overrideWithValue(_NoConnection()),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: JoinHouseholdScreen()),
        ),
      );
      await tester.enterText(find.byType(TextField), 'ABC234');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Join household'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Only the ones I split'));
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(_offline), findsOneWidget);
      expect(find.text('Join household'), findsWidgets);
      expect(container.read(preferencesProvider).householdShareAll, isTrue);
    });
  });
}
