import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/services/account_ledger.dart';
import 'package:monthglass/utils/price_change.dart';
import 'package:monthglass/utils/split_copies.dart';

import 'helpers/fakes.dart';

/// Household splits and members' copies. Expected values are
/// hand-calculated.
const a = 'uidA';
const b = 'uidB';

Subscription _sub(
  String id,
  double price, {
  String owner = a,
  List<Map<String, dynamic>>? splitWith,
  BillingCycle cycle = BillingCycle.monthly,
  bool archived = false,
  DateTime? deletedAt,
}) {
  return Subscription(
    id: id,
    name: id,
    price: price,
    billingCycle: cycle,
    firstBillDate: DateTime(2026, 10, 5),
    category: SubscriptionCategory.entertainment,
    createdAt: DateTime(2026, 11, 2),
    ownerUid: owner,
    splitWith: splitWith,
    isArchived: archived,
    deletedAt: deletedAt,
  );
}

List<Map<String, dynamic>> _split(String uid, num pct, {bool accepted = true}) =>
    [
      {'uid': uid, 'sharePercent': pct, 'accepted': accepted},
    ];

void main() {
  // A owns Netflix 15.49 (50% → B), Spotify 11.99 (30% → B), iCloud 120/y,
  // Gym 40. B owns YouTube 22.99 (30% → A), Disney+ 9.99 (50% → A).
  final netflix = _sub('netflix', 15.49, splitWith: _split(b, 50));
  final spotify = _sub('spotify', 11.99, splitWith: _split(b, 30));
  final icloud = _sub('icloud', 120, cycle: BillingCycle.yearly);
  final gym = _sub('gym', 40);
  final youtube = _sub('youtube', 22.99, owner: b, splitWith: _split(a, 30));
  final disney = _sub('disney', 9.99, owner: b, splitWith: _split(a, 50));

  final aOwn = [netflix, spotify, icloud, gym];
  final bOwn = [youtube, disney];

  List<Subscription> copiesFor(String me, String partner, List<Subscription> docs) =>
      [
        for (final d in docs)
          if (partnerCopyFor(d, ownerUid: partner, myUid: me) case final c?) c,
      ];

  double myShare(List<Subscription> subs, String uid) => subs.fold(
        0,
        (sum, s) => sum + s.monthlyEquivalent * myShareFraction(s, uid),
      );

  group('partnerCopyFor', () {
    test('priced at my share, no splitWith, no card', () {
      final copy = partnerCopyFor(netflix, ownerUid: a, myUid: b)!;
      expect(copy.price, closeTo(7.745, 1e-9));
      expect(copy.splitWith, isNull);
      expect(copy.ownerUid, a);
      expect(copy.cardId, isNull);
    });

    test('none while pending, declined, or for someone else', () {
      final pending = _sub('p', 10, splitWith: _split(b, 50, accepted: false));
      expect(partnerCopyFor(pending, ownerUid: a, myUid: b), isNull);
      expect(partnerCopyFor(gym, ownerUid: a, myUid: b), isNull);
      expect(partnerCopyFor(netflix, ownerUid: a, myUid: 'uidC'), isNull);
    });

    test('follows owner edits: price, date, archive', () {
      final edited = netflix.copyWith(
        price: 17.99,
        firstBillDate: DateTime(2026, 10, 7),
        isArchived: true,
      );
      final copy = partnerCopyFor(edited, ownerUid: a, myUid: b)!;
      expect(copy.price, closeTo(8.995, 1e-9));
      expect(copy.firstBillDate, DateTime(2026, 10, 7));
      expect(copy.isArchived, isTrue);
    });

    test('owner deleted it → no copy', () {
      final deleted = netflix.copyWith(deletedAt: DateTime(2026, 11, 2));
      expect(partnerCopyFor(deleted, ownerUid: a, myUid: b), isNull);
    });

    test('trial and price history are scaled too', () {
      final trial = netflix.copyWith(
        isFreeTrial: true,
        trialEndDate: DateTime(2026, 11, 20),
        priceAfterTrial: 20,
        priceHistory: [
          {'price': 10, 'currency': 'USD', 'date': '2026-09-01T00:00:00.000'},
        ],
      );
      final copy = partnerCopyFor(trial, ownerUid: a, myUid: b)!;
      expect(copy.priceAfterTrial, 10);
      expect(copy.priceHistory!.single['price'], 5);
    });
  });

  test("the price change on a member's copy is as big as it is", () {
    final own = _sub('gym', 1.03, splitWith: _split(b, 50)).copyWith(
      priceHistory: [
        {
          'price': 1.01,
          'factor': 1.03 / 1.01,
          'currency': 'USD',
          'date': '2026-12-01',
        },
      ],
    );
    final copy = partnerCopyFor(own, ownerUid: a, myUid: b)!;
    final change = PriceChange(
      from: (copy.lastPriceChange!['price'] as num).toDouble(),
      to: priceSinceLastChange(copy),
    );
    expect(change.amount, 0.01);
    expect(change.percent, closeTo(1.98, 0.01));
  });

  group('My share (H4b: A 78.03, B 32.43)', () {
    test('both sides match the hand calculation', () {
      final aLocal = [...aOwn, ...copiesFor(a, b, bOwn)];
      final bLocal = [...bOwn, ...copiesFor(b, a, aOwn)];
      expect(myShare(aLocal, a), closeTo(78.03, 0.005));
      expect(myShare(bLocal, b), closeTo(32.43, 0.005));
    });

    test('a legacy copy carrying the owner splitWith is not halved twice',
        () {
      final legacy = partnerCopyFor(netflix, ownerUid: a, myUid: b)!
          .copyWith(splitWith: _split(b, 50));
      expect(myShareFraction(legacy, b), 1);
    });
  });

  group('householdSplitTotals', () {
    double monthly(Subscription s) => s.monthlyEquivalent;

    test('A and B cards agree with Home My share and sum to the total', () {
      final aCard = householdSplitTotals(
        ownSubs: [...aOwn, ...copiesFor(a, b, bOwn)],
        partnerSubs: [...bOwn, ...copiesFor(b, a, aOwn)],
        myUid: a,
        monthly: monthly,
      );
      final bCard = householdSplitTotals(
        ownSubs: [...bOwn, ...copiesFor(b, a, aOwn)],
        partnerSubs: [...aOwn, ...copiesFor(a, b, bOwn)],
        myUid: b,
        monthly: monthly,
      );
      expect(aCard.mine, closeTo(78.03, 0.005));
      expect(aCard.partner, closeTo(32.43, 0.005));
      expect(bCard.mine, closeTo(32.43, 0.005));
      expect(bCard.partner, closeTo(78.03, 0.005));
      expect(aCard.mine + aCard.partner, closeTo(110.46, 0.005));
    });
  });

  group('planSplitSync', () {
    test('creates a missing copy and fixes a stale one', () {
      final stale = partnerCopyFor(netflix, ownerUid: a, myUid: b)!;
      final raised = netflix.copyWith(price: 17.99);
      final plan = planSplitSync(
        myUid: b,
        members: {a},
        local: [...bOwn, stale],
        ownerDocs: {a: [raised, spotify, icloud, gym]},
      );
      final byId = {for (final c in plan.upsertCopies) c.id: c};
      expect(byId.keys, unorderedEquals(['netflix', 'spotify']));
      expect(byId['netflix']!.price, closeTo(8.995, 1e-9));
      expect(plan.deleteCopyIds, isEmpty);
      expect(plan.updateOwn, isEmpty);
    });

    test('nothing to do when copies are current', () {
      final plan = planSplitSync(
        myUid: b,
        members: {a},
        local: [...bOwn, ...copiesFor(b, a, aOwn)],
        ownerDocs: {a: [...aOwn, ...copiesFor(a, b, bOwn)]},
      );
      expect(plan.isEmpty, isTrue);
    });

    test('owner deleted or stopped the split → copy removed',
        () {
      final plan = planSplitSync(
        myUid: b,
        members: {a},
        local: [...bOwn, ...copiesFor(b, a, aOwn)],
        // Spotify deleted (absent), Netflix split removed.
        ownerDocs: {a: [netflix.copyWith(clearSplitWith: true), icloud, gym]},
      );
      expect(plan.deleteCopyIds, unorderedEquals(['netflix', 'spotify']));
    });

    test("partner's copies of MY subs in their collection are ignored", () {
      final plan = planSplitSync(
        myUid: a,
        members: {b},
        local: [...aOwn, ...copiesFor(a, b, bOwn)],
        ownerDocs: {b: [...bOwn, ...copiesFor(b, a, aOwn)]},
      );
      expect(plan.isEmpty, isTrue);
    });

    test('no partner: every copy goes, every split is cleared',
        () {
      final archivedSplit = _sub('times', 13.40,
          splitWith: _split(b, 50), archived: true,);
      final plan = planSplitSync(
        myUid: a,
        members: const {},
        local: [...aOwn, archivedSplit, ...copiesFor(a, b, bOwn)],
      );
      expect(plan.deleteCopyIds, unorderedEquals(['youtube', 'disney']));
      expect(plan.updateOwn.map((s) => s.id),
          unorderedEquals(['netflix', 'spotify', 'times']),);
      expect(plan.upsertCopies, isEmpty);
    });

    test('new partner: splits and copies from the old one go', () {
      final plan = planSplitSync(
        myUid: a,
        members: {'uidC'},
        local: [...aOwn, ...copiesFor(a, b, bOwn)],
      );
      expect(plan.deleteCopyIds, unorderedEquals(['youtube', 'disney']));
      expect(plan.updateOwn.map((s) => s.id),
          unorderedEquals(['netflix', 'spotify']),);
    });

    test('a pending proposal to the current partner is kept', () {
      final pending = _sub('p', 10, splitWith: _split(b, 50, accepted: false));
      final plan = planSplitSync(
        myUid: a,
        members: {b},
        local: [pending],
        ownerDocs: {b: const []},
      );
      expect(plan.isEmpty, isTrue);
    });
  });

  group('planSplitSync with 3+ members', () {
    const c = 'uidC';

    test('copies from two owners are derived independently', () {
      final cSub = _sub('hulu', 12, owner: c, splitWith: _split(b, 50));
      final plan = planSplitSync(
        myUid: b,
        members: {a, c},
        local: bOwn,
        ownerDocs: {a: aOwn, c: [cSub]},
      );
      expect(
        plan.upsertCopies.map((s) => s.id),
        unorderedEquals(['netflix', 'spotify', 'hulu']),
      );
      expect(plan.upsertCopies.firstWhere((s) => s.id == 'hulu').ownerUid, c);
    });

    test("a member whose snapshot hasn't arrived keeps their copies", () {
      final cSub = _sub('hulu', 12, owner: c, splitWith: _split(b, 50));
      final cCopy = partnerCopyFor(cSub, ownerUid: c, myUid: b)!;
      final plan = planSplitSync(
        myUid: b,
        members: {a, c},
        local: [...bOwn, cCopy, ...copiesFor(b, a, aOwn)],
        ownerDocs: {a: aOwn},
      );
      expect(plan.isEmpty, isTrue);
    });

    test('one member leaves: only their splits and copies go', () {
      final cSub = _sub('hulu', 12, owner: c, splitWith: _split(b, 50));
      final cCopy = partnerCopyFor(cSub, ownerUid: c, myUid: b)!;
      final mine = _sub('rent', 30, owner: b, splitWith: [
        ..._split(a, 30),
        ..._split(c, 30),
      ],);
      final plan = planSplitSync(
        myUid: b,
        members: {a},
        local: [mine, cCopy, ...copiesFor(b, a, aOwn)],
        ownerDocs: {a: aOwn},
      );
      expect(plan.deleteCopyIds, ['hulu']);
      expect(plan.updateOwn.single.id, 'rent');
    });
  });

  group('foreignSubIds', () {
    test("another account's subs and its partner copies go; mine and "
        'never-synced ones stay', () {
      final local = [
        _sub('c-own', 10, owner: 'uidC'),
        _sub('c-copy', 5, owner: 'uidD'),
        _sub('mine', 7, owner: b),
        Subscription(
          id: 'local-only',
          name: 'local',
          price: 3,
          billingCycle: BillingCycle.monthly,
          firstBillDate: DateTime(2026, 10, 5),
          category: SubscriptionCategory.other,
          createdAt: DateTime(2026, 11, 2),
        ),
      ];
      expect(foreignSubIds(local, b), unorderedEquals(['c-own', 'c-copy']));
    });
  });

  group('looksLikeCopy', () {
    Map<String, dynamic> was(double price, [int day = 1]) =>
        {'price': price, 'currency': 'USD', 'date': '2026-12-0$day'};
    Subscription at(double price, [List<Map<String, dynamic>>? history]) =>
        _sub('gym', price).copyWith(priceHistory: history);
    Subscription trial(double price, double after) =>
        _sub('gym', price).copyWith(isFreeTrial: true, priceAfterTrial: after);

    test('a price nobody entered', () {
      expect(looksLikeCopy(at(50), at(100)), isTrue);
      // The full price is lower now than the share was.
      expect(looksLikeCopy(at(50), at(40, [was(100)])), isTrue);
      expect(
        looksLikeCopy(at(20, [was(50)]), at(40, [was(100)])),
        isTrue,
      );
      // At a share, an old price can equal a full one.
      expect(
        looksLikeCopy(at(25, [was(50)]), at(50, [was(100)])),
        isTrue,
      );
      expect(looksLikeCopy(trial(0.5, 10), trial(1, 20)), isTrue);
    });

    test('not another version of the sub', () {
      expect(looksLikeCopy(at(100), at(100)), isFalse);
      expect(looksLikeCopy(at(50, [was(100)]), at(100)), isFalse);
      expect(looksLikeCopy(at(100), at(40, [was(100)])), isFalse);
      expect(
        looksLikeCopy(at(30, [was(100, 2)]), at(40, [was(100)])),
        isFalse,
      );
      expect(looksLikeCopy(trial(1, 12), trial(1, 20)), isFalse);
      expect(looksLikeCopy(trial(0, 12), trial(0, 20)), isFalse);
      expect(looksLikeCopy(at(20), trial(1, 20)), isFalse);
      expect(looksLikeCopy(trial(1, 20), at(20)), isFalse);
    });

    test('a free trial at the share of an accepted split', () {
      final split = trial(0, 20).copyWith(splitWith: _split(b, 50));
      expect(looksLikeCopy(trial(0, 10), split), isTrue);
      expect(looksLikeCopy(trial(0, 12), split), isFalse);
    });
  });

  test('a price in yen is not a hair below the half', () {
    final sub = _sub('gym', 500.5).copyWith(
      priceHistory: [
        {'price': 500.0, 'factor': 1001 / 1000, 'date': '2026-12-01'},
      ],
    );
    expect(priceSinceLastChange(sub), 500.5);
  });

  test('the first price of something free is kept, also for a member', () async {
    final box = await memoryBox<dynamic>('ledger');
    AccountLedger().debugSetBox(box);
    addTearDown(() => AccountLedger().debugSetBox(null));
    await AccountLedger().setDataOwner(a);
    final own = _sub('gym', 9, splitWith: _split(b, 50)).copyWith(
      priceHistory: [
        {'price': 0.0, 'newPrice': 1.0, 'date': '2026-12-01'},
      ],
    );
    expect(priceSinceLastChange(own), 1);
    // Nor does it need to be split.
    expect(
      priceSinceLastChange(
        own.copyWith(ownerUid: a, clearSplitWith: true),
      ),
      1,
    );
    await AccountLedger().setDataOwner(b);
    final copy = partnerCopyFor(own, ownerUid: a, myUid: b)!;
    expect(priceSinceLastChange(copy), 0.5);

    // As version 1.0.8 makes it: only the old price at the share.
    final older = copy.copyWith(price: 4.5, priceHistory: own.priceHistory);
    expect(priceSinceLastChange(older), 4.5);
    await AccountLedger().setDataOwner(null);
    expect(priceSinceLastChange(older), 4.5);
  });
}
