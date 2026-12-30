import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/household.dart';
import 'package:monthglass/models/split_proposal.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/models/user_profile.dart';
import 'package:monthglass/providers/auth_providers.dart';
import 'package:monthglass/providers/household_providers.dart';
import 'package:monthglass/providers/split_providers.dart';
import 'package:monthglass/providers/subscription_providers.dart';
import 'package:monthglass/screens/split_requests_screen.dart';
import 'package:monthglass/services/split_service.dart';

import 'helpers/fakes.dart';

const _me = 'uid-me';

SplitProposal _request(String name, {String from = 'uid-ana'}) => SplitProposal(
      subId: name,
      ownerUid: from,
      partnerUid: _me,
      subscriptionName: name,
      totalPrice: 10,
      partnerSharePercent: 50,
      createdAt: DateTime(2026, 12),
    );

UserProfile _profile({String? householdId}) => UserProfile(
      uid: _me,
      displayName: 'Me',
      email: 'me@example.com',
      householdId: householdId,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

Household _flat(List<String> members, {String id = 'h'}) => Household(
      id: id,
      name: 'Flat',
      createdBy: members.first,
      members: members,
      inviteCode: 'ABC234',
      createdAt: DateTime(2026),
    );

/// An inbox whose answers take until [answered].
class _Inbox extends Fake implements SplitService {
  _Inbox(this._requests);

  final Stream<List<SplitProposal>> _requests;
  // Created when it is first needed, as it belongs to the test's own time.
  late final answered = Completer<void>();

  @override
  Stream<List<SplitProposal>> listenToSplitProposals(String uid) => _requests;

  @override
  Future<void> acceptSplit({
    required String partnerUid,
    required SplitProposal proposal,
  }) =>
      answered.future;
}

class _NoSubscriptions extends StateNotifier<AsyncValue<List<Subscription>>>
    implements SubscriptionNotifier {
  _NoSubscriptions() : super(const AsyncData([]));

  @override
  Future<void> loadSubscriptions() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  late StreamController<List<SplitProposal>> requests;
  late _Inbox inbox;
  late StreamController<UserProfile?> profile;
  late StreamController<Household?> household;

  setUp(() {
    requests = StreamController<List<SplitProposal>>();
    inbox = _Inbox(requests.stream);
    profile = StreamController<UserProfile?>();
    household = StreamController<Household?>();
  });

  tearDown(() {
    requests.close();
    profile.close();
    household.close();
  });

  List<Override> overrides() => [
        currentFirebaseUserProvider.overrideWithValue(FakeUser(_me)),
        splitServiceProvider.overrideWithValue(inbox),
        currentUserProfileProvider.overrideWith((ref) => profile.stream),
        currentHouseholdProvider.overrideWith((ref) => household.stream),
      ];

  group('requests in the inbox', () {
    late ProviderContainer container;

    setUp(() {
      container = ProviderContainer(overrides: overrides());
      addTearDown(container.dispose);
      container.listen(pendingSplitCountProvider, (_, __) {});
    });

    Future<List<String>> shown() async {
      await pumpEventQueue();
      final list =
          container.read(pendingSplitProposalsProvider).valueOrNull ?? [];
      expect(container.read(pendingSplitCountProvider), list.length);
      return [for (final request in list) request.subscriptionName];
    }

    test('are shown from the people in the household', () async {
      requests.add([_request('Gym'), _request('Old', from: 'uid-gone')]);
      profile.add(_profile(householdId: 'h'));
      household.add(_flat(['uid-ana', _me]));
      expect(await shown(), ['Gym']);
    });

    test('are all shown until the members are known', () async {
      requests.add([_request('Gym')]);
      expect(await shown(), ['Gym']);
      profile.add(_profile(householdId: 'h'));
      expect(await shown(), ['Gym']);
      // Still the household they were in before.
      household.add(_flat(['uid-other', _me], id: 'former'));
      expect(await shown(), ['Gym']);
      household.addError(Exception('offline'));
      expect(await shown(), ['Gym']);
    });

    test('appear with someone who has just joined', () async {
      profile.add(_profile(householdId: 'h'));
      household.add(_flat(['uid-ana', _me]));
      requests.add([_request('Pool', from: 'uid-new')]);
      expect(await shown(), isEmpty);
      household.add(_flat(['uid-ana', _me, 'uid-new']));
      expect(await shown(), ['Pool']);
    });

    test('are not shown without a household', () async {
      requests.add([_request('Gym')]);
      profile.add(_profile());
      household.add(null);
      expect(await shown(), isEmpty);
    });
  });

  testWidgets('accepting names the one that was accepted', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(),
          subscriptionProvider.overrideWith((ref) => _NoSubscriptions()),
          memberNameProvider.overrideWithValue((_) => 'Ana'),
        ],
        child: const MaterialApp(home: SplitRequestsScreen()),
      ),
    );
    profile.add(_profile(householdId: 'h'));
    household.add(_flat(['uid-ana', _me]));
    requests.add([_request('Gym'), _request('Pool')]);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Accept').first);
    await tester.pump();
    // The answered one leaves the list before the answer is complete.
    requests.add([_request('Pool')]);
    await tester.pump();
    await tester.pump();
    expect(find.text('Gym'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    inbox.answered.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Split accepted for Gym'), findsOneWidget);
  });
}
