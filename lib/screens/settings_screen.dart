import 'dart:async';

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/budget.dart';
import '../models/exchange_rate.dart';
import '../models/sync_status.dart';
import '../providers/app_icon_providers.dart';
import '../providers/auth_providers.dart';
import '../providers/budget_providers.dart';
import '../providers/category_providers.dart';
import '../providers/credit_card_providers.dart';
import '../providers/currency_providers.dart';
import '../providers/household_providers.dart';
import '../providers/preferences_providers.dart';
import '../providers/subscription_providers.dart';
import '../providers/sync_providers.dart';
import '../providers/theme_providers.dart';
import '../services/account_ledger.dart';
import '../services/backup_service.dart';
import '../services/budget_service.dart';
import '../services/credit_card_service.dart';
import '../services/custom_category_service.dart';
import '../services/database_service.dart';
import '../services/notification_service.dart';
import '../services/split_service.dart';
import '../services/sync_queue.dart';
import '../services/sync_service.dart';
import '../utils/adaptive.dart';
import '../utils/changelog.dart';
import '../widgets/app_icon_picker.dart';
import '../widgets/app_toast.dart';
import '../widgets/common/app_dialogs.dart';
import '../widgets/common/section_header.dart';
import '../widgets/common/settings_tile.dart';
import '../widgets/notification_primer.dart';
import 'auth_screen.dart';
import 'budget_settings_screen.dart';
import 'category_management_screen.dart';
import 'credit_cards_screen.dart';
import 'household_screen.dart';
import 'notification_settings_screen.dart';
import 'privacy_policy_screen.dart';
import 'profile_screen.dart';
import 'theme_settings_screen.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final currentPreset = ref.watch(currentPresetProvider);

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: theme.colorScheme.surface,
        automaticallyImplyLeading: false, // Remove back button since it's a main tab
        title: Text(
          'Settings',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
      ),
      body: ReadableWidth(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            // App Section
            const SectionHeader('App'),
            SettingsTile(
              icon: Icons.palette_outlined,
              title: 'Theme',
              subtitle: currentPreset.name,
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const ThemeSettingsScreen(),
                  ),
                );
              },
            ),
            if (defaultTargetPlatform == TargetPlatform.android)
              SettingsTile(
                icon: Icons.apps_rounded,
                title: 'App icon',
                subtitle:
                    ref.watch(appIconProvider).valueOrNull?.label ?? 'Choose an icon',
                onTap: () => showAppIconPicker(context),
              ),
            SettingsTile(
              icon: Icons.notifications_outlined,
              title: 'Notifications',
              subtitle: 'Manage renewal reminders',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const NotificationSettingsScreen(),
                  ),
                );
              },
            ),
            _buildBudgetCard(context, ref),
            _buildCategoriesCard(context, ref),
            _buildCreditCardsCard(context, ref),
            _buildCurrencyCard(context, ref),

            const SizedBox(height: 24),

            // Account Section
            const SectionHeader('Account'),
            _buildAuthCard(context, ref),
            _buildSyncCard(context, ref),
            _buildHouseholdNavCard(context, ref),

            const SizedBox(height: 24),

            // Data Section
            const SectionHeader('Data'),
            SettingsTile(
              icon: Icons.save_alt_rounded,
              title: 'Back up',
              subtitle: 'Save everything to a JSON file',
              onTap: () => _backup(context),
            ),
            SettingsTile(
              icon: Icons.settings_backup_restore_rounded,
              title: 'Restore',
              subtitle: 'Import a Monthglass backup file',
              onTap: () => _restore(context, ref),
            ),
            SettingsTile(
              icon: Icons.delete_outline,
              title: 'Clear all data',
              subtitle: 'Delete all subscriptions',
              onTap: () => _showClearDataDialog(context, ref),
              isDestructive: true,
            ),

            const SizedBox(height: 24),

            // About Section
            const SectionHeader('About'),
            const SettingsTile(
              icon: Icons.info_outline,
              title: 'Version',
              // kAppBuild is the single source of truth for the app version —
              // a test forces it to be bumped with pubspec on every release.
              subtitle: kAppBuild,
              onTap: null,
            ),
            SettingsTile(
              icon: Icons.privacy_tip_outlined,
              title: 'Privacy policy',
              subtitle: 'How we protect your data',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const PrivacyPolicyScreen(),
                  ),
                );
              },
            ),
            SettingsTile(
              icon: Icons.bug_report_outlined,
              title: 'Report a bug',
              subtitle: 'Help us improve',
              onTap: () async {
                // Pre-fill diagnostics so reports are actionable without a
                // back-and-forth (app build, OS, sub count).
                final diagnostics = 'App: Monthglass $kAppBuild\n'
                    'OS: Android ${Platform.operatingSystemVersion}\n'
                    'Subscriptions: ${DatabaseService().getActiveSubscriptionCount()} active\n';
                final uri = Uri.parse(
                  'mailto:shelkesumedh2001@gmail.com'
                  '?subject=${Uri.encodeComponent('Monthglass Bug Report ($kAppBuild)')}'
                  '&body=${Uri.encodeComponent('Describe the bug:\n\n\nSteps to reproduce:\n1. \n2. \n3. \n\nExpected behavior:\n\n\n--- Diagnostics (please keep) ---\n$diagnostics')}',
                );
                try {
                  await launchUrl(uri);
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('No email app found'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _backup(BuildContext context) async {
    try {
      await BackupService().shareBackup();
    } catch (_) {
      showAppToast("Couldn't create the backup file. Try again.");
    }
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Restore from backup?',
      message: 'Entries in the file replace entries with the same id — '
          'nothing else is deleted. Reminders are rescheduled after '
          'the restore.',
      confirmLabel: 'Choose file',
    );
    if (!confirmed) return;

    final BackupRestoreResult? result;
    try {
      result = await BackupService().restoreFromFile();
    } on FormatException catch (e) {
      showAppToast(e.message);
      return;
    } catch (_) {
      showAppToast("Couldn't restore — the file may be damaged.");
      return;
    }
    if (result == null) return; // picker cancelled

    if (!context.mounted) return;

    // Reload everything that renders from Hive.
    await ref.read(subscriptionProvider.notifier).loadSubscriptions();
    ref
      ..invalidate(customCategoriesProvider)
      ..invalidate(creditCardsProvider)
      ..invalidate(budgetSettingsProvider);

    // Restored subs need reminders; best-effort.
    try {
      await NotificationService().rescheduleAllNotifications();
    } catch (_) {}

    // Signed-in users: push the restored data (updatedAt was bumped, so
    // last-write-wins keeps the restored versions).
    final user = ref.read(currentFirebaseUserProvider);
    if (user != null && ref.read(isSyncEnabledProvider)) {
      unawaited(SyncService().forceSync(user.uid));
    }

    // On a new phone nothing has asked for notification permission yet, and
    // without it the reminders scheduled above would never show.
    final next = soonestRenewal(
      DatabaseService().getActiveSubscriptions(),
      ref.read(preferencesProvider),
    );
    if (next != null && context.mounted) {
      await maybeShowNotificationPrimer(context, ref, next);
    }
    final card = soonestDue(CreditCardService().getAllCards());
    if (next == null && card != null && context.mounted) {
      await maybeShowCardNotificationPrimer(context, ref, card);
    }

    // Last, so the message doesn't cover the prompt's buttons.
    showAppToast(result.summary);
  }

  Widget _buildBudgetCard(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final (:settings, :converted) = ref.watch(displayBudgetProvider);
    final status = ref.watch(budgetStatusProvider);
    final displayCurrency = ref.watch(displayCurrencyProvider);

    String subtitle;
    Widget? trailing;

    if (settings.hasBudget && !converted) {
      subtitle = 'Waiting for exchange rates';
    } else if (settings.hasBudget) {
      final limit = ref
          .watch(currencyServiceProvider)
          .formatAmount(settings.overallMonthlyBudget!, displayCurrency);
      subtitle = '$limit/month';
      if (status == BudgetStatus.warning || status == BudgetStatus.exceeded) {
        trailing = Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: status == BudgetStatus.exceeded
                ? theme.colorScheme.error.withValues(alpha: 0.15)
                : theme.colorScheme.tertiary.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            status.displayName,
            style: TextStyle(
              color: status == BudgetStatus.exceeded
                  ? theme.colorScheme.error
                  : theme.colorScheme.tertiary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      }
    } else {
      subtitle = 'Set spending limits';
    }

    return SettingsTile(
      icon: Icons.account_balance_wallet_outlined,
      title: 'Budget',
      subtitle: subtitle,
      trailing: trailing,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => const BudgetSettingsScreen(),
          ),
        );
      },
    );
  }

  Widget _buildCategoriesCard(BuildContext context, WidgetRef ref) {
    final customCount = ref.watch(customCategoriesCountProvider);
    final subtitle = customCount > 0
        ? '$customCount custom ${customCount == 1 ? 'category' : 'categories'}'
        : 'Manage subscription categories';

    return SettingsTile(
      icon: Icons.category_outlined,
      title: 'Categories',
      subtitle: subtitle,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => const CategoryManagementScreen(),
          ),
        );
      },
    );
  }

  Widget _buildCreditCardsCard(BuildContext context, WidgetRef ref) {
    final cardCount = ref.watch(creditCardsProvider).length;
    final subtitle = cardCount > 0
        ? '$cardCount ${cardCount == 1 ? 'card' : 'cards'} tracked'
        : 'Track statement and payment due dates';

    return SettingsTile(
      icon: Icons.credit_card_outlined,
      title: 'Credit cards',
      subtitle: subtitle,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => const CreditCardsScreen(),
          ),
        );
      },
    );
  }

  Widget _buildCurrencyCard(BuildContext context, WidgetRef ref) {
    final displayCurrency = ref.watch(displayCurrencyProvider);
    final currencyInfo = CurrencyInfo.getByCode(displayCurrency);
    final ratesAsync = ref.watch(exchangeRatesProvider);

    String subtitle = currencyInfo != null
        ? '${currencyInfo.flag} ${currencyInfo.name}'
        : displayCurrency;

    // Show last update status
    ratesAsync.whenData((rates) {
      if (rates != null && rates.isStale) {
        subtitle += ' • Rates outdated';
      }
    });

    return SettingsTile(
      icon: Icons.currency_exchange,
      title: 'Display currency',
      subtitle: subtitle,
      onTap: () => _showCurrencyPicker(context, ref),
    );
  }

  void _showCurrencyPicker(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final currentCurrency = ref.read(displayCurrencyProvider);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return DraggableScrollableSheet(
          initialChildSize: 0.7,
          minChildSize: 0.5,
          maxChildSize: 0.9,
          expand: false,
          builder: (context, scrollController) {
            return Column(
              children: [
                // Handle bar
                Container(
                  margin: const EdgeInsets.only(top: 12, bottom: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outline.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Title
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Select Display Currency',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Divider(height: 1),
                // Currency list
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    itemCount: CurrencyInfo.all.length,
                    itemBuilder: (context, index) {
                      final currency = CurrencyInfo.all[index];
                      final isSelected = currency.code == currentCurrency;

                      return ListTile(
                        leading: Text(
                          currency.flag ?? '',
                          style: const TextStyle(fontSize: 24),
                        ),
                        title: Text(
                          currency.name,
                          style: TextStyle(
                            fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                        subtitle: Text('${currency.code} • ${currency.symbol}'),
                        trailing: isSelected
                            ? Icon(Icons.check_circle, color: theme.colorScheme.primary)
                            : null,
                        onTap: () {
                          ref.read(displayCurrencyProvider.notifier).setCurrency(currency.code);
                          Navigator.pop(context);
                          // Refresh exchange rates if needed
                          ref.read(refreshRatesProvider)();
                        },
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildAuthCard(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isSignedIn = ref.watch(isSignedInProvider);
    final profileAsync = ref.watch(currentUserProfileProvider);

    if (isSignedIn) {
      final profile = profileAsync.value;
      final name = profile?.displayName.trim() ?? '';
      return SettingsTile(
        icon: Icons.person,
        title: name.isEmpty ? 'Profile' : name,
        subtitle: profile?.email ?? 'Signed in',
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (context) => const ProfileScreen()),
          );
        },
        trailing: profile?.isPro == true
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      theme.colorScheme.primary,
                      theme.colorScheme.tertiary,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'PRO',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
              )
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Free',
                  style: TextStyle(
                    color: theme.colorScheme.onPrimaryContainer,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
      );
    }

    return SettingsTile(
      icon: Icons.person_outline,
      title: 'Sign in',
      subtitle: 'Sync data across devices',
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (context) => const AuthScreen()),
        );
      },
    );
  }

  Widget _buildSyncCard(BuildContext context, WidgetRef ref) {
    final isSignedIn = ref.watch(isSignedInProvider);
    if (!isSignedIn) return const SizedBox.shrink();

    final syncStatus = ref.watch(syncStatusProvider).value ?? SyncStatus.idle;

    String subtitle;
    switch (syncStatus) {
      case SyncStatus.synced:
        subtitle = 'All data synced';
      case SyncStatus.syncing:
        subtitle = 'Syncing...';
      case SyncStatus.error:
        subtitle = 'Sync error — tap to retry';
      case SyncStatus.offline:
        subtitle = 'Offline — will sync when connected';
      default:
        subtitle = 'Cloud sync';
    }

    return SettingsTile(
      icon: syncStatus == SyncStatus.synced
          ? Icons.cloud_done_outlined
          : syncStatus == SyncStatus.error
              ? Icons.cloud_off_outlined
              : Icons.cloud_sync_outlined,
      title: 'Cloud sync',
      subtitle: subtitle,
      onTap: syncStatus == SyncStatus.error
          ? () {
              final user = ref.read(currentFirebaseUserProvider);
              if (user != null) {
                ref.read(syncServiceProvider).forceSync(user.uid);
              }
            }
          : null,
    );
  }

  Widget _buildHouseholdNavCard(BuildContext context, WidgetRef ref) {
    final isSignedIn = ref.watch(isSignedInProvider);
    if (!isSignedIn) return const SizedBox.shrink();

    final householdAsync = ref.watch(currentHouseholdProvider);
    final household = householdAsync.value;

    return SettingsTile(
      icon: Icons.people_outline,
      title: 'Household',
      subtitle: household != null
          ? '${household.name} (${household.members.length} ${household.members.length == 1 ? 'member' : 'members'})'
          : 'Create or join a household',
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (context) => const HouseholdScreen()),
        );
      },
    );
  }

  void _showClearDataDialog(BuildContext context, WidgetRef ref) {
    final signedIn = ref.read(currentFirebaseUserProvider) != null;
    // Signed out, the cloud can't be cleared.
    final keepsCloud = !signedIn && AccountLedger().dataOwner != null;
    showDialog(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          title: const Text('Clear all data?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('This will permanently delete:'),
              const SizedBox(height: 12),
              _buildBullet(theme, 'All your subscriptions'),
              _buildBullet(theme, 'Credit cards, budgets and your categories'),
              if (signedIn) ...[
                _buildBullet(theme, 'Cloud synced data'),
                _buildBullet(theme, 'Splits and split proposals'),
              ],
              _buildBullet(theme, 'Scheduled notifications'),
              const SizedBox(height: 12),
              if (keepsCloud) ...[
                const Text(
                  'What is saved in your account stays there. Sign in first '
                  'to delete that too.',
                ),
                const SizedBox(height: 12),
              ],
              Text(
                'This action cannot be undone.',
                style: TextStyle(
                  color: theme.colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _showFinalConfirmation(context, ref);
              },
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
              ),
              child: const Text('Continue'),
            ),
          ],
        );
      },
    );
  }

  void _showFinalConfirmation(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          title: const Text('Are you sure?'),
          content: const Text(
            'All data will be permanently erased. '
            'You will not be able to recover it.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Go Back'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _clearAllData(context, ref);
              },
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
              ),
              child: const Text('Delete Everything'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBullet(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('  •  ', style: TextStyle(color: theme.colorScheme.error)),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }

  Future<void> _clearAllData(BuildContext context, WidgetRef ref) async {
    final uid = ref.read(currentFirebaseUserProvider)?.uid;
    final sync = SyncService();
    try {
      // Sync would answer every delete with one of its own, or bring back
      // what isn't deleted yet.
      sync.dispose();
      try {
        // The cloud first: if that fails, nothing is lost on this device.
        if (uid != null) {
          // Or the split sync would bring back my copies of them.
          await SplitService().leaveAllSplits(uid);
          await sync.deleteCloudData(uid, forGood: false);
        }

        await DatabaseService().deleteAllSubscriptions();
        await CreditCardService().deleteAll();
        await CustomCategoryService().deleteAll();
        await BudgetService().saveSettings(BudgetSettings());
        if (uid != null) {
          await SyncQueue().removeAllFor(uid);
        } else if (AccountLedger().dataOwner case final owner?) {
          await SyncQueue().cancelPushes(owner);
        }
      } finally {
        if (uid != null) {
          await sync.initialize(uid);
          ref.invalidate(householdSyncProvider);
        }
      }

      await ref.read(subscriptionProvider.notifier).loadSubscriptions();
      ref
        ..invalidate(customCategoriesProvider)
        ..invalidate(creditCardsProvider)
        ..invalidate(budgetSettingsProvider);
      await NotificationService().rescheduleAllNotifications();

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('All data cleared'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to clear data: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }
}
