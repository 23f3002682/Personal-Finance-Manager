import 'package:expense_manager/app/ledger_forms.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every account type has a readable label, never the enum name', () {
    expect(
      {for (final t in AccountType.values) t: accountTypeLabel(t)},
      {
        AccountType.bank: 'Bank',
        AccountType.cash: 'Cash',
        AccountType.wallet: 'Wallet',
        AccountType.creditCard: 'Credit card',
        AccountType.loan: 'Loan',
      },
    );
  });
}
