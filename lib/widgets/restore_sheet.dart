import 'package:flutter/material.dart';

import 'app_toast.dart';
import 'common/app_bottom_sheet.dart';

/// What can be done with an archived or deleted subscription: the same as by
/// swiping it, for everyone who doesn't know that or can't.
///
/// Another device may have restored it while this is open. Then [isStillThere]
/// is false, and nothing is done to it.
void showRestoreSheet(
  BuildContext context, {
  required String name,
  required String caption,
  required IconData restoreIcon,
  required String restoreLabel,
  required bool Function() isStillThere,
  required VoidCallback onRestore,
  required Future<bool> Function(BuildContext context) confirmDelete,
  required VoidCallback onDelete,
}) {
  void run(VoidCallback action) => isStillThere()
      ? action()
      : showAppToast('$name was changed on another device');

  showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              name,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              caption,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 24),
            // Below each other: side by side the labels are too long for a
            // phone.
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(sheetContext);
                run(onRestore);
              },
              icon: Icon(restoreIcon, size: 18),
              label: Text(restoreLabel),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                if (!await confirmDelete(sheetContext)) return;
                if (sheetContext.mounted) Navigator.pop(sheetContext);
                run(onDelete);
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
                side: BorderSide(
                  color: theme.colorScheme.error.withValues(alpha: 0.5),
                ),
              ),
              icon: const Icon(Icons.delete_forever, size: 18),
              label: const Text('Delete Forever'),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.pop(sheetContext),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    },
  );
}
