import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../providers/analytics_providers.dart';
import '../../theme/app_tokens.dart';
import '../../utils/adaptive.dart';

class SubscriptionCountChart extends ConsumerStatefulWidget {
  const SubscriptionCountChart({super.key});

  @override
  ConsumerState<SubscriptionCountChart> createState() => _SubscriptionCountChartState();
}

class _SubscriptionCountChartState extends ConsumerState<SubscriptionCountChart>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 1200),
      vsync: this,
    );
    _animation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeOutCubic,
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
    final countData = ref.watch(subscriptionCountOverTimeProvider);

    if (countData.isEmpty) {
      return Center(
        child: Text(
          'No data available',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
      );
    }

    final maxCount = countData.fold<int>(0, (max, item) => item.count > max ? item.count : max);
    // Room above the line, up to the axis' next step: a label for the top on
    // its own would sit right on the one below it.
    final top = maxCount + 2;
    final step = top > 8 ? (top / 4).ceilToDouble() : 1.0;
    final maxY = (top / step).ceil() * step;

    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return AspectRatio(
          aspectRatio: 1.5,
          child: LineChart(
            LineChartData(
              minY: 0,
              maxY: maxY,
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  tooltipBorderRadius: BorderRadius.circular(10),
                  tooltipPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  tooltipMargin: 8,
                  getTooltipColor: (_) => theme.colorScheme.surfaceContainerHighest,
                  tooltipBorder: BorderSide(
                    color: theme.colorScheme.outline.withValues(alpha: 0.2),
                  ),
                  getTooltipItems: (touchedSpots) {
                    return touchedSpots.map((spot) {
                      final data = countData[spot.x.toInt()];
                      final monthName = DateFormat('MMM yyyy').format(
                        DateTime(data.year, data.month),
                      );
                      return LineTooltipItem(
                        '$monthName\n',
                        theme.textTheme.labelMedium!.copyWith(
                          color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                          fontWeight: FontWeight.w600,
                        ),
                        children: [
                          TextSpan(
                            text: '${data.count} subs',
                            style: theme.textTheme.titleSmall!.copyWith(
                              color: theme.colorScheme.onSurface,
                              fontWeight: FontWeight.w700,
                              fontFeatures: kTabularFigures,
                            ),
                          ),
                        ],
                      );
                    }).toList();
                  },
                ),
              ),
              titlesData: FlTitlesData(
                show: true,
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: 1,
                    getTitlesWidget: (double value, TitleMeta meta) {
                      final index = value.toInt();
                      if (index < 0 || index >= countData.length) {
                        return const SizedBox.shrink();
                      }
                      // Not every label, to avoid crowding
                      if (index % (textScaleOf(context) > 1.5 ? 3 : 2) != 0) {
                        return const SizedBox.shrink();
                      }
                      final data = countData[index];
                      return SideTitleWidget(
                        meta: meta,
                        space: 8,
                        child: Text(
                          DateFormat('MMM').format(DateTime(0, data.month)),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      );
                    },
                    reservedSize: 14 + 16 * textScaleOf(context),
                  ),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: step,
                    reservedSize: 16 + 16 * textScaleOf(context),
                    getTitlesWidget: (double value, TitleMeta meta) {
                      if (value != value.roundToDouble()) return const SizedBox.shrink();
                      return SideTitleWidget(
                        meta: meta,
                        child: Text(
                          value.toInt().toString(),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
              ),
              gridData: FlGridData(
                show: true,
                drawVerticalLine: false,
                horizontalInterval: step,
                getDrawingHorizontalLine: (value) {
                  return FlLine(
                    color: theme.colorScheme.outline.withValues(alpha: 0.1),
                    strokeWidth: 1,
                  );
                },
              ),
              borderData: FlBorderData(show: false),
              lineBarsData: [
                LineChartBarData(
                  spots: countData.asMap().entries.map((entry) {
                    return FlSpot(
                      entry.key.toDouble(),
                      entry.value.count.toDouble() * _animation.value,
                    );
                  }).toList(),
                  isCurved: true,
                  curveSmoothness: 0.3,
                  // The curve would dip below 0 before a steep rise.
                  preventCurveOverShooting: true,
                  color: theme.colorScheme.primary,
                  barWidth: 2.5,
                  isStrokeCapRound: true,
                  dotData: const FlDotData(show: false),
                  belowBarData: BarAreaData(
                    show: true,
                    gradient: LinearGradient(
                      colors: [
                        theme.colorScheme.primary.withValues(alpha: 0.22),
                        theme.colorScheme.primary.withValues(alpha: 0),
                      ],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
