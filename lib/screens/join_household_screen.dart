import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/auth_providers.dart';
import '../providers/household_providers.dart';
import '../providers/preferences_providers.dart';
import '../services/sync_service.dart';
import '../utils/adaptive.dart';
import '../utils/error_text.dart';
import '../utils/unsaved_input.dart';
import '../widgets/household_sharing_dialog.dart';

class JoinHouseholdScreen extends ConsumerStatefulWidget {
  const JoinHouseholdScreen({super.key});

  @override
  ConsumerState<JoinHouseholdScreen> createState() =>
      _JoinHouseholdScreenState();
}

class _JoinHouseholdScreenState extends ConsumerState<JoinHouseholdScreen>
    with UnsavedInput {
  final _codeController = TextEditingController();
  bool _isLoading = false;

  @override
  bool get hasUnsavedInput => _codeController.text.isNotEmpty;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: const Text('Join household'),
        backgroundColor: theme.colorScheme.surface,
        elevation: 0,
      ),
      body: ReadableWidth(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 20),
              Text(
                'Enter Invite Code',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Ask the household creator for a 6-character invite code.',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
              const SizedBox(height: 32),

              // Code input
              TextField(
                controller: _codeController,
                textCapitalization: TextCapitalization.characters,
                textAlign: TextAlign.center,
                maxLength: 6,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 8,
                ),
                decoration: InputDecoration(
                  hintText: '------',
                  counterText: '',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                ),
                onChanged: (value) => setState(() {}),
              ),

              const SizedBox(height: 32),

              FilledButton(
                onPressed: _codeController.text.length == 6 && !_isLoading
                    ? _joinHousehold
                    : null,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: _isLoading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text(
                        'Join household',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _joinHousehold() async {
    final user = ref.read(currentFirebaseUserProvider);
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please sign in first'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    // Decide what the household sees BEFORE joining, so private subs are
    // hidden before anyone else can read them.
    final shareAll = await askHouseholdSharing(
      context,
      current: ref.read(preferencesProvider).householdShareAll,
    );
    if (shareAll == null || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final households = ref.read(householdServiceProvider);
      // First: offline, every subscription below would wait for its timeout.
      await households.ensureOnline(user.uid);
      await applyHouseholdSharing(ref, shareAll: shareAll);
      if (!shareAll) await SyncService().confirmOnlySplitsVisible(user.uid);
      final household = await households.joinHousehold(
        user.uid,
        _codeController.text.trim(),
      );

      // Start listening for partner subscriptions immediately
      await SyncService().initializeHouseholdSync(user.uid, household.id);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Joined ${household.name}'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(errorText(e)),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}
