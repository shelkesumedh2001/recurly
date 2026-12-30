import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_icon_providers.dart';
import '../services/app_icon_service.dart';
import '../theme/app_tokens.dart';
import 'app_toast.dart';
import 'common/app_bottom_sheet.dart';

Future<void> showAppIconPicker(BuildContext context) => showAppSheet<void>(
      context,
      title: 'App icon',
      builder: (_) => const AppIconPicker(),
    );

class AppIconPicker extends ConsumerWidget {
  const AppIconPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = ref.watch(appIconProvider).value;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      child: Column(
        children: [
          Row(
            children: [
              for (final icon in AppIcon.values)
                Expanded(
                  child: _IconOption(
                    icon: icon,
                    selected: icon == current,
                    onTap: () => _select(context, ref, icon, current),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'The new icon can take a few seconds to appear, and the app may '
            'close. If it leaves your home screen, add it again from your '
            'app list.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _select(
    BuildContext context,
    WidgetRef ref,
    AppIcon icon,
    AppIcon? current,
  ) async {
    if (icon != current) {
      try {
        await ref.read(appIconServiceProvider).select(icon);
      } catch (_) {
        showAppToast("Couldn't change the icon. Try again.");
        return;
      }
      if (!context.mounted) return;
      ref.invalidate(appIconProvider);
    }
    Navigator.of(context).pop();
  }
}

class _IconOption extends StatelessWidget {
  const _IconOption({
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final AppIcon icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.xl),
                  border: Border.all(
                    width: 2,
                    color: selected
                        ? theme.colorScheme.primary
                        : Colors.transparent,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  child: Image.asset(
                    icon.asset,
                    width: 80,
                    height: 80,
                    excludeFromSemantics: true,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                icon.label,
                style: TextStyle(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? theme.colorScheme.primary : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
