import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';

import '../models/subscription.dart';
import '../services/currency_service.dart';
import '../utils/money.dart';
import '../utils/split_copies.dart';
import '../utils/widget_schedule.dart';
import 'custom_category_service.dart';
import 'database_service.dart';
import 'preferences_service.dart';
import 'theme_service.dart';

/// Service for managing home screen widgets
class HomeWidgetService {
  factory HomeWidgetService() => _instance;
  HomeWidgetService._();
  static final HomeWidgetService _instance = HomeWidgetService._();

  /// Android widgets, by full class name: the package of a side-by-side test
  /// build differs from the package of its classes.
  static const List<String> _androidProviders = [
    'com.sumedh.recurly.SubscriptionWidgetProvider',
    'com.sumedh.recurly.HourglassWidgetProvider',
    'com.sumedh.recurly.MonthWidgetProvider',
  ];

  // iOS widget kind (for future iOS support)
  static const String _iOSWidgetKind = 'SubscriptionWidget';

  /// JSON from [buildWidgetSchedule].
  static const String scheduleKey = 'schedule';

  /// Initialize the home widget service
  Future<void> initialize() async {
    try {
      // Set the app group ID (required for iOS)
      await HomeWidget.setAppGroupId('group.com.recurly.subscriptions');
      debugPrint('HomeWidgetService initialized');
    } catch (e) {
      debugPrint('Failed to initialize HomeWidgetService: $e');
    }
  }

  /// Give the widgets fresh data and colours, and redraw them.
  Future<void> updateWidgetData({String? displayCurrency}) async {
    try {
      final currency =
          displayCurrency ?? PreferencesService().getPreferences().displayCurrency;
      final currencyService = CurrencyService();
      final rates = currencyService.getCachedRates();

      String? uid;
      try {
        uid = FirebaseAuth.instance.currentUser?.uid;
      } catch (_) {
        uid = null; // Firebase not initialized (tests): nothing is split
      }

      final themeService = ThemeService();
      final theme = themeService.getPreferences();
      WidgetPalette palette(Brightness brightness) => WidgetPalette.of(
            themeService.getEffectivePreset(theme, brightness),
            customAccent:
                themeService.parseHexColor(theme.customAccentColorHex),
          );

      final schedule = buildWidgetSchedule(
        subscriptions: DatabaseService().getAllSubscriptions(),
        now: clock.now(),
        // My share of split subs, like Home and Analytics.
        shareOf: (sub) => myShareFraction(sub, uid),
        currency: currency,
        convert: (amount, from) => currencyService.convertOrKeep(
          amount: amount,
          from: from,
          to: currency,
          rates: rates,
        ),
        format: (amount, from) => from == currency
            ? currencyService.formatAmount(amount, from)
            : formatWithCode(amount, from),
        iconOf: _iconOf,
        light: palette(Brightness.light),
        dark: palette(Brightness.dark),
      );

      await HomeWidget.saveWidgetData(scheduleKey, jsonEncode(schedule));
      await updateWidget();
    } catch (e) {
      debugPrint('Failed to update widget data: $e');
    }
  }

  /// The custom category's emoji, or the built-in category's.
  String _iconOf(Subscription sub) {
    final id = sub.customCategoryId;
    final custom =
        id == null ? null : CustomCategoryService().getCategoryById(id);
    return custom != null && custom.isEmoji ? custom.icon : sub.category.icon;
  }

  /// Redraw every widget from the saved data.
  Future<void> updateWidget() async {
    for (final provider in _androidProviders) {
      try {
        await HomeWidget.updateWidget(
          qualifiedAndroidName: provider,
          iOSName: _iOSWidgetKind,
        );
      } catch (e) {
        debugPrint('Failed to update $provider: $e');
      }
    }
  }

  /// Register callback for widget clicks
  Future<void> registerInteractivityCallback(Function(Uri?) callback) async {
    try {
      HomeWidget.widgetClicked.listen(callback);
    } catch (e) {
      debugPrint('Failed to register widget callback: $e');
    }
  }

  /// Get initial URI if app was launched from widget
  Future<Uri?> getInitialUri() async {
    try {
      return await HomeWidget.initiallyLaunchedFromHomeWidget();
    } catch (e) {
      debugPrint('Failed to get initial URI: $e');
      return null;
    }
  }
}
