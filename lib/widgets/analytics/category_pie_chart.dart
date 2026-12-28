import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/custom_category.dart';
import '../../providers/analytics_providers.dart';
import '../../providers/currency_providers.dart';
import '../../providers/navigation_providers.dart';
import '../../theme/app_tokens.dart';
import '../../utils/stagger.dart';
import 'category_detail_sheet.dart';

class CategoryPieChart extends ConsumerStatefulWidget {
  const CategoryPieChart({super.key});

  @override
  ConsumerState<CategoryPieChart> createState() => _CategoryPieChartState();
}

class _CategoryPieChartState extends ConsumerState<CategoryPieChart>
    with SingleTickerProviderStateMixin {
  int _touchedIndex = -1;
  late AnimationController _animationController;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 2000),
      vsync: this,
    );
    _animation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeOutExpo,
    );
    // Post-frame (not Future.delayed) so no timer outlives the widget in
    // tests; skip the sweep entirely under OS reduced-motion.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _playEntrance();
    });
    // The chart lives in an IndexedStack tab, so it is built (and its
    // ticker silently completes) before the user ever sees it — replay
    // the fill sweep each time the Analytics tab becomes visible.
    ref.listenManual(selectedTabProvider, (previous, next) {
      if (next == analyticsTabIndex && previous != analyticsTabIndex) {
        _playEntrance();
      }
    });
  }

  void _playEntrance() {
    if (MediaQuery.of(context).disableAnimations) {
      _animationController.value = 1;
    } else {
      _animationController.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final categorySpend = ref.watch(categorySpendProvider);
    final currencyService = ref.watch(currencyServiceProvider);
    final displayCurrency = ref.watch(displayCurrencyProvider);

    final total = categorySpend.values.fold<double>(0, (sum, val) => sum + val);
    // Free trials alone have categories but nothing to divide.
    if (total <= 0) {
      return Center(
        child: Text(
          categorySpend.isEmpty
              ? 'No data available'
              : 'Nothing to pay yet, only free trials',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
      );
    }

    // A free trial among paid subs has no slice.
    final sortedEntries = categorySpend.entries
        .where((entry) => entry.value > 0)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Column(
          children: [
            // Pie Chart with tap support
            Center(
              child: SizedBox(
                width: 260,
                height: 260,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    PieChart(
                      PieChartData(
                        pieTouchData: PieTouchData(
                          touchCallback: (FlTouchEvent event, pieTouchResponse) {
                            setState(() {
                              if (!event.isInterestedForInteractions ||
                                  pieTouchResponse == null ||
                                  pieTouchResponse.touchedSection == null) {
                                _touchedIndex = -1;
                                return;
                              }
                              _touchedIndex = pieTouchResponse
                                  .touchedSection!.touchedSectionIndex;
                            });

                            // Handle tap to show detail sheet
                            if (event is FlTapUpEvent &&
                                pieTouchResponse != null &&
                                pieTouchResponse.touchedSection != null) {
                              final tappedIndex = pieTouchResponse
                                  .touchedSection!.touchedSectionIndex;
                              if (tappedIndex >= 0 && tappedIndex < sortedEntries.length) {
                                final entry = sortedEntries[tappedIndex];
                                showCategoryDetailSheet(
                                  context,
                                  category: entry.key,
                                  categoryIndex: entry.key.colorIndex,
                                  totalAmount: entry.value,
                                );
                              }
                            }
                          },
                        ),
                        borderData: FlBorderData(show: false),
                        sectionsSpace: 2,
                        centerSpaceRadius: 82,
                        startDegreeOffset: -90,
                        sections: _showingSections(
                          theme,
                          sortedEntries,
                          total,
                          _animation.value,
                        ),
                      ),
                    ),
                    // Center total
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          currencyService.formatAmount(total, displayCurrency),
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '/month',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            // Tap hint
            Opacity(
              opacity: _animation.value,
              child: Text(
                'Tap a segment to see details',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
                ),
              ),
            ),
            const SizedBox(height: 16),
            // Legend with animation
            Opacity(
              opacity: _animation.value,
              child: Wrap(
                spacing: 16,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: sortedEntries.asMap().entries.map((mapEntry) {
                  final index = mapEntry.key;
                  final data = mapEntry.value;
                  final percentage = (data.value / total * 100).toStringAsFixed(1);
                  final color = _getCategoryColorByIndex(data.key.colorIndex);
                  final isTouched = index == _touchedIndex;

                  return GestureDetector(
                    onTap: () {
                      showCategoryDetailSheet(
                        context,
                        category: data.key,
                        categoryIndex: data.key.colorIndex,
                        totalAmount: data.value,
                      );
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: EdgeInsets.symmetric(
                        horizontal: isTouched ? 12 : 8,
                        vertical: isTouched ? 8 : 6,
                      ),
                      decoration: BoxDecoration(
                        color: isTouched
                            ? color.withValues(alpha: 0.15)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            data.key.name,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: isTouched ? FontWeight.w700 : FontWeight.w500,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$percentage%',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w500,
                              color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        );
      },
    );
  }

  List<PieChartSectionData> _showingSections(
    ThemeData theme,
    List<MapEntry<UnifiedCategory, double>> sortedEntries,
    double total,
    double animationValue,
  ) {
    return List.generate(sortedEntries.length, (i) {
      final isTouched = i == _touchedIndex;
      final radius = isTouched ? 34.0 : 26.0;
      final entry = sortedEntries[i];

      // Staggered animation; every slice settles at its true value.
      final easedValue = staggeredProgress(
        animationValue,
        i,
        sortedEntries.length,
        stagger: 0.08,
      );
      final animatedValue = entry.value * easedValue;

      return PieChartSectionData(
        value: animatedValue,
        title: '',
        radius: radius,
        gradient: LinearGradient(
          colors: _getCategoryGradientByIndex(entry.key.colorIndex),
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderSide: BorderSide.none,
      );
    });
  }

  Color _getCategoryColorByIndex(int index) {
    return AppTokens.of(context).chartColor(index);
  }

  List<Color> _getCategoryGradientByIndex(int index) {
    return AppTokens.of(context).chartGradient(index);
  }
}
