import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balance_change.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/income_expenditure.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

const _max = 9223372036854775807;

final _jan = YearMonth(2024, 1);
final _period = ReportPeriod.month(_jan);

LedgerFact _fact(
  String account,
  TransactionKind kind,
  EntryDirection direction,
  int paise, {
  AccountType type = AccountType.bank,
  String? category,
}) => LedgerFact(
  accountId: account,
  accountType: type,
  kind: kind,
  direction: direction,
  categoryId: category,
  month: _jan,
  amount: Money(paise),
  count: 1,
);

PeriodBalance _balance(
  String account,
  int opening,
  int closing, {
  AccountType type = AccountType.bank,
  LocalDate? openingDate,
  int configured = 0,
}) => PeriodBalance(
  accountId: account,
  accountType: type,
  openingDate: openingDate ?? LocalDate(2023, 1, 1),
  configuredOpening: Money(configured),
  opening: Money(opening),
  closing: Money(closing),
);

BalanceChange _build(
  List<LedgerFact> facts,
  List<PeriodBalance> balances, {
  List<LedgerFact> transit = const [],
  ReportFlags? flags,
  ReportPeriod? period,
}) {
  final factSet = FactSet(period: period ?? _period, facts: facts);
  return buildBalanceChange(
    incomeExpenditure: buildIncomeExpenditure(
      factSet,
      flags ?? ReportFlags.none,
    ),
    facts: factSet,
    transit: FactSet(period: period ?? _period, facts: transit),
    balances: balances,
  );
}

const _debit = EntryDirection.debit;
const _credit = EntryDirection.credit;

