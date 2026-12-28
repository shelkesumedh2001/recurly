import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/utils/split_copies.dart';

void main() {
  Subscription sub(String id, {String? owner, bool archived = false}) =>
      Subscription(
        id: id,
        name: id,
        price: 10,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026),
        category: SubscriptionCategory.other,
        createdAt: DateTime(2026),
        ownerUid: owner,
        isArchived: archived,
      );

  test('the household lists each subscription once', () {
    final result = householdSubs(
      own: [
        sub('mine', owner: 'me'),
        sub('shared', owner: 'sam'), // my copy of Sam's
        sub('not loaded', owner: 'sam'), // the original isn't here (yet)
      ],
      others: [
        sub('shared', owner: 'sam'),
        sub('theirs', owner: 'sam'),
        sub('mine', owner: 'me'), // Sam's copy of mine
        sub('old', owner: 'sam', archived: true),
      ],
      myUid: 'me',
    );
    expect(result.own.map((s) => s.id), ['mine', 'not loaded']);
    expect(result.others.map((s) => s.id), ['shared', 'theirs']);
  });
}
