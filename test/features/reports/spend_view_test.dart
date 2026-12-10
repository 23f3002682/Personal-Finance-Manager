import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/ledger_calculator.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/spend_view.dart';
import 'package:flutter_test/flutter_test.dart';

final _month = YearMonth(2024, 3);
final _period = ReportPeriod.month(_month);

/// The card's rules, written out independently of `spendSign`.
int _expected(
  LedgerView view,
  TransactionKind kind,
  AccountType type,
  EntryDirection direction,
) {
  final isCard = type == AccountType.creditCard;
  final purchases = view == LedgerView.purchases;
  if (kind == TransactionKind.expense) {
    if (purchases) return 1;
    return isCard ? 0 : 1;
  }
  if (kind == TransactionKind.cardPayment) {
    if (purchases || isCard) return 0;
    return direction == EntryDirection.debit ? 1 : 0;
  }
  if (kind == TransactionKind.refund) {
    if (purchases) return -1;
    return isCard ? 0 : -1;
  }
  if (kind == TransactionKind.reimbursement) {
    if (purchases || isCard) return 0;
    return -1;
  }
  return 0;
}

LedgerFact _fact({
  String accountId = 'bank',
  AccountType type = AccountType.bank,
  required TransactionKind kind,
  EntryDirection direction = EntryDirection.debit,
  String? categoryId,
  required int paise,
}) => LedgerFact(
  accountId: accountId,
  accountType: type,
  kind: kind,
  direction: direction,
  categoryId: categoryId,
  month: _month,
  amount: Money(paise),
  count: 1,
);

void main() {
  test('spendSign matches the rules for every kind × type × '
      'direction × view', () {
    var checked = 0;
    for (final view in LedgerView.values) {
      for (final kind in TransactionKind.values) {
        for (final type in AccountType.values) {
          for (final direction in EntryDirection.values) {
            expect(
              spendSign(view, kind, type, direction),
              _expected(view, kind, type, direction),
              reason:
                  '${view.name} ${kind.name} ${type.name} ${direction.name}',
            );
            checked++;
          }
        }
      }
    }
    expect(checked, 2 * 9 * 5 * 2);
  });

  test('spot checks of the spend rules', () {
    const cash = LedgerView.cashOutlay;
    const buys = LedgerView.purchases;
    const debit = EntryDirection.debit;
    const credit = EntryDirection.credit;
    const card = AccountType.creditCard;
    const loan = AccountType.loan;
    expect(spendSign(cash, TransactionKind.expense, card, debit), 0);
    expect(spendSign(buys, TransactionKind.expense, card, debit), 1);
    expect(spendSign(cash, TransactionKind.expense, loan, debit), 1);
    expect(spendSign(cash, TransactionKind.cardPayment, card, credit), 0);
    expect(
      spendSign(cash, TransactionKind.cardPayment, AccountType.bank, debit),
      1,
    );
    expect(
      spendSign(buys, TransactionKind.cardPayment, AccountType.bank, debit),
      0,
    );
    expect(
      spendSign(cash, TransactionKind.reimbursement, AccountType.cash, credit),
      -1,
    );
    expect(
      spendSign(buys, TransactionKind.reimbursement, AccountType.cash, credit),
      0,
    );
    expect(spendSign(cash, TransactionKind.refund, card, credit), 0);
    expect(spendSign(buys, TransactionKind.refund, card, credit), -1);
    for (final kind in [
      TransactionKind.income,
      TransactionKind.transfer,
      TransactionKind.adjustment,
      TransactionKind.investment,
      TransactionKind.unclassified,
    ]) {
      for (final view in LedgerView.values) {
        expect(spendSign(view, kind, AccountType.bank, debit), 0);
        expect(spendSign(view, kind, AccountType.bank, credit), 0);
      }
    }
  });

  group('spendByCategory and spendTotal', () {
    test('keeps a zero-sum category key', () {
      final facts = FactSet(
        period: _period,
        facts: [
          _fact(kind: TransactionKind.expense, categoryId: 'food', paise: 100),
          _fact(
            kind: TransactionKind.refund,
            direction: EntryDirection.credit,
            categoryId: 'food',
            paise: 100,
          ),
        ],
      );
      for (final view in LedgerView.values) {
        final byCategory = spendByCategory(facts, view);
        expect(byCategory, {ReportCategory(categoryId: 'food'): Money.zero});
        expect(spendTotal(facts, view), Money.zero);
      }
    });

    test('card payments go to creditCardPayments whatever their category; '
        'null category is uncategorized', () {
      final facts = FactSet(
        period: _period,
        facts: [
          _fact(
            kind: TransactionKind.cardPayment,
            categoryId: 'food',
            paise: 700,
          ),
          _fact(kind: TransactionKind.cardPayment, paise: 300),
          _fact(
            accountId: 'card',
            type: AccountType.creditCard,
            kind: TransactionKind.cardPayment,
            direction: EntryDirection.credit,
            paise: 1000,
          ),
          _fact(kind: TransactionKind.expense, paise: 50),
          _fact(kind: TransactionKind.income, paise: 9999),
        ],
      );
      final cash = spendByCategory(facts, LedgerView.cashOutlay);
      expect(cash, {
        ReportCategory.creditCardPayments: const Money(1000),
        ReportCategory.uncategorized: const Money(50),
      });
      expect(spendTotal(facts, LedgerView.cashOutlay), const Money(1050));
      final buys = spendByCategory(facts, LedgerView.purchases);
      expect(buys, {ReportCategory.uncategorized: const Money(50)});
      expect(spendTotal(facts, LedgerView.purchases), const Money(50));
      expect(
        () => cash[ReportCategory.uncategorized] = Money.zero,
        throwsUnsupportedError,
      );
    });

    test('an empty fact set has no spend', () {
      final facts = FactSet(period: _period, facts: const []);
      for (final view in LedgerView.values) {
        expect(spendByCategory(facts, view), isEmpty);
        expect(spendTotal(facts, view), Money.zero);
      }
    });
  });
}
