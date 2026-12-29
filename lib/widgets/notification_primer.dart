import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/app_preferences.dart';
import '../models/credit_card.dart';
import '../models/subscription.dart';
import '../providers/preferences_providers.dart';
import '../services/notification_service.dart';
import '../theme/app_tokens.dart';
import 'app_toast.dart';
import 'common/app_bottom_sheet.dart';

/// Offers renewal reminders once, right after the user's first subscription
/// or card is saved (or a backup is restored) — and only if they say yes do we fire the Android 13+ system
/// permission dialog.
///
/// Why this exists: the request used to run inside `main()` before
/// `runApp()`, so the OS asked "Allow Monthglass to send notifications?" over a
/// blank screen, before the user had seen anything or entered any data. On
/// Android 13+ two dismissals deny POST_NOTIFICATIONS permanently, and
/// reminders are the only thing that brings anyone back to a subscription
/// tracker — so a cold ask quietly burned the app's one route back to the
/// user, at the worst possible moment. Asking against a subscription they
/// just typed in ("Netflix bills on Jul 22") makes the question answer
/// itself, and keeps the system dialog in reserve for users who'll accept.
///
/// Runs at most once — see [AppPreferences.notificationPrimerShown].
Future<void> maybeShowNotificationPrimer(
  BuildContext context,
  WidgetRef ref,
  Subscription subscription,
) =>
    _maybeShow(
      context,
      ref,
      (prefs) => NotificationService.remindersFor(subscription, prefs),
      (prefs) => NotificationPrimerSheet(
        subscription: subscription,
        leadDescription: leadDescriptionFor(prefs, subscription),
      ),
    );

/// The same question for someone who only tracks cards: the reminders of a
/// payment need the permission just as much.
Future<void> maybeShowCardNotificationPrimer(
  BuildContext context,
  WidgetRef ref,
  CreditCardInfo card,
) =>
    _maybeShow(
      context,
      ref,
      (prefs) => NotificationService.cardReminders(card, prefs),
      (prefs) => NotificationPrimerSheet.card(
        card: card,
        leadDescription: cardLeadDescriptionFor(prefs, card),
      ),
    );

Future<void> _maybeShow(
  BuildContext context,
  WidgetRef ref,
  List<Reminder> Function(AppPreferences prefs) reminders,
  Widget Function(AppPreferences prefs) sheet,
) async {
  final prefs = ref.read(preferencesProvider);
  final preferencesNotifier = ref.read(preferencesProvider.notifier);
  final notificationService = ref.read(notificationServiceProvider);

  // Performance-only short-circuit. [primerDecision] below is the sole
  // authority and returns `skip` for these prefs regardless of permission
  // state; this line just avoids the platform-channel read on every add
  // once the primer is settled. Deleting it changes nothing but cost.
  if (prefs.notificationPrimerShown || !prefs.notificationsEnabled) return;
  // Nothing to be reminded of with the kinds that are switched on: a card has
  // none a week ahead. The question stays for later.
  if (!_anyToCome(reminders(prefs))) return;

  // The permission plugin talks over a platform channel, and this whole
  // flow runs un-awaited from a button handler — a throw here would surface
  // as an unhandled async error and, with the flag not yet set, re-fire the
  // primer on every add. (Old main.dart had these calls inside a try/catch;
  // keep that guarantee.) Skip quietly and leave the primer pending.
  final bool hasPermission;
  try {
    hasPermission = await notificationService.hasPermission();
  } catch (e) {
    debugPrint('Notification primer: permission check failed: $e');
    return;
  }
  switch (primerDecision(prefs, hasPermission: hasPermission)) {
    case PrimerDecision.skip:
      return;
    case PrimerDecision.retire:
      await preferencesNotifier.markNotificationPrimerShown();
      return;
    case PrimerDecision.offer:
      break;
  }

  if (!context.mounted) return;
  // "Netflix added" would cover the text of the question.
  hideAppToast();
  final wantsReminders = await showAppSheet<bool>(
    context,
    builder: (_) => sheet(prefs),
  );

  // Asked once, however they answered — including a swipe-away.
  await preferencesNotifier.markNotificationPrimerShown();
  if (wantsReminders != true) return;

  // The reminders for this subscription were already scheduled by
  // `addSubscription`; POST_NOTIFICATIONS gates display when the alarm
  // fires, not scheduling, so a grant now is enough to make them land.
  try {
    await notificationService.requestPermission();
  } catch (e) {
    // The primer is already spent; losing the grant beats crashing the add
    // flow. Settings > Notifications remains the recovery path.
    debugPrint('Notification primer: permission request failed: $e');
  }
}

/// One whose time has just passed may still be in the list.
List<Reminder> _toCome(List<Reminder> reminders) => [
      for (final reminder in reminders)
        if (reminder.fireAt.isAfter(clock.now())) reminder,
    ];

