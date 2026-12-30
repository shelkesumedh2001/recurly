import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/split_proposal.dart';
import '../providers/auth_providers.dart';
import '../providers/household_providers.dart';
import '../providers/split_providers.dart';
import '../providers/subscription_providers.dart';
import '../services/split_service.dart';
import '../utils/error_text.dart';

class SplitProposalCard extends ConsumerStatefulWidget {
  const SplitProposalCard({
    super.key,
    required this.proposal,
  });

  final SplitProposal proposal;

  @override
  ConsumerState<SplitProposalCard> createState() => _SplitProposalCardState();
}

class _SplitProposalCardState extends ConsumerState<SplitProposalCard> {
  bool _isLoading = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = widget.proposal;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.call_split,
                color: theme.colorScheme.primary,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Split request from '
                  '${ref.watch(memberNameProvider)(widget.proposal.ownerUid)}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          Text(
            p.subscriptionName,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Total: ${p.formatAmount(p.totalPrice)}'
                '${p.afterTrial ? ' after trial' : ''}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
              Text(
                'Your share: ${p.formatAmount(p.partnerShareAmount)} (${p.partnerSharePercent.round()}%)',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _isLoading ? null : _reject,
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Decline'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _isLoading ? null : _accept,
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isLoading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Accept'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _accept() {
    final proposal = widget.proposal;
    final subscriptions = ref.read(subscriptionProvider.notifier);
    return _answer((splits, uid) async {
      await splits.acceptSplit(partnerUid: uid, proposal: proposal);
      // Reload subscriptions so reference sub appears immediately
      unawaited(subscriptions.loadSubscriptions());
      return 'Split accepted for ${proposal.subscriptionName}';
    });
  }

  Future<void> _reject() {
    final proposal = widget.proposal;
    return _answer((splits, uid) async {
      await splits.rejectSplit(partnerUid: uid, proposal: proposal);
      return null;
    });
  }

  /// Runs [answer], which returns what to tell the user when it worked. By
  /// then this card can be gone, as an answered request leaves the list.
  Future<void> _answer(
    Future<String?> Function(SplitService splits, String uid) answer,
  ) async {
    final user = ref.read(currentFirebaseUserProvider);
    if (user == null) return;
    final splits = ref.read(splitServiceProvider);
    final messenger = ScaffoldMessenger.of(context);

    setState(() => _isLoading = true);
    String? message;
    try {
      message = await answer(splits, user.uid);
    } catch (e) {
      message = errorText(e);
    }
    if (mounted) setState(() => _isLoading = false);
    if (message == null || !messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }
}
