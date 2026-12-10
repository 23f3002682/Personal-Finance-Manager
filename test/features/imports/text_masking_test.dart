import 'package:expense_manager/features/imports/domain/text_masking.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('masks digits but keeps punctuation and letters by default', () {
    expect(maskText('1,23,456.78 DR'), '9,99,999.99 DR');
    expect(
      maskText('UPI/DR/500000000001/GROCERY'),
      'UPI/DR/999999999999/GROCERY',
    );
    expect(maskText('02/04/2025'), '99/99/9999');
  });

  test('can also mask letters while preserving case', () {
    expect(maskText('Rahul Kumar 9876', letters: true), 'Xxxxx Xxxxx 9999');
  });

  test('can leave digits alone', () {
    expect(maskText('ABC 123', digits: false, letters: true), 'XXX 123');
  });

  test('never changes length', () {
    const s = 'Txn Date 01-Apr-2025 ₹1,000.00';
    expect(maskText(s, letters: true).length, s.length);
  });
}
