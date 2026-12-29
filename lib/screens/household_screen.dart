import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/auth_providers.dart';
import '../providers/household_providers.dart';
import '../providers/preferences_providers.dart';
import '../services/account_ledger.dart';
import '../services/sync_service.dart';
import '../utils/adaptive.dart';
import '../utils/error_text.dart';
import '../widgets/household_sharing_dialog.dart';
import '../widgets/invite_code_card.dart';
import 'join_household_screen.dart';

class HouseholdScreen extends ConsumerStatefulWidget {
  const HouseholdScreen({super.key});

  @override
  ConsumerState<HouseholdScreen> createState() => _HouseholdScreenState();
}

class _HouseholdScreenState extends ConsumerState<HouseholdScreen> {
  bool _isLoading = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final householdAsync = ref.watch(currentHouseholdProvider);
    final isCreator = ref.watch(isHouseholdCreatorProvider);
    final isPro = ref.watch(isProFromProfileProvider);

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: const Text('Household'),
        backgroundColor: theme.colorScheme.surface,
        elevation: 0,
      ),
      body: ReadableWidth(
        child: householdAsync.when(
          data: (household) {
            if (household == null) {
              return _buildNoHousehold(context, isPro);
            }
            return _buildHouseholdView(context, household, isCreator);
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Error: $e')),
        ),
      ),
    );
  }

  Widget _buildNoHousehold(BuildContext context, bool isPro) {
    final theme = Theme.of(context);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.people_outline,
                size: 64,
                color: theme.colorScheme.primary.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 32),
            Text(
              'No Household Yet',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Create a household to share subscriptions with your partner or '
              'housemates (up to 6 people), '
              'or join one with an invite code.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                height: 1.5,
              ),
            ),
            const SizedBox(height: 40),

            // Create household (Pro only)
            FilledButton.icon(
              onPressed: _isLoading
                  ? null
                  : isPro
                      ? () => _showCreateDialog(context)
                      : () {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Pro subscription required to create a household'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        },
              icon: const Icon(Icons.add),
              label: Text(isPro ? 'Create household' : 'Create (Pro Required)'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Join household
            OutlinedButton.icon(
              onPressed: _isLoading
                  ? null
                  : () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const JoinHouseholdScreen(),
                        ),
                      );
                    },
              icon: const Icon(Icons.link),
              label: const Text('Join with Code'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHouseholdView(
    BuildContext context,
    dynamic household,
    bool isCreator,
  ) {
    final theme = Theme.of(context);

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        // Household info card
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            children: [
              Icon(
                Icons.home_rounded,
                size: 48,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      household.name,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (isCreator) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      tooltip: 'Rename household',
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          _renameHousehold(context, household.id, household.name),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${household.members.length} ${household.members.length == 1 ? 'member' : 'members'}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        // Members
        Text(
          'Members',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        ...household.members.map<Widget>((String memberId) {
          final isMe =
              memberId == ref.read(currentFirebaseUserProvider)?.uid;
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.15),
                  child: Icon(
                    Icons.person,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    isMe ? 'You' : ref.watch(memberNameProvider)(memberId),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                // Your own label for the other person — only in a pair.
                if (!isMe && household.members.length == 2)
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    tooltip: 'Rename',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _renamePartner(context),
                  ),
                if (memberId == household.createdBy)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4,),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Creator',
                      style: TextStyle(
                        fontSize: 11,
                        color: theme.colorScheme.onPrimaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          );
        }),

        const SizedBox(height: 8),

        // What the others see of my subs
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.visibility_outlined),
          title: const Text('What your household sees'),
          subtitle: Text(
            ref.watch(preferencesProvider).householdShareAll
                ? 'All your subscriptions'
                : 'Only the ones you split',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: _isLoading ? null : _changeSharing,
        ),

        const SizedBox(height: 24),

        // Invite code (creator only)
        if (isCreator) ...[
          Text(
            'Invite Code',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          InviteCodeCard(
            code: household.inviteCode,
            expiry: household.inviteExpiry,
            onRefresh: () => _refreshInviteCode(context),
          ),
          const SizedBox(height: 32),
        ],

        // Actions
        if (isCreator)
          OutlinedButton.icon(
            onPressed: _isLoading ? null : () => _confirmDisband(context),
            icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
            label: Text(
              'Disband Household',
              style: TextStyle(color: theme.colorScheme.error),
            ),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              side: BorderSide(color: theme.colorScheme.error.withValues(alpha: 0.5)),
            ),
          )
        else
          OutlinedButton.icon(
            onPressed: _isLoading ? null : () => _confirmLeave(context),
            icon: const Icon(Icons.exit_to_app),
            label: const Text('Leave Household'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
      ],
    );
  }

  void _showCreateDialog(BuildContext context) {
    final nameController = TextEditingController();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Create household'),
        content: SingleChildScrollView(
          child: TextField(
            controller: nameController,
            decoration: InputDecoration(
              labelText: 'Household Name',
              hintText: 'e.g., Our Home',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            textCapitalization: TextCapitalization.words,
            autofocus: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final name = nameController.text.trim();
              if (name.isEmpty) return;
              Navigator.pop(context);
              final shareAll = await askHouseholdSharing(
                this.context,
                current: ref.read(preferencesProvider).householdShareAll,
              );
              if (shareAll == null) return;
              await _createHousehold(name, shareAll: shareAll);
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  Future<void> _createHousehold(String name, {required bool shareAll}) async {
    setState(() => _isLoading = true);
    try {
      final user = ref.read(currentFirebaseUserProvider);
      if (user == null) return;
      final households = ref.read(householdServiceProvider);
      // First: offline, every subscription below would wait for its timeout.
      await households.ensureOnline(user.uid);
      await applyHouseholdSharing(ref, shareAll: shareAll);
      final household = await households.createHousehold(user.uid, name);

      // Start listening for partner subscriptions immediately
      await SyncService().initializeHouseholdSync(user.uid, household.id);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Household created'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(errorText(e)),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Rename the household (creator only). Change syncs to the other member
  /// through the household stream.
  Future<void> _renameHousehold(
    BuildContext context,
    String householdId,
    String currentName,
  ) async {
    final controller = TextEditingController(text: currentName);
    final newName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rename household'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            labelText: 'Household name',
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    final trimmed = newName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == currentName) return;

    try {
      final user = ref.read(currentFirebaseUserProvider);
      if (user == null) return;
      await ref
          .read(householdServiceProvider)
          .renameHousehold(user.uid, householdId, trimmed);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorText(e))),
        );
      }
    }
  }

  Future<void> _changeSharing() async {
    final shareAll = await askHouseholdSharing(
      context,
      current: ref.read(preferencesProvider).householdShareAll,
    );
    if (shareAll == null || !mounted) return;
    setState(() => _isLoading = true);
    try {
      await applyHouseholdSharing(ref, shareAll: shareAll);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Set this user's local label for the other member ("Wife", "Alex", …).
  Future<void> _renamePartner(BuildContext context) async {
    final current = ref.read(partnerLabelProvider);
    final controller = TextEditingController(text: current);
    final label = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rename member'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            labelText: 'What you call them',
            hintText: 'e.g. Wife, Alex, Roommate',
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (label == null) return;
    final me = ref.read(currentFirebaseUserProvider)?.uid;
    final other = ref.read(householdMembersProvider).where((m) => m != me);
    if (other.length == 1) {
      await AccountLedger().setNamedMember(other.single);
      ref.invalidate(memberNameProvider);
    }
    await ref.read(preferencesProvider.notifier).setPartnerLabel(label);
  }

  Future<void> _refreshInviteCode(BuildContext context) async {
    try {
      final user = ref.read(currentFirebaseUserProvider);
      if (user == null) return;
      await ref.read(householdServiceProvider).refreshInviteCode(user.uid);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Invite code refreshed'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorText(e))),
        );
      }
    }
  }

  void _confirmDisband(BuildContext context) {
    final theme = Theme.of(context);
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Disband household?'),
        content: const Text(
          'This will remove all members and delete the household. '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              setState(() => _isLoading = true);
              try {
                final user = ref.read(currentFirebaseUserProvider);
                if (user != null) {
                  await ref
                      .read(householdServiceProvider)
                      .disbandHousehold(user.uid);
                  SyncService().disposeHouseholdSync();
                  // Clear local Hive splitWith data
                  await _clearLocalSplitData();
                }
              } catch (e) {
                // Screen context, not the popped dialog's.
                if (mounted) {
                  ScaffoldMessenger.of(this.context).showSnackBar(
                    SnackBar(content: Text(errorText(e))),
                  );
                }
              } finally {
                if (mounted) setState(() => _isLoading = false);
              }
            },
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
            ),
            child: const Text('Disband'),
          ),
        ],
      ),
    );
  }

  /// Drop my split copies and clear splitWith on my subs (archived ones
  /// too), then reload the list — the old version wrote Hive but never
  /// refreshed the provider, so stale splits stayed on screen and in the
  /// totals until a restart.
  Future<void> _clearLocalSplitData() async {
    final uid = ref.read(currentFirebaseUserProvider)?.uid;
    if (uid == null) return;
    await SyncService().syncSplits(uid, members: const {});
  }

  void _confirmLeave(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Leave household?'),
        content: const Text('You can rejoin later with a new invite code.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              setState(() => _isLoading = true);
              try {
                final user = ref.read(currentFirebaseUserProvider);
                if (user != null) {
                  await ref
                      .read(householdServiceProvider)
                      .leaveHousehold(user.uid);
                  SyncService().disposeHouseholdSync();
                  // Clear local Hive splitWith data
                  await _clearLocalSplitData();
                }
              } catch (e) {
                // Screen context, not the popped dialog's.
                if (mounted) {
                  ScaffoldMessenger.of(this.context).showSnackBar(
                    SnackBar(content: Text(errorText(e))),
                  );
                }
              } finally {
                if (mounted) setState(() => _isLoading = false);
              }
            },
            child: const Text('Leave'),
          ),
        ],
      ),
    );
  }
}
