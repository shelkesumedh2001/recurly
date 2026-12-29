import 'package:flutter_test/flutter_test.dart';
import 'package:monthglass/utils/amount_input.dart';

void main() {
  String after(String before, String now) => const AmountInputFormatter()
      .formatEditUpdate(
        TextEditingValue(text: before),
        TextEditingValue(text: now),
      )
      .text;

  test('takes amounts as they are typed and deleted', () {
    for (final text in ['', '7', '7.', '7.5', '7.50', '.5', '1299.99']) {
      expect(after('1', text), text);
    }
    expect(after('7.50', '7.505'), '7.50');
    expect(after('7', '7,'), '7');
    // Typed one by one, ".50" is not 50.
    expect(after('', '.'), '0.');
    expect(after('.5', '.'), '0.');
    expect(after('7.50', '.50'), '.50');
  });

  test('a pasted amount loses its separators', () {
    expect(after('', '1,299.99'), '1299.99');
    expect(after('', '1,27,417'), '127417');
    expect(after('', '12,345,678.5'), '12345678.5');
    expect(after('', ' 49.90\n'), '49.90');
  });

  test('never keeps just the start of something else', () {
    for (final text in ['1.299,99', '12,99', '1 299', '-5', r'$5', '12.999']) {
      expect(after('', text), '', reason: text);
      expect(after('3', text), '3', reason: text);
    }
  });

  test('a converted price can be edited, but gets no more decimals', () {
    expect(after('41.666667', '41.66666'), '41.66666');
    expect(after('41.666', '41.66'), '41.66');
    expect(after('41.666', '41.6667'), '41.666');
    expect(after('41.666667', '4.666667'), '4.666667');
    expect(after('4.666667', '42.666667'), '42.666667');
    expect(after('4.666667', '.666667'), '.666667');
    expect(after('.666667', '5.666667'), '5.666667');
    expect(after('1299.99', '12.999'), '1299.99');
  });
}
