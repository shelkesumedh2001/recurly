import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/main.dart' show rootNavigatorKey;
import 'package:monthglass/models/app_preferences.dart';
import 'package:monthglass/models/credit_card.dart';
import 'package:monthglass/models/enums.dart';
import 'package:monthglass/models/subscription.dart';
import 'package:monthglass/providers/preferences_providers.dart';
import 'package:monthglass/services/notification_service.dart';
import 'package:monthglass/widgets/app_toast.dart';
import 'package:monthglass/widgets/notification_primer.dart';

class _NotAllowedYet implements NotificationService {
  @override
  Future<bool> hasPermission() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Preferences extends StateNotifier<AppPreferences>
    implements PreferencesNotifier {
  _Preferences() : super(AppPreferences());

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

/// Pins the notification primer: who gets asked, when, at most how often,
/// and what the ask actually says.
///
/// The permission request used to run in `main()` before the first frame,
/// where an Android 13+ denial is permanent — so the rules deciding when
/// we're allowed to spend that one-shot prompt are the thing worth
/// guarding. They live in [primerDecision], kept pure precisely so they
/// can be pinned here without a platform channel: `hasPermission` reads
/// `Platform.isAndroid`, which is false on the test host, so anything
/// routed through the real service reports "granted" and passes vacuously.
///
/// The decision is an enum rather than a bool on purpose: the
/// skip-vs-retire distinction is what decides whether the one-shot flag
/// gets spent, and the truth table below pins it — most importantly that
/// a notifications-off user is SKIPPED (flag left pending), never RETIRED,
/// even when the OS permission happens to be granted.
///
/// The end-to-end flow (real system dialog, real grant) is a device-batch
/// case in DEV_STATUS — it can't be reached from a desktop VM.
void main() {
  Subscription fixture() => Subscription(
        id: 'netflix',
        name: 'Netflix',
        price: 15.99,
        billingCycle: BillingCycle.monthly,
        firstBillDate: DateTime(2026, 1, 22),
        category: SubscriptionCategory.entertainment,
        createdAt: DateTime(2026, 1, 22),
      );

  testWidgets('the message about what was added gives way to the question',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationServiceProvider.overrideWithValue(_NotAllowedYet()),
          preferencesProvider.overrideWith((ref) => _Preferences()),
        ],
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () {
                  showAppToast('Netflix added');
                  maybeShowNotificationPrimer(context, ref, fixture());
                },
                child: const Text('Add'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Want a heads-up before it bills?'), findsOneWidget);
    expect(find.text('Netflix added'), findsNothing);
  });

  test('soonestRenewal picks the sub that bills next', () {
    withClock(Clock.fixed(DateTime(2026, 7, 16)), () {
      final later = fixture().copyWith(id: 'b', firstBillDate: DateTime(2026, 1, 30));
      final prefs = AppPreferences();
      expect(soonestRenewal([later, fixture()], prefs)!.id, 'netflix');
      expect(soonestRenewal([], prefs), isNull);

      // With only reminders of trials, one that has none is passed over.
      final trials = AppPreferences(
        reminder7DaysEnabled: false,
        reminder3DaysEnabled: false,
        reminder1DayEnabled: false,
        reminderOnDayEnabled: false,
      );
      final trial = fixture().copyWith(
        id: 'trial',
        isFreeTrial: true,
        trialEndDate: DateTime(2026, 7, 28),
      );
      expect(soonestRenewal([fixture(), trial], trials)!.id, 'trial');

      // Nor does a reminder count whose time was a moment ago.
      final last = NotificationService.remindersFor(trial, trials).last.fireAt;
      withClock(Clock.fixed(last.add(const Duration(minutes: 10))), () {
        expect(soonestRenewal([trial], trials), isNull);
      });
    });
  });

  group('for a card', () {
    CreditCardInfo card(String name, int dueDay) => CreditCardInfo(
          id: name,
          name: name,
          cutoffDay: 15,
          dueDay: dueDay,
          createdAt: DateTime(2026),
        );

    test('soonestDue picks the card that is due next', () {
      withClock(Clock.fixed(DateTime(2026, 11, 10)), () {
        expect(soonestDue([card('a', 5), card('b', 12)])!.id, 'b');
        expect(soonestDue([]), isNull);
      });
    });

    test('names the reminder that comes first', () {
      final prefs = AppPreferences();
      String lead(DateTime now) => withClock(
            Clock.fixed(now),
            () => cardLeadDescriptionFor(prefs, card('Amex', 5)),
          );
      expect(lead(DateTime(2026, 11)), '3 days before');
      // This morning's comes no more.
      expect(
        lead(DateTime(2026, 11, 2, 15)),
        '3 days before each payment after that',
      );
      // Too late for all of them on the day itself, in the evening.
      expect(lead(DateTime(2026, 11, 5, 23)), endsWith('before'));
    });

    testWidgets('asks about its next payment', (tester) async {
      await withClock(Clock.fixed(DateTime(2026, 11)), () async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: NotificationPrimerSheet.card(
                card: card('Amex', 5),
                leadDescription: '3 days before',
              ),
            ),
          ),
        );
        expect(find.textContaining('Amex payment is due on Nov 5'), findsOneWidget);
        expect(find.textContaining('3 days before'), findsOneWidget);
      });
    });
  });

  group('primerDecision', () {
    test('offers on a fresh install when permission is not yet granted', () {
      expect(
        primerDecision(AppPreferences(), hasPermission: false),
        PrimerDecision.offer,
      );
    });

    test('retires without a sheet when permission is already granted', () {
      expect(
        primerDecision(AppPreferences(), hasPermission: true),
        PrimerDecision.retire,
      );
    });

    test('skips once it has already been offered', () {
      expect(
        primerDecision(
          AppPreferences(notificationPrimerShown: true),
          hasPermission: false,
        ),
        PrimerDecision.skip,
      );
      expect(
        primerDecision(
          AppPreferences(notificationPrimerShown: true),
          hasPermission: true,
        ),
        PrimerDecision.skip,
      );
    });

    test('skips when reminders are switched off — permission not granted',
        () {
      expect(
        primerDecision(
          AppPreferences(notificationsEnabled: false),
          hasPermission: false,
        ),
        PrimerDecision.skip,
      );
    });

    test(
        'reminders off + permission granted is SKIP, not retire — the flag '
        'must stay pending so re-enabling reminders still earns a primer',
        () {
      // The regression this pins: a bool-shaped decision made the caller
      // re-derive why it was false, and that duplicated logic could spend
      // the primer on a notifications-off user.
      expect(
        primerDecision(
          AppPreferences(notificationsEnabled: false),
          hasPermission: true,
        ),
        PrimerDecision.skip,
      );
    });
  });

  group('AppPreferences.notificationPrimerShown', () {
    test('defaults to false on a fresh install so the primer runs once', () {
      expect(AppPreferences().notificationPrimerShown, isFalse);
    });

    test('survives copyWith without disturbing its neighbours', () {
      final updated = AppPreferences().copyWith(notificationPrimerShown: true);
      expect(updated.notificationPrimerShown, isTrue);
      expect(updated.notificationsEnabled, isTrue);
    });
  });

  group('leadDescriptionFor', () {
    // Netflix bills on Jul 22.
    String lead(AppPreferences prefs, DateTime now, [Subscription? sub]) =>
        withClock(
          Clock.fixed(now),
          () => leadDescriptionFor(prefs, sub ?? fixture()),
        );

    test('names the earliest enabled reminder', () {
      final prefs = AppPreferences(
        reminder7DaysEnabled: true,
        reminder3DaysEnabled: true,
      );
      expect(lead(prefs, DateTime(2026, 7, 10)), '7 days before');
      // The 7-day one is past, the 3-day one isn't.
      expect(lead(prefs, DateTime(2026, 7, 17)), '3 days before');
      // Nor does it count on its own day, once its time is over.
      expect(lead(prefs, DateTime(2026, 7, 15, 8)), '7 days before');
      expect(lead(prefs, DateTime(2026, 7, 15, 15)), '3 days before');
    });

    test('matches the shipped default (3 days)', () {
      expect(lead(AppPreferences(), DateTime(2026, 7, 10)), '3 days before');
    });

    test('does not promise a reminder for a bill that is too close', () {
      expect(
        lead(AppPreferences(), DateTime(2026, 7, 21)),
        '3 days before each bill after that',
      );
    });

    test('a trial is described by its own reminder', () {
      final trial = fixture().copyWith(
        isFreeTrial: true,
        trialEndDate: DateTime(2026, 7, 22),
      );
      expect(
        lead(AppPreferences(), DateTime(2026, 7, 10), trial),
        'the day before',
      );
    });

    test('falls back to something true when every lead time is off', () {
      expect(
        lead(
          AppPreferences(
            reminder7DaysEnabled: false,
            reminder3DaysEnabled: false,
            reminder1DayEnabled: false,
            reminderOnDayEnabled: false,
          ),
          DateTime(2026, 7, 10),
        ),
        'before it bills',
      );
    });
  });

  group('NotificationPrimerSheet', () {
    Future<bool?> pumpSheet(WidgetTester tester) async {
      bool? answer;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  answer = await showModalBottomSheet<bool>(
                    context: context,
                    builder: (_) => NotificationPrimerSheet(
                      subscription: fixture(),
                      leadDescription: '3 days before',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return answer;
    }

    testWidgets('asks against the real subscription and its next bill date',
        (WidgetTester tester) async {
      // Pinned: the sheet shows `nextBillDate`, which walks the fixture's
      // Jan 22 anchor forward to the next occurrence after "today".
      await withClock(Clock.fixed(DateTime(2026, 7, 16)), () async {
        await pumpSheet(tester);

        expect(find.text('Want a heads-up before it bills?'), findsOneWidget);
        // The whole point of asking here rather than at cold start: the
        // question is about something the user just typed in.
        expect(find.textContaining('Netflix bills on Jul 22'), findsOneWidget);
        expect(find.textContaining('3 days before'), findsOneWidget);
      });
    });

    testWidgets('"Remind me" answers yes', (WidgetTester tester) async {
      await pumpSheet(tester);

      await tester.tap(find.text('Remind me'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Want a heads-up before it bills?'), findsNothing);
    });

    testWidgets('"Not now" answers no', (WidgetTester tester) async {
      await pumpSheet(tester);

      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();

      expect(find.text('Want a heads-up before it bills?'), findsNothing);
    });
  });
}
