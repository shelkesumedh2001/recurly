import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/subscription.dart';
import '../providers/auth_providers.dart';
import '../providers/category_providers.dart';
import '../providers/credit_card_providers.dart';
import '../providers/household_providers.dart';
import '../providers/subscription_providers.dart';
import '../theme/app_tokens.dart';
import '../utils/adaptive.dart';
import '../utils/payment_methods.dart';
import '../utils/split_copies.dart';
import 'add_subscription_sheet.dart';
import 'app_toast.dart';
import 'category/category_icon.dart';
import 'common/app_dialogs.dart';
import 'common/detail_row.dart';
import 'split_subscription_sheet.dart';
import 'trial/trial_badge.dart';

class SubscriptionCard extends ConsumerWidget {
  const SubscriptionCard({
    super.key,
    required this.subscription,
    this.isPartnerSub = false,
    this.showSwipeHint = false,
  });
  final Subscription subscription;
  final bool isPartnerSub;
  final bool showSwipeHint;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final urgencyColor =
        AppTokens.of(context).urgency(subscription.daysUntilRenewal);

    // Capture providers and data before widget can be disposed
    final subscriptionNotifier = ref.read(subscriptionProvider.notifier);
    final subscriptionId = subscription.id;
    final subscriptionName = subscription.name;

    // Partner subs and my copies of their split subs are read-only (no
    // swipe, no context menu): the owner edits them, and any local change
    // to a copy would be overwritten by the owner's doc.
    if (isPartnerSub || _isSplitCopy(ref)) {
      return _buildCardContent(context, ref, theme, urgencyColor);
    }

