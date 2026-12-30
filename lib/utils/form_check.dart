import 'package:flutter/material.dart';

/// Whether every field of [form] is filled in right. If not, the first one
/// with an error is brought into view: out of sight, it looks as if the
/// button did nothing.
bool checkForm(GlobalKey<FormState> form) {
  final wrong = form.currentState?.validateGranularly().toList();
  if (wrong == null) return false;
  if (wrong.isEmpty) return true;

  double top(FormFieldState<Object?> field) =>
      (field.context.findRenderObject()! as RenderBox)
          .localToGlobal(Offset.zero)
          .dy;
  final first = wrong.reduce((a, b) => top(b) < top(a) ? b : a);
  Scrollable.ensureVisible(
    first.context,
    alignment: 0.1,
    duration: const Duration(milliseconds: 250),
    curve: Curves.easeOut,
  );
  return false;
}
