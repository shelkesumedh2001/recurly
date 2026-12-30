import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/user_profile.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/screens/profile_screen.dart';

import 'helpers/fakes.dart';

class _User extends FakeUser {
  _User() : super('uid-a');

  @override
  String? get displayName => 'Sam';

  @override
  String? get email => 'sam@example.com';

  @override
  String? get photoURL => null;
}

void main() {
  testWidgets('one can sign out without a profile', (tester) async {
    for (final profile in <Stream<UserProfile?>>[
      // Not there yet, not loaded, or not readable.
      Stream.value(null),
      const Stream.empty(),
      Stream.error(Exception('no network')),
    ]) {
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            currentFirebaseUserProvider.overrideWithValue(_User()),
            currentUserProfileProvider.overrideWith((ref) => profile),
          ],
          child: const MaterialApp(home: ProfileScreen()),
        ),
      );
      await tester.pump();
      expect(find.text('Sam'), findsOneWidget);
      expect(find.text('sam@example.com'), findsOneWidget);
      expect(find.text('Sign Out'), findsOneWidget);
    }
  });
}
