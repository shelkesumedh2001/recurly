import 'package:flutter/material.dart';
import 'package:hive/hive.dart';

import 'constants.dart';

/// In-app "what's new" changelog.
///
/// [kAppBuild] must be bumped together with `pubspec.yaml`'s `version:` on
/// each release, and a matching [ChangelogRelease] added to [kChangelog]
/// (newest first). The sheet auto-shows once per upgrade: never on first
/// install, never on downgrade (mirrors Minus's `decideChangelog` pattern).
const String kAppBuild = '1.1.0+14';

class ChangelogRelease {
  const ChangelogRelease({required this.build, required this.notes});
  final String build;
  final List<String> notes;
}

const List<ChangelogRelease> kChangelog = [
  ChangelogRelease(
    build: '1.1.0+14',
    notes: [
      'Recurly is now Monthglass. Same app, new name: your subscriptions, reminders and household are all still here',
      'New app icon, with a second one to choose from in Settings → App icon',
      'New home-screen widgets: an hourglass of what is left to pay this month, your next bills, and the month at a glance. They match your theme',
      'New themes: Monthglass and Monthglass Light',
      'Fixed: opening the app on a renewal day no longer cancels that day\'s reminder',
      'Fixed: a bill on the 29th, 30th or 31st returns to its own day after a short month',
      'Fixed: budget limits are converted when you change the display currency, and keep their cents',
      'Fixed: the renewal calendar shows past bills, today\'s and those of archived subscriptions',
      'Fixed: card statements count bills already charged, not only those still to come',
      'Fixed: subscriptions deleted on one device no longer come back from another, and changes made offline are kept',
      'The light themes are easier to read',
      'Your old Recurly backups still restore as usual',
    ],
  ),
  ChangelogRelease(
    build: '1.0.8+13',
    notes: [
      'New: add notes to a subscription, such as the plan, the account email or how to cancel',
      'New: choose what each subscription is paid with: one of your cards, UPI, PayPal, bank transfer and more. Reminders mention it too',
      'Change your name from your profile, and your household sees the new one',
      'Fixed: messages no longer hide behind the keyboard',
      'Fixed: the sync icon no longer says Synced while offline changes are still waiting to upload',
      'Fixed: saving a category without an icon now tells you what is missing',
      'Fixed: restoring a backup on a new phone now offers to turn on reminders',
      'Fixed: the home-screen widget now shows the real price of the next bill after a free trial',
      'Fixed: the split screen no longer shows you a negative share',
    ],
  ),
  ChangelogRelease(
    build: '1.0.6+11',
    notes: [
      'Households now hold up to 6 people — split a subscription with one person or several, equally or with your own percentages',
      'Choose what your household sees: all your subscriptions, or only the ones you split. Each subscription also has its own "Visible to household" switch',
      'Your own categories now sync across your devices, and shared subscriptions show the category their owner picked',
      'Spending over time now includes subscriptions you archived, up to the day you archived them',
      'Splitting a free trial now shows each share of the price after the trial, instead of \$0.00',
      'Fixed: a sign-up interrupted by a bad connection could leave your account half set up',
    ],
  ),
  ChangelogRelease(
    build: '1.0.5+10',
    notes: [
      'New: Spending over time — see what you were billed each month, split by category, and tap a category to see just that one',
      'New: your own categories now work — file any subscription under a category you create and see it in charts, budgets and exports',
      'Made for big screens: foldables, tablets and landscape now get side navigation, your list and summary side by side, and two-column analytics',
      'Free trials: when a trial ends, the app counts the price you actually pay from then on and asks whether you kept it',
      'Household splits: price, date and archive changes now reach your partner straight away, you can change or stop a split, and leaving a household cleans up properly',
      'Analytics, budgets and exports now count your share of split subscriptions, so every screen agrees with Home',
      'Budget alerts now show on Home when you get close to your limit',
      'Fixed: Projected spending (replaced by the new spending chart), category chart proportions and colours, and the cut-off next-renewal line on Home',
      'Fixed: category emoji picker, card payment due dates, sorting by price across currencies, chart tooltips that vanished on tap, and amounts that were a cent off between screens',
    ],
  ),
  ChangelogRelease(
    build: '1.0.4+9',
    notes: [
      'Much faster app start when signed in — the app no longer waits for cloud sync before showing your subscriptions',
    ],
  ),
  ChangelogRelease(
    build: '1.0.3+8',
    notes: [
      'Adding a subscription now asks for the next bill date — pick the day it actually bills, no more guessing when you started',
      'Quick day-of-month chips when choosing the date',
      'Notification permission is now asked after your first subscription, not at launch',
      'Subtle haptics on chips, toggles, and saves',
      'Fixed: editing a subscription no longer shifts its bill dates',
      'Fixed: end-of-month billing dates stay on the right day',
    ],
  ),
  ChangelogRelease(
    build: '1.0.2+7',
    notes: [
      'Fixed: picking the same service again after closing the add sheet now works',
      'Track expensive subscriptions — the price limit is now much higher',
      'Bottom sheets now show a drag handle everywhere, so they’re easier to swipe away',
    ],
  ),
  ChangelogRelease(
    build: '1.0.1+6',
    notes: [
      'New: quick setup when you first open the app — pick your currency and theme',
      'Back up and restore your data to a file',
      'Monthly budget forecast: see projected spend and whether you’ll go over',
      'Rename your household and what you call the other member',
      'Refreshed charts and a cleaner analytics look',
      'Your sort order is now remembered, and long amounts no longer wrap',
      'Clearer category colors on the Ocean theme',
    ],
  ),
  ChangelogRelease(
    build: '1.0.0+5',
    notes: [
      'New: track credit cards — statement dates, payment due dates, and which subscriptions bill to each card',
      'Changes made offline now sync reliably once you reconnect',
      "Reminders cover your next few renewals, even if you don't open the app for a while",
      'Tap a reminder to jump straight into the app',
      'Accurate totals when subscriptions use different currencies',
      'Deleted subscriptions stop sending reminders and stay deleted across devices',
      'Category picker shows your most-used categories first',
      'Smaller, faster app build',
    ],
  ),
  ChangelogRelease(
    build: '1.0.0+4',
    notes: [
      'Fixed Google Sign-In on Play Store builds',
      'Trial subscriptions: optional price and duration picker',
      'New trial-end reminders (1/3/7 days before)',
      'Custom billing cycles',
    ],
  ),
];

