import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/widgets/theme/color_picker_sheet.dart';

void main() {
  testWidgets('a screen reader names the accent colours and the chosen one',
      (WidgetTester tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ColorPickerSheet(onColorSelected: (_) {})),
      ),
    );
    Matcher dot(String name, {required bool chosen}) => matchesSemantics(
          label: name,
          isButton: true,
          hasSelectedState: true,
          isSelected: chosen,
          hasTapAction: true,
        );

    expect(
      tester.getSemantics(find.bySemanticsLabel('Teal')),
      dot('Teal', chosen: false),
    );
    await tester.tap(find.bySemanticsLabel('Teal'));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Teal')),
      dot('Teal', chosen: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Coral')),
      dot('Coral', chosen: false),
    );
    semantics.dispose();
  });

  testWidgets('Apply can be reached on a low screen',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(640, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Color? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ColorPickerSheet(onColorSelected: (color) => chosen = color),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Teal'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Apply'));
    await tester.tap(find.text('Apply'));
    expect(chosen, isNotNull);
  });
}