    final card = Dismissible(
      key: Key(subscription.id),
      background: _buildSwipeBackground(
          context, Alignment.centerLeft, Colors.blue, Icons.edit,),
      secondaryBackground: _buildSwipeBackground(
          context, Alignment.centerRight, Colors.red, Icons.delete,),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.endToStart) {
          // Swipe left to delete
          return _showDeleteDialog(context);
        } else {
          // Swipe right to edit
          _showEditDialog(context, ref);
          return false;
        }
      },
      onDismissed: (direction) async {
        if (direction == DismissDirection.endToStart) {
          // Notifier handles cancelling notifications + remote sync.
          await subscriptionNotifier.moveToRecentlyDeleted(subscriptionId);

          // Use a custom Overlay-based toast — the previous SnackBar
          // approach didn't auto-dismiss in this app's nested-Scaffold
          // + FAB layout (animation status never reached `completed`,
          // so the messenger's internal timer never armed).
          showAppToast(
            '$subscriptionName moved to recently deleted',
            actionLabel: 'Undo',
            onAction: () async {
              // Notifier reschedules notifications + re-pushes to remote.
              await subscriptionNotifier
                  .restoreFromRecentlyDeleted(subscriptionId);
            },
          );
        }
      },
      child: _buildCardContent(context, ref, theme, urgencyColor),
    );

    if (showSwipeHint) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          card,
          _SwipeHintBar(),
        ],
      );
    }

    return card;
  }

  Widget _buildCardContent(BuildContext context, WidgetRef ref, ThemeData theme,
      Color urgencyColor,) {
    // Otherwise the badge leaves no room for the name.
    final largeText = isLargeText(context);
    final trialBadge = subscription.isFreeTrial
        ? TrialBadge(subscription: subscription, compact: true)
        : null;
    final priceBelow = textScaleOf(context) > 1.5;
    final price = Column(
      crossAxisAlignment:
          priceBelow ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        Text(
          // An ended trial is billed at its post-trial price
          // (formattedPrice already says so) — no "FREE".
          _inTrial && subscription.price == 0
              ? 'FREE'
              : subscription.formattedPrice,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
            color: _inTrial ? theme.colorScheme.primary : null,
          ),
        ),
        const SizedBox(height: 2),
        if (_inTrial && subscription.priceAfterTrial != null)
          Text(
            '${subscription.formatAmount(subscription.priceAfterTrial!)} after',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface
                  .withValues(alpha: 0.6),
              fontWeight: FontWeight.w500,
            ),
          )
        else
          Text(
            subscription.billingCycle.displayName.toLowerCase(),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface
                  .withValues(alpha: 0.6),
              fontWeight: FontWeight.w500,
            ),
          ),
      ],
    );

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.outline.withValues(alpha: 0.08),
          width: 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _showDetailsSheet(context, ref),
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                // Logo/Icon
                _buildLogo(context, ref, urgencyColor),

                const SizedBox(width: 16),

                // Name and renewal info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (isPartnerSub) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2,),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.tertiary
                                    .withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Icon(
                                Icons.people,
                                size: 14,
                                color: theme.colorScheme.tertiary,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              subscription.name,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.2,
                              ),
                              maxLines: largeText ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (trialBadge != null && !largeText) ...[
                            const SizedBox(width: 8),
                            trialBadge,
                          ],
                          if (_hasSplit() || _isSplitCopy(ref)) ...[
                            const SizedBox(width: 6),
                            Icon(
                              Icons.call_split,
                              semanticLabel: 'Split',
                              size: 16,
                              color: theme.colorScheme.primary
                                  .withValues(alpha: 0.6),
                            ),
                          ],
                        ],
                      ),
                      if (trialBadge != null && largeText) ...[
                        const SizedBox(height: 6),
                        trialBadge,
                      ],
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: urgencyColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              subscription.isFreeTrial
                                  ? subscription.trialStatusText
                                  : _getRenewalText(),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.6),
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: largeText ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      if (priceBelow) ...[
                        const SizedBox(height: 8),
                        price,
                      ],
                    ],
                  ),
                ),

                if (!priceBelow) ...[
                  const SizedBox(width: 12),
                  price,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSwipeBackground(
      BuildContext context, Alignment alignment, Color color, IconData icon,) {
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

  /// Build logo or placeholder
  Widget _buildLogo(BuildContext context, WidgetRef ref, Color urgencyColor) {
    // If logoUrl exists, try to load network image
    if (subscription.logoUrl != null && subscription.logoUrl!.isNotEmpty) {
      return Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white,
          border: Border.all(
            color: urgencyColor.withValues(alpha: 0.2),
            width: 2,
          ),
        ),
        child: ClipOval(
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Image.asset(
              subscription.logoUrl!,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) {
                // Fallback to emoji if image fails
                return Container(
                  color: urgencyColor.withValues(alpha: 0.12),
                  child: Center(
                    child: CategoryIcon(
                      ref.read(categoryOfProvider)(subscription),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
    }

    // Original emoji fallback
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: urgencyColor.withValues(alpha: 0.12),
      ),
      child: Center(
        child: CategoryIcon(ref.read(categoryOfProvider)(subscription)),
      ),
    );
  }

  /// Check if subscription has a split
  /// A trial that hasn't ended yet (still billed at the trial price).
  bool get _inTrial =>
      subscription.isFreeTrial && !subscription.isTrialExpired;

  /// My copy of a sub my partner owns and splits with me (priced at my
  /// share already).
  bool _isSplitCopy(WidgetRef ref) {
    // Their own record, shown in the household list, isn't a copy.
    if (isPartnerSub) return false;
    final uid = ref.read(localDataUidProvider);
    final owner = subscription.ownerUid;
    return owner != null && uid != null && owner != uid;
  }

  /// What I pay per bill of this split sub, or null when it is someone
  /// else's and I'm not part of the split.
  double? _myShareAmount(WidgetRef ref) {
    if (!isPartnerSub) {
      return ownerShareAmount(subscription.currentPrice, subscription.splitWith);
    }
    final uid = ref.read(currentFirebaseUserProvider)?.uid;
    final share = uid == null ? null : acceptedShareFor(subscription, uid);
    return share == null ? null : subscription.currentPrice * share;
  }

  /// "Sam 50%" / "Sam 33%, Alex 33% · waiting for Alex".
  String _splitSummary(WidgetRef ref) {
    final memberName = ref.read(memberNameProvider);
    final myUid = ref.read(currentFirebaseUserProvider)?.uid;
    String nameOf(String? uid) =>
        uid != null && uid == myUid ? 'You' : memberName(uid);
    final entries = subscription.splitWith ?? const <Map<String, dynamic>>[];
    String pct(Object? p) => p is num ? '${p.round()}%' : '';
    final parts = [
      for (final e in entries) '${nameOf(e['uid'] as String?)} ${pct(e['sharePercent'])}',
    ];
    final waiting = [
      for (final e in entries)
        if (e['accepted'] != true) nameOf(e['uid'] as String?),
    ];
    return '${parts.join(', ')}'
        '${waiting.isEmpty ? '' : ' · waiting for ${waiting.join(', ')}'}';
  }

  bool _hasSplit() {
    return subscription.splitWith != null && subscription.splitWith!.isNotEmpty;
  }

  /// Get renewal text with urgency
  String _getRenewalText() {
    final days = subscription.daysUntilRenewal;

    if (days == 0) {
      return 'Renews today';
    } else if (days == 1) {
      return 'Renews tomorrow';
    } else if (days < 7) {
      return 'Renews in $days days';
    } else if (days < 30) {
      return 'Renews in $days days';
    } else {
      final dateFormat = DateFormat('MMM dd');
      return 'Next: ${dateFormat.format(subscription.nextBillDate)}';
    }
  }

  Future<bool> _showDeleteDialog(BuildContext context) {
    return showConfirmDialog(
      context,
      title: 'Delete subscription?',
      message: '${subscription.name} will move to Recently deleted. '
          'You can restore it within 30 days.',
      confirmLabel: 'Delete',
      destructive: true,
    );
  }

  void _showEditDialog(BuildContext context, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AddSubscriptionSheet(subscription: subscription),
    );
  }

  void _showDetailsSheet(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final urgencyColor =
        AppTokens.of(context).urgency(subscription.daysUntilRenewal);

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        final renewalPill = _RenewalPill(
          days: subscription.daysUntilRenewal,
          color: urgencyColor,
        );
        return Container(
          margin: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(AppRadius.xl),
          ),
          // Cap the height so long detail lists (trial + split + card)
          // scroll instead of overflowing on small screens.
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Drag handle (the floating card suppresses the framework
                  // one, so each floating sheet draws its own).
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color:
                            theme.colorScheme.onSurface.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  // Header: logo, name/category, renewal countdown pill
                  Row(
                    children: [
                      _buildLogo(context, ref, urgencyColor),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              subscription.name,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              ref.read(categoryOfProvider)(subscription).name,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurface
                                    .withValues(alpha: 0.6),
                              ),
                            ),
                            if (isLargeText(context)) ...[
                              const SizedBox(height: 8),
                              renewalPill,
                            ],
                          ],
                        ),
                      ),
                      if (!isLargeText(context)) ...[
                        const SizedBox(width: 12),
                        renewalPill,
                      ],
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Partner badge
                  if (isPartnerSub) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color:
                            theme.colorScheme.tertiary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(AppRadius.xs),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.people,
                            size: 16,
                            color: theme.colorScheme.tertiary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            "${ref.read(memberNameProvider)(subscription.ownerUid)}'s subscription",
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.tertiary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // Details
                  DetailRow('Price', subscription.formattedPrice),
                  DetailRow('Billing', subscription.billingCycle.displayName),
                  DetailRow(
                    'Next bill',
                    '${DateFormat('MMM dd, yyyy').format(subscription.nextBillDate)}'
                        ' · ${_renewalCountdownText()}',
                  ),
                  DetailRow(
                    'Monthly cost',
                    subscription.formatAmount(subscription.monthlyEquivalent),
                  ),
                  if (ref.read(cardByIdProvider(subscription.cardId))
                      case final card?)
                    DetailRow(
                      'Paid with',
                      '${card.name} · payment due ${DateFormat('MMM d').format(card.dueDateForCharge(subscription.nextBillDate))}',
                    )
                  else if (!isPartnerSub && subscription.paymentMethod != null)
                    DetailRow(
                      'Paid with',
                      paymentMethodLabel(subscription.paymentMethod!),
                    ),
                  if (_isSplitCopy(ref))
                    DetailRow(
                      'Split',
                      '${ref.read(memberNameProvider)(subscription.ownerUid)} pays the bill · price is your share',
                    )
                  else if (_hasSplit()) ...[
                    DetailRow('Split', _splitSummary(ref)),
                    if (_myShareAmount(ref) case final share?)
                      DetailRow('Your share', subscription.formatAmount(share)),
                  ],

                  if (subscription.notes?.trim().isNotEmpty ?? false) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Notes',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.65),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subscription.notes!.trim(),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],

                  // Split button (only for own subs in a household)
                  if (!isPartnerSub &&
                      !_isSplitCopy(ref) &&
                      ref.read(isInHouseholdProvider)) ...[
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(context);
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => SplitSubscriptionSheet(
                              subscription: subscription,
                            ),
                          );
                        },
                        icon: const Icon(Icons.call_split, size: 18),
                        label: Text(
                          _hasSplit()
                              ? 'Manage split'
                              : ref.read(othersLabelProvider) == 'Others'
                                  ? 'Split'
                                  : 'Split with ${ref.read(othersLabelProvider)}',
                        ),
                      ),
                    ),
                  ],

                  const SizedBox(height: 20),

                  // Actions. The sheet dismisses by swipe/scrim, so own subs
                  // don't need a Close button.
                  if (isPartnerSub || _isSplitCopy(ref))
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Close'),
                      ),
                    )
                  else ...[
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: () {
                              Navigator.pop(context);
                              _showEditDialog(context, ref);
                            },
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: const Text('Edit'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              // Capture the notifier BEFORE any await —
                              // after Navigator.pop this card may be
                              // disposed and ref unusable.
                              final notifier =
                                  ref.read(subscriptionProvider.notifier);

                              final confirmed = await showConfirmDialog(
                                context,
                                title: 'Archive subscription?',
                                message: '${subscription.name} moves to '
                                    'Archived and stops counting toward '
                                    'your totals. You can unarchive it '
                                    'any time.',
                                confirmLabel: 'Archive',
                              );
                              if (!confirmed) return;
                              if (context.mounted) {
                                Navigator.pop(context);
                              }
                              await notifier
                                  .archiveSubscription(subscription.id);
                              showAppToast(
                                '${subscription.name} archived',
                                actionLabel: 'Undo',
                                onAction: () async {
                                  await notifier
                                      .unarchiveSubscription(subscription.id);
                                },
                              );
                            },
                            icon: const Icon(Icons.archive_outlined, size: 18),
                            label: const Text('Archive'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        onPressed: () async {
                          // Capture before awaits (see Archive above).
                          final notifier =
                              ref.read(subscriptionProvider.notifier);

                          final confirmed = await _showDeleteDialog(context);
                          if (!confirmed) return;
                          if (context.mounted) {
                            Navigator.pop(context);
                          }
                          // Notifier cancels notifications + syncs remote.
                          await notifier.moveToRecentlyDeleted(subscription.id);
                          showAppToast(
                            '${subscription.name} moved to recently deleted',
                            actionLabel: 'Undo',
                            onAction: () async {
                              await notifier
                                  .restoreFromRecentlyDeleted(subscription.id);
                            },
                          );
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        icon: const Icon(Icons.delete_outlined, size: 18),
                        label: const Text('Delete'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// "renews today" / "in 3 days" for the merged next-bill row.
  String _renewalCountdownText() {
    final days = subscription.daysUntilRenewal;
    if (days == 0) return 'today';
    if (days == 1) return 'tomorrow';
    return 'in $days days';
  }
}

class _SwipeHintBar extends StatefulWidget {
  @override
  State<_SwipeHintBar> createState() => _SwipeHintBarState();
}

class _SwipeHintBarState extends State<_SwipeHintBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<double> _height;
  Timer? _dismissTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _opacity = Tween<double>(begin: 1, end: 0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOut),
    );
    _height = Tween<double>(begin: 1, end: 0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
    _dismissTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _controller.duration = AppMotion.of(context, _controller.duration!);
      _controller.forward();
    });
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintStyle = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
      fontWeight: FontWeight.w500,
      letterSpacing: 0.3,
    );
    return SizeTransition(
      sizeFactor: _height,
      axisAlignment: -1,
      child: FadeTransition(
        opacity: _opacity,
        child: Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 2, left: 8, right: 8),
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              children: [
                Text('\u2190 swipe to delete', style: hintStyle),
                Text('swipe to edit \u2192', style: hintStyle),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Urgency-tinted countdown pill for the details sheet header.
class _RenewalPill extends StatelessWidget {
  const _RenewalPill({required this.days, required this.color});

  final int days;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = days == 0
        ? 'today'
        : days == 1
            ? 'tomorrow'
            : '$days days';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
