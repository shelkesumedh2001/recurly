import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:table_calendar/table_calendar.dart';

import '../../models/credit_card.dart';
import '../../models/subscription.dart';
import '../../providers/credit_card_providers.dart';
import '../../providers/currency_providers.dart';
import '../../providers/subscription_providers.dart';
import '../../providers/today_provider.dart';
import '../../theme/app_tokens.dart';
import '../../utils/adaptive.dart';
import '../../utils/billing_cycle.dart';
import '../../utils/card_dates.dart';
import '../../utils/spend_history.dart';

/// A calendar widget showing subscription renewals as a heatmap
class RenewalCalendar extends ConsumerStatefulWidget {
  const RenewalCalendar({super.key});

  @override
  ConsumerState<RenewalCalendar> createState() => _RenewalCalendarState();
}

class _RenewalCalendarState extends ConsumerState<RenewalCalendar> {
  DateTime _focusedDay = clock.now();
  DateTime? _selectedDay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = ref.watch(todayProvider);
    final subscriptionsAsync = ref.watch(subscriptionProvider);

    final cards = ref.watch(creditCardsProvider);

    return subscriptionsAsync.when(
      data: (subscriptions) {
        // Build renewal map for the calendar
        final now = clock.now();
        final firstDay = addCalendarDays(now, -365);
        final lastDay = addCalendarDays(now, 365);
        // The first day moves on with the date.
        if (_focusedDay.isBefore(firstDay)) _focusedDay = firstDay;
        final bills = _billsByDay(
          [...subscriptions, ...ref.watch(datedArchivedProvider)],
          firstDay,
          lastDay,
        );
        final renewalMap = _totalsByDay(bills);
        final cardDueMap = _buildCardDueMap(cards, firstDay, lastDay);
        final selectedDayRenewals = _selectedDay != null
            ? bills[DateTime(
                  _selectedDay!.year,
                  _selectedDay!.month,
                  _selectedDay!.day,
                )] ??
                const <Subscription>[]
            : const <Subscription>[];
        final selectedDayCardsDue = _selectedDay != null
            ? cardDueMap[DateTime(
                  _selectedDay!.year,
                  _selectedDay!.month,
                  _selectedDay!.day,
                )] ??
                const <CreditCardInfo>[]
            : const <CreditCardInfo>[];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Calendar
            Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: theme.colorScheme.outline.withValues(alpha: 0.1),
                ),
              ),
              child: TableCalendar(
                // It keeps its page by number, counted from the first day.
                key: ValueKey(today),
                firstDay: firstDay,
                lastDay: lastDay,
                // TableCalendar defaults "today" to its own DateTime.now(),
                // bypassing the injectable clock — pin it or goldens rot.
                currentDay: now,
                focusedDay: _focusedDay,
                // Swiping up and down is for the page: here it would shrink
                // the month to a week.
                availableGestures: AvailableGestures.horizontalSwipe,
                selectedDayPredicate: (day) => isSameDay(_selectedDay, day),
                onDaySelected: (selectedDay, focusedDay) {
                  setState(() {
                    _selectedDay = selectedDay;
                    _focusedDay = focusedDay;
                  });
                },
                onPageChanged: (focusedDay) {
                  _focusedDay = focusedDay;
                },
                calendarStyle: CalendarStyle(
                  // Today styling
                  todayDecoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
                    shape: BoxShape.circle,
                  ),
                  todayTextStyle: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.bold,
                  ),
                  // Selected day styling
                  selectedDecoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary,
                    shape: BoxShape.circle,
                  ),
                  selectedTextStyle: TextStyle(
                    color: theme.colorScheme.surface,
                    fontWeight: FontWeight.bold,
                  ),
                  // Default day styling
                  defaultTextStyle: TextStyle(
                    color: theme.colorScheme.onSurface,
                  ),
                  weekendTextStyle: TextStyle(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                  outsideTextStyle: TextStyle(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
                  ),
                  // Markers
                  markersMaxCount: 1,
                  markerDecoration: BoxDecoration(
                    color: AppTokens.of(context).danger,
                    shape: BoxShape.circle,
                  ),
                ),
                headerStyle: HeaderStyle(
                  formatButtonVisible: false,
                  titleCentered: true,
                  titleTextStyle: theme.textTheme.titleMedium!.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                  leftChevronIcon: Icon(
                    Icons.chevron_left,
                    color: theme.colorScheme.onSurface,
                  ),
                  rightChevronIcon: Icon(
                    Icons.chevron_right,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                daysOfWeekHeight: 16 * textScaleOf(context),
                daysOfWeekStyle: DaysOfWeekStyle(
                  weekdayStyle: theme.textTheme.labelSmall!.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    fontWeight: FontWeight.w600,
                  ),
                  weekendStyle: theme.textTheme.labelSmall!.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                calendarBuilders: CalendarBuilders(
                  // Custom day builder with heatmap
                  defaultBuilder: (context, day, focusedDay) {
                    return _buildDayCell(context, day, renewalMap, cardDueMap, false, false);
                  },
                  todayBuilder: (context, day, focusedDay) {
                    return _buildDayCell(context, day, renewalMap, cardDueMap, true, false);
                  },
                  selectedBuilder: (context, day, focusedDay) {
                    return _buildDayCell(context, day, renewalMap, cardDueMap, false, true);
                  },
                  outsideBuilder: (context, day, focusedDay) {
                    return _buildDayCell(context, day, renewalMap, cardDueMap, false, false, isOutside: true);
                  },
                ),
              ),
            ),

            // Selected day: card payments due + renewals
            if (_selectedDay != null && selectedDayCardsDue.isNotEmpty) ...[
              const SizedBox(height: 20),
              ...selectedDayCardsDue
                  .map((card) => _buildCardDueTile(context, card)),
            ],
            if (_selectedDay != null && selectedDayRenewals.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(
                'Renewals on ${DateFormat.yMMMd().format(_selectedDay!)}',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              for (final sub in selectedDayRenewals)
                _buildRenewalTile(context, sub, _selectedDay!),
            ] else if (_selectedDay != null &&
                selectedDayCardsDue.isEmpty) ...[
              const SizedBox(height: 20),
              Center(
                child: Text(
                  'No renewals on ${DateFormat.yMMMd().format(_selectedDay!)}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ],

            // Legend
            const SizedBox(height: 20),
            _buildLegend(context),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => const Center(child: Text('Error loading calendar')),
    );
  }

  Widget _buildDayCell(
    BuildContext context,
    DateTime day,
    Map<DateTime, double> renewalMap,
    Map<DateTime, List<CreditCardInfo>> cardDueMap,
    bool isToday,
    bool isSelected, {
    bool isOutside = false,
  }) {
    final theme = Theme.of(context);
    final heatmapColors = AppTokens.of(context).heatmapColors;
    final normalizedDay = DateTime(day.year, day.month, day.day);
    final amount = renewalMap[normalizedDay] ?? 0;
    final hasCardDue = cardDueMap.containsKey(normalizedDay);

    // Determine heatmap intensity (0-4 based on amount)
    int intensity = 0;
    if (amount > 0) {
      if (amount < 10) {
        intensity = 1;
      } else if (amount < 25) {
        intensity = 2;
      } else if (amount < 50) {
        intensity = 3;
      } else {
        intensity = 4;
      }
    }

    final bgColor = isSelected
        ? Theme.of(context).colorScheme.primary
        : isToday
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.3)
            : intensity > 0
                ? heatmapColors[intensity]
                : Colors.transparent;

    final textColor = isSelected
        ? theme.colorScheme.onPrimary
        : intensity > 0 && !isToday
            ? readableOn(heatmapColors[intensity])
            : isOutside
                ? theme.colorScheme.onSurface.withValues(alpha: 0.3)
                : theme.colorScheme.onSurface;

    return Container(
      margin: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: isToday && !isSelected
            ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
            : null,
      ),
      child: Stack(
        children: [
          // Center expands to fill the cell, so the heatmap decoration
          // keeps its full size (a shrink-wrapping Stack collapses it).
          Center(
            child: Text(
              '${day.day}',
              style: TextStyle(
                color: textColor,
                fontWeight: isToday || isSelected || intensity > 0
                    ? FontWeight.bold
                    : FontWeight.normal,
                fontSize: 14,
              ),
            ),
          ),
          // Card payment-due marker
          if (hasCardDue)
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: isSelected
                        ? theme.colorScheme.surface
                        : theme.colorScheme.tertiary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCardDueTile(BuildContext context, CreditCardInfo card) {
    final theme = Theme.of(context);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.tertiary.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.credit_card, color: theme.colorScheme.tertiary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${card.name} payment due',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.tertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRenewalTile(
    BuildContext context,
    Subscription sub,
    DateTime day,
  ) {
    final theme = Theme.of(context);
    final charge = priceOn(sub, DateTime(day.year, day.month, day.day));

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.outline.withValues(alpha: 0.1),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppTokens.of(context).danger.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: sub.logoUrl != null
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.asset(
                      sub.logoUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Center(
                        child: Text(
                          sub.name[0].toUpperCase(),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: AppTokens.of(context).danger,
                          ),
                        ),
                      ),
                    ),
                  )
                : Center(
                    child: Text(
                      sub.name[0].toUpperCase(),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppTokens.of(context).danger,
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sub.name,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  sub.billingCycle.displayName,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
          Text(
            ref
                .read(currencyServiceProvider)
                .formatAmount(charge.price, charge.currency),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
              color: AppTokens.of(context).danger,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLegend(BuildContext context) {
    final theme = Theme.of(context);
    final heatmapColors = AppTokens.of(context).heatmapColors;

    final label = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
    );

    return Center(
      child: Wrap(
        spacing: 16,
        runSpacing: 4,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Less', style: label),
              const SizedBox(width: 8),
              for (final (index, color) in heatmapColors.take(5).indexed)
                Container(
                  width: 16,
                  height: 16,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(4),
                    border: index == 0
                        ? Border.all(
                            color: theme.colorScheme.outline
                                .withValues(alpha: 0.2),
                          )
                        : null,
                  ),
                ),
              const SizedBox(width: 8),
              Text('More', style: label),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: theme.colorScheme.tertiary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text('Card due', style: label),
            ],
          ),
        ],
      ),
    );
  }

  /// The subs billing on each day from [firstDay] through [lastDay], past
  /// bills included.
  Map<DateTime, List<Subscription>> _billsByDay(
    List<Subscription> subscriptions,
    DateTime firstDay,
    DateTime lastDay,
  ) {
    final bills = <DateTime, List<Subscription>>{};
    for (final sub in subscriptions) {
      for (final date in billedDates(sub, firstDay, lastDay)) {
        (bills[date] ??= []).add(sub);
      }
    }
    return bills;
  }

  /// What each day costs. Amounts are converted to the display currency so
  /// the heatmap intensity thresholds mean one thing: raw mixed-currency sums
  /// made a ₹649 sub look like a $649 spike.
  Map<DateTime, double> _totalsByDay(Map<DateTime, List<Subscription>> bills) {
    final displayCurrency = ref.watch(displayCurrencyProvider);
    final rates = ref.watch(exchangeRatesProvider).value;
    final currencyService = ref.read(currencyServiceProvider);

    return bills.map((date, subs) {
      var total = 0.0;
      for (final sub in subs) {
        final charge = priceOn(sub, date);
        total += currencyService.convert(
          amount: charge.price,
          from: charge.currency,
          to: displayCurrency,
          rates: rates,
        );
      }
      return MapEntry(date, total);
    });
  }

  /// Map each card's payment-due dates to the cards due that day, from the
  /// month the card was added. Days past a short month's end clamp to its
  /// last day, matching the card's own due-date math.
  Map<DateTime, List<CreditCardInfo>> _buildCardDueMap(
    List<CreditCardInfo> cards,
    DateTime firstDay,
    DateTime lastDay,
  ) {
    final map = <DateTime, List<CreditCardInfo>>{};
    for (final card in cards) {
      final added = DateTime(card.createdAt.year, card.createdAt.month);
      final from = added.isAfter(firstDay) ? added : firstDay;
      // occurrencesInRange starts after the day it is given.
      for (final due
          in occurrencesInRange(card.dueDay, addCalendarDays(from, -1), lastDay)) {
        (map[due] ??= []).add(card);
      }
    }
    return map;
  }
}
