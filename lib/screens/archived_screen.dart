import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/subscription.dart';
import '../providers/auth_providers.dart';
import '../providers/category_providers.dart';
import '../providers/household_providers.dart';
import '../providers/subscription_providers.dart';
import '../utils/adaptive.dart';
import '../widgets/app_toast.dart';
import '../widgets/category/category_icon.dart';
import '../widgets/common/app_empty_state.dart';
import '../widgets/restore_sheet.dart';

class ArchivedScreen extends ConsumerWidget {
  const ArchivedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Reloaded after every archive, restore and delete.
    ref.watch(subscriptionProvider);
    final databaseService = ref.watch(databaseServiceProvider);
    final archivedSubscriptions = databaseService.getArchivedSubscriptions();

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: theme.colorScheme.surface,
        title: Text(
          'Archived',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
      ),
      body: ReadableWidth(
        child: archivedSubscriptions.isEmpty
            ? const AppEmptyState(
                icon: Icons.archive_outlined,
                title: 'No archived subscriptions',
                message:
                    'Archiving pauses a subscription without deleting its '
                    'history. Archive one from its details sheet and it '
                    'lands here.',
              )
            : CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(20),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final subscription = archivedSubscriptions[index];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _ArchivedCard(subscription: subscription),
                          );
                        },
                        childCount: archivedSubscriptions.length,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

}

class _ArchivedCard extends ConsumerWidget {

  const _ArchivedCard({required this.subscription});
  final Subscription subscription;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    final isSplitCopy = _isSplitCopy(ref);

    return Dismissible(
      key: Key(subscription.id),
      direction: isSplitCopy
          ? DismissDirection.none
          : DismissDirection.horizontal,
      background: _buildSwipeBackground(
        context,
        Alignment.centerLeft,
        Colors.green,
        Icons.unarchive,
      ),
      secondaryBackground: _buildSwipeBackground(
        context,
        Alignment.centerRight,
        Colors.red,
        Icons.delete_forever,
      ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.endToStart) {
          // Delete permanently
          return _showDeleteDialog(context);
        } else {
          // Unarchive
          return true;
        }
      },
      onDismissed: (direction) {
        final notifier = ref.read(subscriptionProvider.notifier);
        if (direction == DismissDirection.endToStart) {
          _delete(notifier);
        } else {
          _unarchive(notifier);
        }
      },
      child: Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: theme.colorScheme.outline.withValues(alpha: 0.08),
            width: 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: isSplitCopy
                ? () => showAppToast(
                      '${ref.read(memberNameProvider)(subscription.ownerUid)} '
                      'pays for ${subscription.name}, so only they can '
                      'unarchive or delete it',
                    )
                : () => _showActionsSheet(context, ref),
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  // Logo
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    ),
                    child: Center(
                      child: CategoryIcon(ref.watch(categoryOfProvider)(subscription)),
                    ),
                  ),

                  const SizedBox(width: 16),

                  // Name and info
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          subscription.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.2,
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _archivedOn,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Price
                  Text(
                    subscription.formattedPrice,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSwipeBackground(
    BuildContext context,
    Alignment alignment,
    Color color,
    IconData icon,
  ) {
    return Container(
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Icon(icon, color: Colors.white, size: 28),
    );
  }

  /// Older versions didn't note the day. For a trial that was cancelled it is
  /// its last day, not the one it was archived on.
  String get _archivedOn => switch (subscription.archivedAt) {
        final day? => 'Ended on ${DateFormat('MMM d, yyyy').format(day)}',
        null => 'Archived',
      };

  /// Whether this is my copy of a sub someone splits with me. It follows
  /// theirs, so a change made here would be undone.
  bool _isSplitCopy(WidgetRef ref) {
    final uid = ref.watch(localDataUidProvider);
    final owner = subscription.ownerUid;
    return owner != null && uid != null && owner != uid;
  }

  void _showActionsSheet(BuildContext context, WidgetRef ref) {
    // Read before the sheet opens: once unarchived or deleted, this card is
    // gone, and its ref with it.
    final notifier = ref.read(subscriptionProvider.notifier);
    final database = ref.read(databaseServiceProvider);

    showRestoreSheet(
      context,
      name: subscription.name,
      caption: _archivedOn,
      restoreIcon: Icons.unarchive,
      restoreLabel: 'Unarchive',
      isStillThere: () {
        final now = database.getSubscriptionById(subscription.id);
        return now != null && now.isArchived && now.deletedAt == null;
      },
      onRestore: () => _unarchive(notifier),
      confirmDelete: _showDeleteDialog,
      onDelete: () => _delete(notifier),
    );
  }

  // Both through the notifier: a change made on this device alone would be
  // undone by the next sync.
  Future<void> _unarchive(SubscriptionNotifier notifier) async {
    await notifier.unarchiveSubscription(subscription.id);
    showAppToast('${subscription.name} restored');
  }

  Future<void> _delete(SubscriptionNotifier notifier) async {
    await notifier.deleteSubscription(subscription.id);
    showAppToast('${subscription.name} deleted permanently');
  }

  Future<bool> _showDeleteDialog(BuildContext context) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) {
            final theme = Theme.of(context);
            return AlertDialog(
              title: const Text('Delete permanently?'),
              content: Text(
                'This will permanently delete ${subscription.name}. This action cannot be undone.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  style: FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                  ),
                  child: const Text('Delete'),
                ),
              ],
            );
          },
        ) ??
        false;
  }
}
