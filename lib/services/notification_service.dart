import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateUtils;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:timezone/timezone.dart' as tz;

import '../models/app_preferences.dart';
import '../models/credit_card.dart';
import '../models/subscription.dart';
import '../utils/card_dates.dart';
import '../utils/constants.dart';
import '../utils/payment_methods.dart';
import 'credit_card_service.dart';
import 'database_service.dart';
import 'preferences_service.dart';

/// One reminder to put in the phone's alarm schedule.
class Reminder {
  const Reminder({
    required this.id,
    required this.billDate,
    required this.daysBefore,
    required this.fireAt,
    required this.title,
    required this.body,
    required this.payload,
  });

  final int id;

  /// The bill, trial end or card payment this is about.
  final DateTime billDate;
  final int daysBefore;

  /// Local date and time it should appear.
  final DateTime fireAt;
  final String title;
  final String body;

  /// See [NotificationService.tappedPayload].
  final String payload;
}

/// Service for managing local notifications
class NotificationService {
  // Singleton pattern
  factory NotificationService() => _instance;
  NotificationService._internal();
  static final NotificationService _instance = NotificationService._internal();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// Initialize notification plugin
  Future<void> initialize() async {
    if (_initialized) return;

    // Android initialization settings
    const androidSettings = AndroidInitializationSettings('ic_stat_monthglass');

    const initSettings = InitializationSettings(
      android: androidSettings,
    );

    await _notifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationTapped,
    );

