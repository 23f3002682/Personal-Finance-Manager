import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:expense_manager/features/reports/domain/spending.dart';
import 'package:expense_manager/features/reports/domain/spending_breakdowns.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = 9223372036854775807;

final _march = ReportPeriod.month(YearMonth(2024, 3));

const _parents = <String, String?>{'food': null, 'travel': null};

final _isOverflow = isA<ReportException>().having(
  (e) => e.code,
  'code',
  ReportErrorCode.overflow,
);

LedgerFact _expense(String? category, String account, AccountType type) =>
    LedgerFact(
      accountId: account,
      accountType: type,
      kind: TransactionKind.expense,
      direction: EntryDirection.debit,
      categoryId: category,
      month: YearMonth(2024, 3),
      amount: const Money(_max),
      count: 1,
    );

SpendingByCategory _byCategory(List<LedgerFact> facts) =>
    buildSpendingByCategory(
      facts: FactSet(period: _march, facts: facts),
      parentOf: _parents,
      flags: ReportFlags.none,
    );

MerchantFact _merchant(String merchant, AccountType type) => MerchantFact(
  merchant: merchant,
  accountType: type,
  kind: TransactionKind.expense,
  direction: EntryDirection.debit,
  amount: const Money(_max),
  count: 1,
);

TagFact _tag(String tagId, AccountType type) => TagFact(
  tagId: tagId,
  accountType: type,
  kind: TransactionKind.expense,
  direction: EntryDirection.debit,
  amount: const Money(_max),
  count: 1,
);

void main() {
  group('sums outside 64 bits throw ReportException(overflow)', () {
    test('buildSpendingByCategory: grand total across two categories', () {
      expect(
        () => _byCategory([
          _expense('food', 'a1', AccountType.bank),
          _expense('travel', 'a1', AccountType.bank),
        ]),
        throwsA(_isOverflow),
      );
    });

    test('buildSpendingByCategory: line total within one category', () {
      expect(
        () => _byCategory([
          _expense('food', 'a1', AccountType.bank),
          _expense('food', 'a2', AccountType.bank),
        ]),
        throwsA(_isOverflow),
      );
    });

    test('buildMerchantSpending: grand total across two merchants', () {
      expect(
        () => buildMerchantSpending(
          period: _march,
          facts: [
            _merchant('A', AccountType.bank),
            _merchant('B', AccountType.bank),
          ],
          flags: ReportFlags.none,
        ),
        throwsA(_isOverflow),
      );
    });

    test('buildMerchantSpending: line total within one merchant', () {
      expect(
        () => buildMerchantSpending(
          period: _march,
          facts: [
            _merchant('A', AccountType.bank),
            _merchant('A', AccountType.creditCard),
          ],
          flags: ReportFlags.none,
        ),
        throwsA(_isOverflow),
      );
    });

    test('buildTagSpending: line total within one tag', () {
      expect(
        () => buildTagSpending(
          period: _march,
          facts: [
            _tag('t1', AccountType.bank),
            _tag('t1', AccountType.creditCard),
          ],
          flags: ReportFlags.none,
        ),
        throwsA(_isOverflow),
      );
    });
  });
}
