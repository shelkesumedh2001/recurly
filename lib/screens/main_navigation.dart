import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/navigation_providers.dart';
import '../services/notification_service.dart';
import '../utils/adaptive.dart';
import '../utils/unsaved_input.dart';
import 'analytics_screen.dart';
import 'credit_cards_screen.dart';
import 'home_screen.dart';
import 'settings_screen.dart';

/// Main navigation scaffold with bottom navigation bar
/// Inspired by modern expense tracking apps with warm, clean design
class MainNavigation extends ConsumerStatefulWidget {
  const MainNavigation({super.key});

  @override
  ConsumerState<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends ConsumerState<MainNavigation> {
  int _selectedIndex = 0;

  // Navigation screens
  // Keeps the pages as they are when the phone is turned or unfolded and the
  // frame around them changes: an open search, a chosen tab, what is typed.
  final _pagesKey = GlobalKey();

  static const List<Widget> _screens = [
    HomeScreen(),
    AnalyticsScreen(),
    SettingsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    // Route notification taps: card reminders open the Cards screen, sub
    // reminders land on Home. Post-frame pass handles a payload that
    // arrived before this listener existed (cold start).
    NotificationService().tappedPayload.addListener(_handleNotificationTap);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _handleNotificationTap());
  }

  void _handleNotificationTap() {
    final payload = NotificationService().tappedPayload.value;
    if (payload == null || !mounted) return;
    NotificationService().tappedPayload.value = null; // consume

    if (payload.startsWith('card:')) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const CreditCardsScreen()),
      );
    } else {
      // Subscription reminder: Home lists subs by upcoming renewal. Pages open
      // over the tabs are closed, but not a sheet, which may hold input, or a
      // page that does.
      Navigator.of(context).popUntil(
        (route) =>
            route.isFirst || route is! PageRoute || UnsavedInput.isOn(route),
      );
      _onItemTapped(0);
    }
  }

  @override
  void dispose() {
    NotificationService()
        .tappedPayload
        .removeListener(_handleNotificationTap);
    super.dispose();
  }

  void _onItemTapped(int index) {
    if (_selectedIndex != index) {
      setState(() {
        _selectedIndex = index;
      });
      // Let tab content react to becoming visible (entrance animations).
      ref.read(selectedTabProvider.notifier).state = index;
    }
  }

  static const _destinations = [
    (
      icon: Icons.home_outlined,
      selected: Icons.home_rounded,
      label: 'Home',
    ),
    (
      icon: Icons.pie_chart_outline_rounded,
      selected: Icons.pie_chart_rounded,
      label: 'Analytics',
    ),
    (
      icon: Icons.settings_outlined,
      selected: Icons.settings_rounded,
      label: 'Settings',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final divider = theme.colorScheme.outline.withValues(alpha: 0.1);

    // IndexedStack keeps every tab alive: switching is instant and
    // scroll position / search state survive the round trip.
    final body = IndexedStack(
      key: _pagesKey,
      index: _selectedIndex,
      children: _screens,
    );

    // Wide windows (unfolded foldables, landscape, tablets): a side rail,
    // so the bottom bar doesn't stretch across the screen and the content
    // keeps its full height. Styled by the theme's navigationRailTheme.
    if (windowClassOf(context) != WindowClass.compact) {
      return Scaffold(
        backgroundColor: theme.colorScheme.surface,
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: _selectedIndex,
              onDestinationSelected: _onItemTapped,
              labelType: NavigationRailLabelType.all,
              groupAlignment: -0.85,
              // Little is left of it above the keyboard of a turned phone.
              scrollable: true,
              destinations: [
                for (final d in _destinations)
                  NavigationRailDestination(
                    icon: Icon(d.icon),
                    selectedIcon: Icon(d.selected),
                    label: Text(d.label),
                  ),
              ],
            ),
            VerticalDivider(width: 1, thickness: 1, color: divider),
            // The rail already keeps clear of a camera on the left.
            Expanded(
              child: Builder(
                // The context inside the Scaffold: it has made room for the
                // keyboard, which the pages would do again otherwise.
                builder: (context) => MediaQuery.removePadding(
                  context: context,
                  removeLeft: true,
                  child: body,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: body,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: divider, width: 1),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: _onItemTapped,
          backgroundColor: theme.colorScheme.surface,
          elevation: 0,
          height: 70,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          // Icon/label colors come from the theme's navigationBarTheme so
          // every preset styles the bar consistently.
          destinations: [
            for (final d in _destinations)
              NavigationDestination(
                icon: Icon(d.icon),
                selectedIcon: Icon(d.selected),
                label: d.label,
              ),
          ],
        ),
      ),
    );
  }
}
