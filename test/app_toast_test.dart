import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/main.dart' show rootNavigatorKey;
import 'package:monthglass/widgets/app_toast.dart';

void main() {
  testWidgets('a toast shows above an open keyboard', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(navigatorKey: rootNavigatorKey, home: const Scaffold()),
    );
    showAppToast('Please enter a name');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      tester.getBottomLeft(find.text('Please enter a name')).dy,
      lessThan(500),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
