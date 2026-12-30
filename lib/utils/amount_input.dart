import 'package:flutter/services.dart';

/// For fields that take an amount: digits, and up to two decimals after a
/// point.
///
/// A pasted "1,299.99" or "1,27,417" loses its separators. Anything else that
/// isn't an amount is refused as a whole: keeping what it starts with would
/// make "1.299,99" an amount nobody entered.
class AmountInputFormatter extends TextInputFormatter {
  const AmountInputFormatter();

  static final _amount = RegExp(r'^(\d+\.?\d{0,2}|\.\d{1,2})?$');
  static final _grouped = RegExp(r'^\d{1,3}(,\d{2,3})*,\d{3}(\.\d{0,2})?$');
  static final _number = RegExp(r'^(\d+\.?\d*|\.\d+)$');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (_amount.hasMatch(newValue.text)) return newValue;

    var text = newValue.text.trim();
    // The start of ".50", which would become 50 without its point.
    if (text == '.') text = '0.';
    if (_grouped.hasMatch(text)) text = text.replaceAll(',', '');
    if (_amount.hasMatch(text)) {
      return TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }

    // A converted price may have more decimals. It can be edited all the same,
    // as long as it doesn't get even more of them.
    final keepsDecimals = _number.hasMatch(newValue.text) &&
        _decimals(newValue.text) <= _decimals(oldValue.text);
    return keepsDecimals ? newValue : oldValue;
  }

  static int _decimals(String number) => number.contains('.')
      ? number.length - number.indexOf('.') - 1
      : 0;
}
