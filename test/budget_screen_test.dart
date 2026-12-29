import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/models/budget.dart';
import 'package:monthglass/providers/budget_providers.dart';
import 'package:monthglass/providers/category_providers.dart';
import 'package:monthglass/providers/currency_providers.dart';
import 'package:monthglass/screens/budget_settings_screen.dart';

void main() {
  final converted = StateProvider<bool>((ref) => false);

  /// Limits of ₹1000 in total and ₹1000 for the first category; ₹100 = $1.
  Future<ProviderContainer> open(WidgetTester tester) async {
    late String category;
    final container = ProviderContainer(
      overrides: [
        displayCurrencyProvider.overrideWith(_Dollars.new),
        displayBudgetProvider.overrideWith((ref) {
          final done = ref.watch(converted);
          final amount = done ? 10.0 : 1000.0;
          category = ref.read(allCategoriesProvider).first.name;
          return (
            settings: BudgetSettings(
              currency: done ? 'USD' : 'INR',
              overallMonthlyBudget: amount,
              categoryBudgets: {category: amount},
            ),
            converted: done,
          );
        }),
        awaitingRatesProvider.overrideWithValue(false),
        convertedTotalSpendProvider.overrideWithValue(0),
        categorySpendByNameProvider.overrideWithValue(const {}),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1080, 6000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: BudgetSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('the limit follows the exchange rate once it is there',
      (tester) async {
    final container = await open(tester);
    // Neither shown as dollars nor open to editing before that.
    expect(find.textContaining('1000'), findsNothing);
    expect(find.textContaining('1,000'), findsNothing);
    final update = find.widgetWithText(FilledButton, 'Update Budget');
    expect(tester.widget<FilledButton>(update).onPressed, isNull);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).readOnly,
      isTrue,
    );
    container.read(converted.notifier).state = true;
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '10'), findsOneWidget);
    expect(tester.widget<FilledButton>(update).onPressed, isNotNull);
  });

  testWidgets('a category limit opens only once it is converted',
      (tester) async {
    final container = await open(tester);
    final edit = find.widgetWithText(TextButton, 'Edit').first;
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('Exchange rates are needed'), findsOneWidget);

    container.read(converted.notifier).state = true;
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextField, '10'),
      ),
      findsOneWidget,
    );
  });
}

class _Dollars extends DisplayCurrencyNotifier {
  _Dollars(super.ref) {
    state = 'USD';
  }
}
