import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/split_proposal.dart';
import '../services/split_service.dart';
import 'auth_providers.dart';
import 'household_providers.dart';

/// Provider for the split service singleton
final splitServiceProvider = Provider<SplitService>((ref) {
  return SplitService();
});

/// The split requests in the user's inbox, whoever sent them.
final _splitInboxProvider = StreamProvider<List<SplitProposal>>((ref) {
  final user = ref.watch(currentFirebaseUserProvider);
  if (user == null) return Stream.value([]);
  final splitService = ref.watch(splitServiceProvider);
  return splitService.listenToSplitProposals(user.uid);
});

/// The split requests the user can answer: from people in their household.
/// Others can be left in the inbox when a household is disbanded.
final pendingSplitProposalsProvider =
    Provider<AsyncValue<List<SplitProposal>>>((ref) {
  final inbox = ref.watch(_splitInboxProvider);
  final profile = ref.watch(currentUserProfileProvider).valueOrNull;
  final household = ref.watch(currentHouseholdProvider).valueOrNull;
  final members = switch (profile) {
    null => null,
    _ when profile.householdId == null => const <String>[],
    _ when profile.householdId == household?.id => household?.members,
    _ => null,
  };
  // Not known yet: a valid request must not go missing.
  if (members == null) return inbox;
  return inbox.whenData(
    (all) => [
      for (final request in all)
        if (members.contains(request.ownerUid)) request,
    ],
  );
});

/// Provider for pending proposal count (for badge)
final pendingSplitCountProvider = Provider<int>((ref) {
  final proposals = ref.watch(pendingSplitProposalsProvider).valueOrNull;
  return proposals?.length ?? 0;
});
