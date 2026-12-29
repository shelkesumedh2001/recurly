import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/household.dart';
import 'package:monthglass/models/user_profile.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/services/household_service.dart';

class _FakeUser extends Fake implements User {
  @override
  String get uid => 'me';
}

class _FakeHouseholdService extends Fake implements HouseholdService {
  final writes = <String>[];

  @override
  Future<void> updateMemberName(String uid, String householdId, String name) async =>
      writes.add('$householdId/$uid/$name');
}

void main() {
  group('memberNameFor', () {
    test('name, then the email prefix, then Member', () {
      expect(memberNameFor(name: ' Sam ', email: 'x@y.com'), 'Sam');
      expect(memberNameFor(name: ' ', email: 'x@y.com'), 'x');
      expect(memberNameFor(), 'Member');
    });
  });

  group('memberNameSyncProvider', () {
    Future<List<String>> run({
      String profileName = 'Sam',
      String? householdId = 'h1',
      List<String> members = const ['me', 'other'],
      Map<String, String> names = const {'me': 'sam01', 'other': 'Alex'},
    }) async {
      final service = _FakeHouseholdService();
      final now = DateTime(2026, 12, 16);
      final container = ProviderContainer(
        overrides: [
          currentFirebaseUserProvider.overrideWithValue(_FakeUser()),
          currentUserProfileProvider.overrideWith(
            (ref) => Stream.value(
              UserProfile(
                uid: 'me',
                displayName: profileName,
                email: 'sam01@example.com',
                householdId: householdId,
                createdAt: now,
                updatedAt: now,
              ),
            ),
          ),
          currentHouseholdProvider.overrideWith(
            (ref) => Stream.value(
              Household(
                id: 'h1',
                name: 'Flat',
                createdBy: 'other',
                members: members,
                memberNames: names,
                inviteCode: 'ABC123',
                createdAt: now,
              ),
            ),
          ),
          householdServiceProvider.overrideWithValue(service),
          partnerLabelProvider.overrideWithValue('Partner'),
        ],
      );
      addTearDown(container.dispose);
      container.listen(memberNameSyncProvider, (_, __) {});
      await container.read(currentUserProfileProvider.future);
      await container.read(currentHouseholdProvider.future);
      await Future<void>.delayed(Duration.zero);
      container.read(memberNameSyncProvider);
      return service.writes;
    }

    test('passes on a name set after joining', () async {
      expect(await run(), ['h1/me/Sam']);
    });
    test('fills in a missing entry', () async {
      expect(await run(names: const {'other': 'Alex'}), ['h1/me/Sam']);
    });
    test('writes nothing when the names match', () async {
      expect(await run(names: const {'me': 'Sam'}), isEmpty);
    });
    test('keeps the email prefix while there is no name', () async {
      expect(await run(profileName: ''), isEmpty);
    });
    test('writes nothing after leaving', () async {
      expect(await run(members: const ['other']), isEmpty);
      expect(await run(householdId: null), isEmpty);
    });
  });
}