const String _lastSeenKey = 'changelogLastSeenBuild';

/// Pure decision: show only on a genuine upgrade.
/// Returns the release to show, or null.
ChangelogRelease? decideChangelog(String currentBuild, String? lastSeen) {
  if (lastSeen == null) return null; // first install — baseline silently
  if (lastSeen == currentBuild) return null;
  final entry = kChangelog.where((r) => r.build == currentBuild);
  return entry.isEmpty ? null : entry.first;
}

/// Call once after first frame. Reads/writes the last-seen build in the
/// schema box (already opened by DatabaseService.initialize).
Future<void> showChangelogIfUpdated(BuildContext context) async {
  final box = await Hive.openBox<dynamic>(AppConstants.schemaBox);
  final lastSeen = box.get(_lastSeenKey) as String?;

  if (lastSeen == null) {
    await box.put(_lastSeenKey, kAppBuild); // baseline on first run
    return;
  }

  final release = decideChangelog(kAppBuild, lastSeen);
  await box.put(_lastSeenKey, kAppBuild);
  if (release == null || !context.mounted) return;
  await showChangelogSheet(context, release);
}

/// The "What's new" sheet for [release].
Future<void> showChangelogSheet(
  BuildContext context,
  ChangelogRelease release,
) async {
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    // Scroll-controlled + a scrolling notes list: the default sheet caps at
    // 9/16 of the screen and clipped "Got it" under the gesture bar on
    // ordinary phones once the notes got long.
    isScrollControlled: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(sheetContext).size.height * 0.85,
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "What's new in ${release.build.split('+').first}",
                  style: theme.textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final note in release.notes)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('•  ', style: theme.textTheme.bodyLarge),
                                Expanded(
                                  child: Text(
                                    note,
                                    style: theme.textTheme.bodyLarge,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    child: const Text('Got it'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
