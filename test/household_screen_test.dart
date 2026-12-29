import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/app_preferences.dart';
import 'package:monthglass/models/household.dart';
import 'package:monthglass/models/user_profile.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/screens/household_screen.dart';
import 'package:monthglass/services/account_ledger.dart';

import 'helpers/fakes.dart';

class _FakeUser extends Fake implements User {
  @override
  String get uid => 'ana';
}

class _FakePreferences extends StateNotifier<AppPreferences>
    implements PreferencesNotifier {
  _FakePreferences(super.state);

  @override
  Future<void> setPartnerLabel(String label) async =>
      state = state.copyWith(partnerLabel: label);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('renaming a member starts from the name shown for them',
      (tester) async {
    final box = await memoryBox<dynamic>('household-ledger');
    AccountLedger().debugSetBox(box);
    addTearDown(() => AccountLedger().debugSetBox(null));
    // Someone who has left; Cara came after them.
    await AccountLedger().setNamedMember('ben');
    final preferences = _FakePreferences(AppPreferences(partnerLabel: 'Benny'));
    final now = DateTime(2026, 12, 29);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentFirebaseUserProvider.overrideWithValue(_FakeUser()),
          preferencesProvider.overrideWith((ref) => preferences),
          currentUserProfileProvider.overrideWith(
            (ref) => Stream.value(
              UserProfile(
                uid: 'ana',
                displayName: 'Ana',
                email: 'ana@example.com',
                householdId: 'h1',
                createdAt: now,
                updatedAt: now,
              ),
            ),
          ),
          currentHouseholdProvider.overrideWith(
            (ref) => Stream.value(
              Household(
                id: 'h1',
                name: 'Home',
                createdBy: 'ana',
                inviteCode: 'ABC234',
                members: const ['ana', 'cara'],
                memberNames: const {'ana': 'Ana', 'cara': 'Cara'},
                createdAt: now,
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: HouseholdScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Cara'), findsOneWidget);

    Future<void> rename(String? to) async {
      await tester.tap(find.byTooltip('Rename'));
      await tester.pumpAndSettle();
      if (to != null) await tester.enterText(find.byType(TextField), to);
      await tester.runAsync(() => tester.tap(find.text('Save')));
      await tester.pumpAndSettle();
    }

    // Saved as it is, the name stays the one they gave themselves.
    await rename(null);
    expect(AccountLedger().namedMember, 'ben');
    expect(find.text('Cara'), findsOneWidget);

    await rename('Flatmate');
    expect(AccountLedger().namedMember, 'cara');
    expect(find.text('Flatmate'), findsOneWidget);
  });
}
