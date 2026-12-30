import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

DateTime _today() {
  final now = clock.now();
  return DateTime(now.year, now.month, now.day);
}

/// Today, kept up to date by [DayWatcher]. Whatever shows or counts days
/// watches this, or it would still say "due today" after midnight.
final todayProvider = StateProvider<DateTime>((ref) => _today());

/// Moves [todayProvider] on at midnight, and when the app comes back to the
/// front: in the background timers stand still.
class DayWatcher extends ConsumerStatefulWidget {
  const DayWatcher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<DayWatcher> createState() => _DayWatcherState();
}

class _DayWatcherState extends ConsumerState<DayWatcher>
    with WidgetsBindingObserver {
  Timer? _midnight;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wait();
  }

  void _wait() {
    _midnight?.cancel();
    final now = clock.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    // A little later: a timer may be early by the clock.
    _midnight = Timer(
      next.difference(now) + const Duration(seconds: 1),
      _check,
    );
  }

  void _check() {
    if (!mounted) return;
    final today = _today();
    if (today != ref.read(todayProvider)) {
      ref.read(todayProvider.notifier).state = today;
    }
    _wait();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnight?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
