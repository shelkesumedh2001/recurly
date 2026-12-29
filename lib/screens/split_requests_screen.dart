import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/split_providers.dart';
import '../utils/adaptive.dart';
import '../widgets/common/app_empty_state.dart';
import '../widgets/split_proposal_card.dart';

class SplitRequestsScreen extends ConsumerWidget {
  const SplitRequestsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final proposalsAsync = ref.watch(pendingSplitProposalsProvider);

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: const Text('Split requests'),
        backgroundColor: theme.colorScheme.surface,
        elevation: 0,
      ),
      body: ReadableWidth(
        child: proposalsAsync.when(
          data: (proposals) {
            if (proposals.isEmpty) {
              return const AppEmptyState(
                icon: Icons.call_split,
                title: 'No pending requests',
                message:
                    'When someone in your household proposes splitting a '
                    'subscription, it appears here for you to accept or decline.',
              );
            }

            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                for (final proposal in proposals)
                  Padding(
                    // An answered one goes from the list while its card is
                    // still busy: the next must not take over that card.
                    key: ValueKey((proposal.ownerUid, proposal.subId)),
                    padding: const EdgeInsets.only(bottom: 12),
                    child: SplitProposalCard(proposal: proposal),
                  ),
              ],
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Error: $e')),
        ),
      ),
    );
  }
}