void main() {
  test('empty facts and zero balances: everything zero', () {
    final result = _build(const [], const []);
    expect(result.period, _period);
    expect(result.opening, Money.zero);
    expect(result.closing, Money.zero);
    expect(result.saved, Money.zero);
    expect(result.adjustments, Money.zero);
    expect(result.unclassified, Money.zero);
    expect(result.inTransit, Money.zero);
    expect(result.netInvested, Money.zero);
    expect(result.openingAdded, Money.zero);
    expect(result.change, Money.zero);
    expect(result.explained, Money.zero);
    expect(result.unexplained, Money.zero);
  });

  test('every line explains the change exactly', () {
    final result = _build(
      [
        _fact('bank', TransactionKind.income, _credit, 50000),
        _fact(
          'card',
          TransactionKind.expense,
          _debit,
          3000,
          type: AccountType.creditCard,
          category: 'food',
        ),
        _fact('bank', TransactionKind.reimbursement, _credit, 800),
        _fact('bank', TransactionKind.adjustment, _credit, 30),
        _fact('bank', TransactionKind.adjustment, _debit, 5),
        _fact(
          'cash',
          TransactionKind.unclassified,
          _debit,
          70,
          type: AccountType.cash,
        ),
        _fact('bank', TransactionKind.investment, _debit, 10000),
        _fact('bank', TransactionKind.investment, _credit, 4000),
        // A transfer bank → cash whose credit leg lands next month.
        _fact('bank', TransactionKind.transfer, _debit, 2000),
        // A card payment paid and received inside the month.
        _fact('bank', TransactionKind.cardPayment, _debit, 1500),
        _fact(
          'card',
          TransactionKind.cardPayment,
          _credit,
          1500,
          type: AccountType.creditCard,
        ),
      ],
      [
        // 100000 + 50000 + 800 + 25 − 6000 − 2000 − 1500
        _balance('bank', 100000, 141325),
        _balance('card', 0, -1500, type: AccountType.creditCard),
        _balance('cash', 0, -70, type: AccountType.cash),
        // Opened inside the period after `from`: its opening is added.
        _balance(
          'wallet',
          0,
          900,
          type: AccountType.wallet,
          openingDate: LocalDate(2024, 1, 20),
          configured: 900,
        ),
        // Opened on `from`: already in `opening`, not added.
        _balance(
          'bank2',
          400,
          400,
          openingDate: _jan.firstDay,
          configured: 400,
        ),
      ],
      transit: [_fact('bank', TransactionKind.transfer, _debit, 2000)],
    );
    expect(result.opening, const Money(100400));
    expect(result.closing, const Money(141055));
    expect(result.saved, const Money(47800));
    expect(result.adjustments, const Money(25));
    expect(result.unclassified, const Money(-70));
    expect(result.inTransit, const Money(-2000));
    expect(result.netInvested, const Money(6000));
    expect(result.openingAdded, const Money(900));
    expect(result.change, const Money(40655));
    expect(result.explained, const Money(40655));
    expect(result.unexplained, Money.zero);
  });

  test('net invested is negative when more came out than went in', () {
    final result = _build(
      [
        _fact('bank', TransactionKind.investment, _debit, 100),
        _fact('bank', TransactionKind.investment, _credit, 350),
      ],
      [_balance('bank', 1000, 1250)],
    );
    expect(result.netInvested, const Money(-250));
    expect(result.explained, const Money(250));
    expect(result.unexplained, Money.zero);
  });

  test('saved and flags come from the Income & Expenditure statement', () {
    final flags = ReportFlags(unclassifiedCount: 3, inTransit: true);
    final result = _build(
      [
        _fact('bank', TransactionKind.income, _credit, 900),
        _fact('bank', TransactionKind.reimbursement, _credit, 100),
      ],
      [_balance('bank', 0, 1000)],
      flags: flags,
    );
    expect(result.saved, const Money(1000));
    expect(identical(result.flags, flags), isTrue);
    expect(result.unexplained, Money.zero);
  });

  test('a movement leg missing from transit is returned as unexplained', () {
    // The pair's credit is outside the period and the balances reflect the
    // debit, but the transit input is empty (an orphan leg).
    final result = _build(
      [_fact('bank', TransactionKind.transfer, _debit, 4000)],
      [_balance('bank', 10000, 6000)],
    );
    expect(result.inTransit, Money.zero);
    expect(result.change, const Money(-4000));
    expect(result.explained, Money.zero);
    expect(result.unexplained, const Money(-4000));
  });

  group('mismatched periods throw ArgumentError', () {
    final other = ReportPeriod.month(YearMonth(2024, 2));
    final facts = FactSet(period: _period, facts: const []);
    final otherFacts = FactSet(period: other, facts: const []);
    final statement = buildIncomeExpenditure(facts, ReportFlags.none);

    test('transit', () {
      expect(
        () => buildBalanceChange(
          incomeExpenditure: statement,
          facts: facts,
          transit: otherFacts,
          balances: const [],
        ),
        throwsArgumentError,
      );
    });

    test('income and expenditure', () {
      expect(
        () => buildBalanceChange(
          incomeExpenditure: buildIncomeExpenditure(
            otherFacts,
            ReportFlags.none,
          ),
          facts: facts,
          transit: facts,
          balances: const [],
        ),
        throwsArgumentError,
      );
    });

    test('facts', () {
      expect(
        () => buildBalanceChange(
          incomeExpenditure: statement,
          facts: otherFacts,
          transit: facts,
          balances: const [],
        ),
        throwsArgumentError,
      );
    });

    test('same months, different kind of period', () {
      final custom = ReportPeriod.custom(_jan.firstDay, _jan.lastDay);
      expect(
        () => buildBalanceChange(
          incomeExpenditure: statement,
          facts: facts,
          transit: FactSet(period: custom, facts: const []),
          balances: const [],
        ),
        throwsArgumentError,
      );
    });
  });

  group('overflow is ReportException(overflow)', () {
    final overflow = throwsA(
      isA<ReportException>().having(
        (e) => e.code,
        'code',
        ReportErrorCode.overflow,
      ),
    );

    test('balances past 2^63 − 1', () {
      expect(
        () =>
            _build(const [], [_balance('a', _max, _max), _balance('b', 1, 1)]),
        overflow,
      );
    });

    test('net invested past 2^63 − 1', () {
      expect(
        () => _build([
          _fact('a', TransactionKind.investment, _debit, _max),
          _fact('b', TransactionKind.investment, _debit, 1),
        ], const []),
        overflow,
      );
    });

    test('change past 2^63 − 1', () {
      final result = _build(const [], [_balance('a', -1, _max)]);
      expect(() => result.change, overflow);
    });

    test('unexplained stays exact when explained alone would overflow', () {
      final result = _build(
        [
          _fact('a', TransactionKind.income, _credit, _max),
          _fact('a', TransactionKind.adjustment, _credit, 1),
        ],
        [_balance('a', -1, _max)],
      );
      expect(() => result.explained, overflow);
      expect(result.unexplained, Money.zero);
    });
  });
}
