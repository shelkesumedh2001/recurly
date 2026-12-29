import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/subscription.dart';
import '../../providers/analytics_providers.dart';
import '../../providers/currency_providers.dart';
import '../../theme/app_tokens.dart';
import '../../utils/price_change.dart';

class PriceChangesSection extends ConsumerStatefulWidget {
  const PriceChangesSection({super.key});

  @override
  ConsumerState<PriceChangesSection> createState() => _PriceChangesSectionState();
}

class _PriceChangesSectionState extends ConsumerState<PriceChangesSection>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );
    _animationController.forward();
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subsWithChanges = ref.watch(subscriptionsWithPriceChangesProvider);
    final totalImpact = ref.watch(totalPriceChangeImpactProvider);
    final currencyService = ref.watch(currencyServiceProvider);
    final displayCurrency = ref.watch(displayCurrencyProvider);

    if (subsWithChanges.isEmpty) return const SizedBox.shrink();

    final ratesUnavailable = totalImpact == null;
    final isIncrease = !ratesUnavailable && totalImpact > 0;
    final bannerColor = ratesUnavailable
        ? theme.colorScheme.outline
        : (isIncrease ? AppTokens.of(context).danger : AppTokens.of(context).success);
    final impactLabel = ratesUnavailable
        ? '—/mo impact (rates unavailable)'
        : '${isIncrease ? '+' : '-'}${currencyService.formatAmount(totalImpact.abs(), displayCurrency)}/mo impact';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Summary banner
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: bannerColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: bannerColor.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            children: [
              Icon(
                ratesUnavailable
                    ? Icons.sync_problem_rounded
                    : (isIncrease
                        ? Icons.trending_up_rounded
                        : Icons.trending_down_rounded),
                color: bannerColor,
                size: 28,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${subsWithChanges.length} subscription${subsWithChanges.length == 1 ? '' : 's'} had price changes',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      impactLabel,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: bannerColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Price change cards
        ...subsWithChanges.asMap().entries.map((entry) {
          final index = entry.key;
          final sub = entry.value;
          return _buildAnimatedCard(
            index: index,
            child: _PriceChangeCard(subscription: sub),
          );
        }),
      ],
    );
  }

  Widget _buildAnimatedCard({required int index, required Widget child}) {
    final delay = (index * 0.12).clamp(0.0, 0.6);
    return AnimatedBuilder(
      animation: _animationController,
      builder: (context, _) {
        final progress = ((_animationController.value - delay) / (1.0 - delay)).clamp(0.0, 1.0);
        final curved = Curves.easeOutCubic.transform(progress);
        return Transform.translate(
          offset: Offset(0, 16 * (1 - curved)),
          child: Opacity(
            opacity: curved,
            child: child,
          ),
        );
      },
    );
  }
}

class _PriceChangeCard extends ConsumerWidget {
  const _PriceChangeCard({required this.subscription});

  final Subscription subscription;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final lastChange = subscription.lastPriceChange!;
    final oldPrice = (lastChange['price'] as num).toDouble();
    final changeDate = DateTime.parse(lastChange['date'] as String);
    final currencyService = ref.watch(currencyServiceProvider);
    // Null when the old price can't be compared yet (no exchange rate).
    final change = lastPriceChangeOf(
      subscription,
      currencyService: currencyService,
      rates: ref.watch(exchangeRatesProvider).value,
    );
    final percent = change?.percent;
    final isIncrease = change != null && change.amount > 0;
    final sign = isIncrease ? '+' : '';

    final color = change == null
        ? theme.colorScheme.onSurfaceVariant
        : isIncrease
            ? AppTokens.of(context).danger
            : AppTokens.of(context).success;

    final oldText = currencyService.formatAmount(
      oldPrice,
      lastChange['currency'] as String? ?? subscription.currency,
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: theme.colorScheme.outline.withValues(alpha: 0.08),
        ),
      ),
      child: Row(
        children: [
          // Logo or initial
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Center(
              child: Icon(
                isIncrease ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                color: color,
                size: 20,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  subscription.name,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  '$oldText → ${subscription.formatAmount(priceSinceLastChange(subscription))}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
                Text(
                  DateFormat('MMM d, yyyy').format(changeDate),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                change == null
                    ? '—'
                    : '$sign${subscription.formatAmount(change.amount)}',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
              if (percent != null)
                Text(
                  '$sign${percent.toStringAsFixed(1)}%',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