bool _anyToCome(List<Reminder> reminders) => _toCome(reminders).isNotEmpty;

/// The card in [cards] whose payment is due next, to ask about after a restore.
CreditCardInfo? soonestDue(List<CreditCardInfo> cards) {
  if (cards.isEmpty) return null;
  return cards.reduce(
    (a, b) => b.nextDueDate.isBefore(a.nextDueDate) ? b : a,
  );
}

/// The sub in [subs] that bills next among those with a reminder, to ask about
/// after a restore.
Subscription? soonestRenewal(
  List<Subscription> subs,
  AppPreferences preferences,
) {
  subs = [
    for (final sub in subs)
      if (_anyToCome(NotificationService.remindersFor(sub, preferences))) sub,
  ];
  if (subs.isEmpty) return null;
  return subs.reduce(
    (a, b) => b.nextBillDate.isBefore(a.nextBillDate) ? b : a,
  );
}

/// What to do about the primer right now.
///
/// - [skip]: do nothing AND leave the flag alone. Covers both "already
///   offered" and "reminders switched off" — the latter must stay pending
///   so re-enabling reminders still earns a primer later.
/// - [retire]: permission is already granted (or the platform doesn't gate
///   it), so there is nothing to ask — spend the primer without a sheet.
/// - [offer]: show the sheet.
enum PrimerDecision { skip, retire, offer }

/// The primer rule set, in one pure function so the whole behavior —
/// including the skip-vs-retire distinction that decides whether the flag
/// gets spent — can be pinned without a platform channel or a widget tree.
/// Returning a decision rather than a bool is deliberate: a bool forced
/// the caller to re-derive WHY it was false to choose between retiring
/// and leaving the primer pending, and that duplicated logic is where a
/// notifications-off user could get their pending primer silently spent.
@visibleForTesting
PrimerDecision primerDecision(
  AppPreferences prefs, {
  required bool hasPermission,
}) {
  // Offered once; that's the whole budget.
  if (prefs.notificationPrimerShown) return PrimerDecision.skip;
  // Never ask the OS to back a feature the user has switched off — and
  // never spend the primer here, whatever the permission state says.
  if (!prefs.notificationsEnabled) return PrimerDecision.skip;
  // Nothing left to ask for.
  if (hasPermission) return PrimerDecision.retire;
  return PrimerDecision.offer;
}

/// How the primer describes the reminder the user would actually get first
/// for [subscription], from the same rules that schedule them.
@visibleForTesting
String leadDescriptionFor(AppPreferences prefs, Subscription subscription) {
  final reminders =
      _toCome(NotificationService.remindersFor(subscription, prefs));
  if (reminders.isEmpty) return 'before it bills';
  final first = reminders.first;
  // Too late for the coming bill: don't promise a reminder for it.
  final missesNext = first.billDate.isAfter(subscription.nextBillDate);
  return _leadText(first, missesNext: missesNext, event: 'bill');
}

/// [leadDescriptionFor] a card payment.
@visibleForTesting
String cardLeadDescriptionFor(AppPreferences prefs, CreditCardInfo card) {
  final reminders = _toCome(NotificationService.cardReminders(card, prefs));
  if (reminders.isEmpty) return 'before it is due';
  final first = reminders.first;
  return _leadText(
    first,
    missesNext: first.billDate.isAfter(card.nextDueDate),
    event: 'payment',
  );
}

String _leadText(
  Reminder first, {
  required bool missesNext,
  required String event,
}) {
  final lead = switch (first.daysBefore) {
    0 => missesNext ? 'on the day of' : 'on the day',
    1 => 'the day before',
    final days => '$days days before',
  };
  return missesNext ? '$lead each $event after that' : lead;
}

/// The primer's contents: a real date from a real subscription, and two
/// plain choices. Pops `true` only on an explicit yes.
class NotificationPrimerSheet extends StatelessWidget {
  NotificationPrimerSheet({
    super.key,
    required Subscription subscription,
    required String leadDescription,
  })  : _question = 'Want a heads-up before it bills?',
        _message = '${subscription.name} bills on '
            '${_day(subscription.nextBillDate)}. Monthglass can remind you '
            '$leadDescription, so a renewal never catches you out.';

  NotificationPrimerSheet.card({
    super.key,
    required CreditCardInfo card,
    required String leadDescription,
  })  : _question = 'Want a heads-up before it is due?',
        _message = 'Your ${card.name} payment is due on '
            '${_day(card.nextDueDate)}. Monthglass can remind you '
            '$leadDescription, so you never miss a payment.';

  final String _question;
  final String _message;

  static String _day(DateTime date) => DateFormat('MMM d').format(date);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.notifications_active_outlined,
              color: theme.colorScheme.primary,
              size: 24,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _question,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _message,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Not now'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                    ),
                  ),
                  child: const Text(
                    'Remind me',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