    // Cold start from a notification: surface its payload the same way a
    // warm tap does, so MainNavigation can route once it's up.
    final launchDetails =
        await _notifications.getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp ?? false) {
      tappedPayload.value = launchDetails!.notificationResponse?.payload;
    }

    _initialized = true;
    debugPrint('NotificationService: Initialized successfully');
  }

  /// Payload of the most recent notification tap, consumed by
  /// MainNavigation (set to null after routing). Sub reminders carry the
  /// subscription id; card reminders carry 'card:<cardId>'.
  final ValueNotifier<String?> tappedPayload = ValueNotifier(null);

  /// Handle notification tap
  void _onNotificationTapped(NotificationResponse response) {
    debugPrint('Notification tapped: ${response.payload}');
    tappedPayload.value = response.payload;
  }

  /// Request notification permission (Android 13+)
  Future<bool> requestPermission() async {
    if (Platform.isAndroid) {
      final status = await Permission.notification.request();
      debugPrint('Notification permission status: $status');
      return status.isGranted;
    }
    return true;
  }

  /// Check if notification permission is granted
  Future<bool> hasPermission() async {
    if (Platform.isAndroid) {
      final status = await Permission.notification.status;
      return status.isGranted;
    }
    return true;
  }

  /// Work on the reminders runs one job at a time: a full rebuild while a
  /// single subscription is being updated could otherwise drop its reminders.
  Future<void> _lastJob = Future.value();

  Future<void> _enqueue(Future<void> Function() job) {
    final result = _lastJob.then((_) => job());
    _lastJob = result.catchError((Object _) {});
    return result;
  }

  /// Replace a subscription's reminders with the ones its dates and the
  /// preferences call for.
  Future<void> scheduleSubscriptionNotifications(
    Subscription subscription,
    AppPreferences preferences,
  ) async {
    if (!_initialized) {
      throw Exception('NotificationService not initialized');
    }
    if (!preferences.notificationsEnabled) return;

    await _enqueue(() async {
      final reminders = _subscriptionReminders(subscription, preferences);
      await _cancelSubscription(
        subscription.id,
        keep: {for (final reminder in reminders) reminder.id},
      );
      for (final reminder in reminders) {
        await _schedule(reminder);
      }
    });
  }

  List<Reminder> _subscriptionReminders(
    Subscription subscription,
    AppPreferences preferences,
  ) =>
      remindersFor(
        subscription,
        preferences,
        paidWith: _paidWithSuffix(subscription),
      );

  /// The reminders [subscription] should have from now on, soonest first.
  ///
  /// Covers several bills ahead: rescheduling happens when the app is opened,
  /// and someone who doesn't open it for a while must keep getting them.
  static List<Reminder> remindersFor(
    Subscription subscription,
    AppPreferences preferences, {
    String paidWith = '',
  }) {
    final now = clock.now();
    final reminders = <Reminder>[
      ..._trialReminders(subscription, preferences),
    ];

    final offsets = _renewalOffsets(preferences);
    if (offsets.isNotEmpty) {
      // Bounded: a bill can only be skipped while its reminders are already
      // past, which is at most the longest lead time.
      final bills = subscription
          .billsFrom(firstBillToRemind(subscription))
          .take(lookAheadCycles + 10)
          // The trial-end bill already gets "trial ends, cancel before"
          // reminders; a second "renews" one for the same charge contradicts
          // them.
          .where(
            (bill) => !isCoveredByTrialReminder(subscription, preferences, bill),
          )
          .toList();
      // Each lead time looks ahead on its own: for a bill every day, the next
      // ones are too close for a week's notice.
      for (final days in offsets) {
        var wanted = lookAheadCycles;
        var occurrence = 0;
        for (final bill in bills) {
          if (occurrence >= wanted) break;
          final fireAt = _fireTime(bill, days, preferences);
          if (!_mayStillArrive(fireAt)) continue;
          // A bill due today, and a reminder about to arrive, come on top of
          // the look-ahead.
          if (wanted == lookAheadCycles &&
              (_isToday(bill) || !fireAt.isAfter(now))) {
            wanted++;
          }
          reminders.add(
            _renewalReminder(
              subscription,
              bill,
              days,
              occurrence,
              fireAt,
              paidWith,
            ),
          );
          occurrence++;
        }
      }
    }

    return _upcoming(reminders);
  }

  /// How late Android may deliver a reminder, as they aren't exact alarms.
  static const Duration _deliveryDelay = Duration(minutes: 30);

  /// Whether a reminder for [fireAt] is still to come, or due but possibly
  /// not delivered yet. The latter keep their id, so that opening the app at
  /// that moment doesn't replace them with a later one.
  static bool _mayStillArrive(DateTime fireAt) =>
      fireAt.add(_deliveryDelay).isAfter(clock.now());

  static List<Reminder> _upcoming(List<Reminder> reminders) {
    return reminders.where((r) => _mayStillArrive(r.fireAt)).toList()
      ..sort((a, b) => a.fireAt.compareTo(b.fireAt));
  }

  /// Days before a renewal the user wants to be reminded, longest first.
  static List<int> _renewalOffsets(AppPreferences preferences) => [
        if (preferences.reminder7DaysEnabled) 7,
        if (preferences.reminder3DaysEnabled) 3,
        if (preferences.reminder1DayEnabled) 1,
        if (preferences.reminderOnDayEnabled) 0,
      ];

  static List<int> _trialOffsets(AppPreferences preferences) => [
        if (preferences.trialReminder7DaysEnabled) 7,
        if (preferences.trialReminder3DaysEnabled) 3,
        if (preferences.trialReminder1DayEnabled) 1,
      ];

  static DateTime _fireTime(
    DateTime date,
    int daysBefore,
    AppPreferences preferences,
  ) =>
      DateTime(
        date.year,
        date.month,
        date.day - daysBefore,
        preferences.notificationTime.hour,
        preferences.notificationTime.minute,
      );

  @visibleForTesting
  static bool isCoveredByTrialReminder(
    Subscription subscription,
    AppPreferences preferences,
    DateTime billDate,
  ) {
    final end = subscription.trialEndDate;
    if (!subscription.isFreeTrial || end == null) return false;
    if (!DateUtils.isSameDay(billDate, end)) return false;
    // Only a reminder that had a chance to arrive covers the bill: a trial
    // added the evening before it ends never gets its "ends tomorrow".
    return _trialOffsets(preferences).any(
      (days) =>
          _fireTime(end, days, preferences).isAfter(subscription.createdAt),
    );
  }

  /// The bill reminders start from: today's when there is one, otherwise the
  /// next. [Subscription.nextBillDate] is already past a bill due today, so
  /// starting there would drop the "renews today" reminder of anyone who
  /// opens the app before it fires.
  @visibleForTesting
  static DateTime firstBillToRemind(Subscription subscription) {
    final now = clock.now();
    final today = DateTime(now.year, now.month, now.day);
    // Adding a sub that starts today is not a renewal.
    final justAdded = DateUtils.isSameDay(subscription.createdAt, today) &&
        DateUtils.isSameDay(subscription.firstBillDate, today);
    final billsToday = subscription.renewalsInRange(today, today).isNotEmpty;
    return billsToday && !justAdded ? today : subscription.nextBillDate;
  }

  /// Like [firstBillToRemind], for a card's payment due date.
  @visibleForTesting
  static DateTime firstDueToRemind(CreditCardInfo card) {
    final now = clock.now();
    return nextOccurrenceOfDay(
      card.dueDay,
      DateTime(now.year, now.month, now.day - 1),
    );
  }

  static bool _isToday(DateTime date) => DateUtils.isSameDay(date, clock.now());

  /// How many future billing cycles get reminders scheduled up front.
  static const int lookAheadCycles = 3;

  static Reminder _renewalReminder(
    Subscription subscription,
    DateTime billDate,
    int daysBefore,
    int occurrence,
    DateTime fireAt,
    String paidWith,
  ) {
    // What this bill charges: for a trial every bill from trial end is at
    // the post-trial price, never the trial price.
    final amount = subscription.formatAmount(subscription.chargePerRenewal);
    final billText = DateFormat.yMMMd().format(billDate);
    final (title, body) = switch (daysBefore) {
      0 => (
          '${subscription.name} renews today',
          'Your $amount subscription is renewing today$paidWith',
        ),
      1 => (
          '${subscription.name} renews tomorrow',
          'Your $amount subscription will renew on $billText$paidWith',
        ),
      _ => (
          '${subscription.name} renews in $daysBefore days',
          'Your $amount subscription will renew on $billText$paidWith',
        ),
    };
    return Reminder(
      id: _generateNotificationId(subscription.id, daysBefore, occurrence),
      billDate: billDate,
      daysBefore: daysBefore,
      fireAt: fireAt,
      title: title,
      body: body,
      payload: subscription.id,
    );
  }

  /// "Your free trial ends in N days, cancel before being charged". Empty
  /// when the sub isn't a trial.
  static List<Reminder> _trialReminders(
    Subscription subscription,
    AppPreferences preferences,
  ) {
    final trialEnd = subscription.trialEndDate;
    if (!subscription.isFreeTrial || trialEnd == null) return const [];

    final priceAfter = subscription.priceAfterTrial;
    final amountText = priceAfter != null
        ? subscription.formatAmount(priceAfter)
        : 'the recurring price';

    return [
      for (final daysBefore in _trialOffsets(preferences))
        Reminder(
          id: _generateTrialNotificationId(subscription.id, daysBefore),
          billDate: trialEnd,
          daysBefore: daysBefore,
          fireAt: _fireTime(trialEnd, daysBefore, preferences),
          title: '${subscription.name} trial ends '
              '${daysBefore == 1 ? 'tomorrow' : 'in $daysBefore days'}',
          body: 'Cancel before ${DateFormat.yMMMd().format(trialEnd)} '
              'to avoid being charged $amountText.',
          payload: subscription.id,
        ),
    ];
  }

  /// Replace the payment-due reminders of a credit card.
  Future<void> scheduleCardDueNotifications(
    CreditCardInfo card,
    AppPreferences preferences,
  ) async {
    if (!_initialized) {
      throw Exception('NotificationService not initialized');
    }
    if (!preferences.notificationsEnabled) return;

    await _enqueue(() async {
      final reminders = cardReminders(card, preferences);
      await _cancelCard(
        card.id,
        keep: {for (final reminder in reminders) reminder.id},
      );
      for (final reminder in reminders) {
        await _schedule(reminder);
      }
    });
  }

  /// The payment-due reminders [card] should have from now on. Reuses the
  /// renewal toggles (3-day / 1-day / on-day) and notification time.
  static List<Reminder> cardReminders(
    CreditCardInfo card,
    AppPreferences preferences,
  ) {
    final offsets =
        _renewalOffsets(preferences).where((days) => days <= 3).toList();
    final reminders = <Reminder>[];

    // Look ahead: one due date per month, same rationale as renewals.
    var dueDate = firstDueToRemind(card);
    // Numbered from the first payment that can still be reminded of.
    while (offsets.isNotEmpty &&
        !_mayStillArrive(_fireTime(dueDate, offsets.last, preferences))) {
      dueDate = nextOccurrenceOfDay(card.dueDay, dueDate);
    }
    final payments = lookAheadCycles + (_isToday(dueDate) ? 1 : 0);
    for (var occurrence = 0; occurrence < payments; occurrence++) {
      final dueText = DateFormat.yMMMd().format(dueDate);
      for (final daysBefore in offsets) {
        final whenText = switch (daysBefore) {
          0 => 'today',
          1 => 'tomorrow',
          _ => 'in $daysBefore days',
        };
        reminders.add(
          Reminder(
            id: _generateCardNotificationId(card.id, daysBefore, occurrence),
            billDate: dueDate,
            daysBefore: daysBefore,
            fireAt: _fireTime(dueDate, daysBefore, preferences),
            title: '${card.name} payment due $whenText',
            body: 'Your ${card.name} credit card payment is due on $dueText.',
            payload: 'card:${card.id}',
          ),
        );
      }
      dueDate = nextOccurrenceOfDay(card.dueDay, dueDate);
    }
    return _upcoming(reminders);
  }

  /// Cancel the payment-due reminders for a credit card
  Future<void> cancelCardNotifications(String cardId) async {
    if (!_initialized) return;
    await _enqueue(() => _cancelCard(cardId));
  }

  Future<void> _cancelCard(String cardId, {Set<int> keep = const {}}) async {
    final ids = {
      for (var occurrence = 0; occurrence <= lookAheadCycles; occurrence++)
        for (final daysBefore in const [3, 1, 0])
          _generateCardNotificationId(cardId, daysBefore, occurrence),
    };
    try {
      for (final id in ids.difference(keep)) {
        await _notifications.cancel(id);
      }
    } catch (e) {
      debugPrint('Error cancelling card notifications: $e');
    }
  }

  /// Schedule a single notification
  Future<void> _schedule(Reminder reminder) async {
    final at = reminder.fireAt;
    // The local timezone set in main.dart.
    final scheduledDate = tz.TZDateTime(
      tz.local,
      at.year,
      at.month,
      at.day,
      at.hour,
      at.minute,
    );
    // Due already: left as it is, in case it is still to be delivered.
    if (scheduledDate.isBefore(tz.TZDateTime.now(tz.local))) return;

    const androidDetails = AndroidNotificationDetails(
      AppConstants.notificationChannelId,
      AppConstants.notificationChannelName,
      channelDescription: AppConstants.notificationChannelDescription,
      importance: Importance.high,
      priority: Priority.high,
      enableVibration: true,
      playSound: true,
    );

    const notificationDetails = NotificationDetails(
      android: androidDetails,
    );

    try {
      await _notifications.zonedSchedule(
        reminder.id,
        reminder.title,
        reminder.body,
        scheduledDate,
        notificationDetails,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: reminder.payload,
      );
    } catch (e) {
      debugPrint('FAILED to schedule notification: $e');
    }
  }

  /// Cancel all notifications for a specific subscription (renewal + trial)
  Future<void> cancelSubscriptionNotifications(String subscriptionId) async {
    if (!_initialized) return;
    await _enqueue(() => _cancelSubscription(subscriptionId));
  }

  /// Cancel the reminders of a sub, except those with an id in [keep].
  Future<void> _cancelSubscription(
    String subscriptionId, {
    Set<int> keep = const {},
  }) async {
    final ids = {
      // Renewal reminders (every offset × every look-ahead occurrence)
      for (var occurrence = 0; occurrence <= lookAheadCycles; occurrence++)
        for (final daysBefore in const [7, 3, 1, 0])
          _generateNotificationId(subscriptionId, daysBefore, occurrence),
      // Trial reminders
      for (final daysBefore in const [7, 3, 1])
        _generateTrialNotificationId(subscriptionId, daysBefore),
    };
    try {
      for (final id in ids.difference(keep)) {
        await _notifications.cancel(id);
      }
    } catch (e) {
      debugPrint('Error cancelling notifications: $e');
    }
  }

  /// Bring every scheduled reminder in line with the current data.
  ///
  /// Reminders that are still right stay in place throughout, so an
  /// interrupted run never leaves the user without any, and ones already on
  /// screen aren't dismissed.
  Future<void> rescheduleAllNotifications() async {
    if (!_initialized) return;

    await _enqueue(() async {
      final prefs = PreferencesService().getPreferences();
      final reminders = <Reminder>[
        if (prefs.notificationsEnabled) ...[
          for (final sub in DatabaseService().getActiveSubscriptions())
            ..._subscriptionReminders(sub, prefs),
          for (final card in CreditCardService().getAllCards())
            ...cardReminders(card, prefs),
        ],
      ];

      final keep = {for (final r in reminders) r.id};
      try {
        final pending = await _notifications.pendingNotificationRequests();
        for (final request in pending) {
          if (!keep.contains(request.id)) {
            await _notifications.cancel(request.id);
          }
        }
      } catch (e) {
        debugPrint('Could not read the scheduled reminders: $e');
        await _notifications.cancelAll();
      }
      // Scheduling an id again replaces it.
      for (final reminder in reminders) {
        await _schedule(reminder);
      }
      debugPrint('Reminders rebuilt: ${reminders.length} scheduled');
    });
  }

  /// Cancel all notifications
  Future<void> cancelAllNotifications() async {
    if (!_initialized) return;

    await _enqueue(() async {
      try {
        await _notifications.cancelAll();
      } catch (e) {
        debugPrint('Error cancelling all notifications: $e');
      }
    });
  }

  /// Generate unique notification ID from subscription ID, days offset,
  /// and look-ahead occurrence index. Occurrence 0 keeps the historical
  /// id shape; later occurrences append a '#k' discriminator.
  static int _generateNotificationId(
    String subscriptionId,
    int daysOffset, [
    int occurrence = 0,
  ]) {
    final key = occurrence == 0
        ? subscriptionId + daysOffset.toString()
        : '$subscriptionId$daysOffset#$occurrence';
    return key.hashCode;
  }

  /// Generate notification ID for trial-end reminders. Prefixed with
  /// "trial:" so it never collides with renewal reminders for the same
  /// subscription/offset pair.
  static int _generateTrialNotificationId(String subscriptionId, int daysOffset) {
    return ('trial:$subscriptionId$daysOffset').hashCode;
  }

  /// Generate notification ID for card payment-due reminders ("card:"
  /// prefix keeps the id space separate from sub/trial reminders).
  static int _generateCardNotificationId(
    String cardId,
    int daysOffset, [
    int occurrence = 0,
  ]) {
    final key = occurrence == 0
        ? 'card:$cardId$daysOffset'
        : 'card:$cardId$daysOffset#$occurrence';
    return key.hashCode;
  }

  /// " · Paid with <card or method>" suffix for renewal reminders, empty
  /// when neither is known.
  String _paidWithSuffix(Subscription subscription) {
    if (subscription.paymentMethod == 'other') return '';
    final label = paidWithLabel(
      subscription,
      card: CreditCardService().getCardById(subscription.cardId),
    );
    return label == null ? '' : ' · Paid with $label';
  }

  /// Get pending notifications (for debugging)
  Future<List<PendingNotificationRequest>> getPendingNotifications() async {
    if (!_initialized) return [];

    try {
      final requests = await _notifications.pendingNotificationRequests();
      debugPrint('Total pending notification requests: ${requests.length}');
      for (final request in requests) {
        debugPrint(' - ID: ${request.id}, Title: ${request.title}');
      }
      return requests;
    } catch (e) {
      debugPrint('Error getting pending notifications: $e');
      return [];
    }
  }

  /// Show an immediate test notification
  Future<void> showTestNotification() async {
    if (!_initialized) return;

    const androidDetails = AndroidNotificationDetails(
      AppConstants.notificationChannelId,
      AppConstants.notificationChannelName,
      channelDescription: AppConstants.notificationChannelDescription,
      importance: Importance.max,
      priority: Priority.high,
      enableVibration: true,
      playSound: true,
    );

    const notificationDetails = NotificationDetails(
      android: androidDetails,
    );

    try {
      await _notifications.show(
        999999, // Specific ID for test
        'Test Notification',
        'If you see this, notifications are working!',
        notificationDetails,
      );
      debugPrint('Test notification sent');
    } catch (e) {
      debugPrint('Failed to send test notification: $e');
    }
  }
}
