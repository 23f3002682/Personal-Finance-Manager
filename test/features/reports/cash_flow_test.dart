import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/cash_flow.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

final _jan = YearMonth(2024, 1);
final _period = ReportPeriod.month(_jan);
const _max = 9223372036854775807;

EntryDirection _direction(int signed) =>
    signed < 0 ? EntryDirection.debit : EntryDirection.credit;

/// A fact of [signed] paise: positive = credit, negative = debit.
LedgerFact _fact(
  TransactionKind kind,
  int signed, {
  String account = 'a-bank',
  AccountType type = AccountType.bank,
}) => LedgerFact(
  accountId: account,
  accountType: type,
  kind: kind,
  direction: _direction(signed),
  month: _jan,
  amount: Money(signed.abs()),
  count: 1,
);

/// A transfer leg of [signed] paise: positive = credit, negative = debit.
CashTransferLeg _leg(
  AccountType counterpart,
  int signed, {
  bool outside = false,
  AccountType type = AccountType.bank,
  YearMonth? month,
  String account = 'a-bank',
  int count = 1,
}) => CashTransferLeg(
  accountId: account,
  accountType: type,
  direction: _direction(signed),
  counterpartType: counterpart,
  counterpartOutside: outside,
  month: month ?? _jan,
  amount: Money(signed.abs()),
  count: count,
);

PeriodBalance _balance(
  AccountType type, {
  int opening = 0,
  int closing = 0,
  int configured = 0,
  LocalDate? openingDate,
}) => PeriodBalance(
  accountId: 'a-${type.name}',
  accountType: type,
  openingDate: openingDate ?? LocalDate(2020, 1, 1),
  configuredOpening: Money(configured),
  opening: Money(opening),
  closing: Money(closing),
);

CashFlow _build({
  List<LedgerFact> facts = const [],
  List<CashTransferLeg> legs = const [],
  List<PeriodBalance> balances = const [],
  ReportPeriod? period,
  ReportFlags? flags,
}) => buildCashFlow(
  facts: FactSet(period: period ?? _period, facts: facts),
  transferLegs: legs,
  balances: balances,
  flags: flags ?? ReportFlags.none,
);

/// Every raw line of [flow], by name, in paise.
Map<String, int> _lines(CashFlow flow) => {
  'income': flow.income.paise,
  'expenses': flow.expenses.paise,
  'refunds': flow.refunds.paise,
  'reimbursements': flow.reimbursements.paise,
  'cardSettlements': flow.cardSettlements.paise,
  'investing': flow.investing.paise,
  'financing': flow.financing.paise,
  'transfersInTransit': flow.transfersInTransit.paise,
  'adjustments': flow.adjustments.paise,
  'unclassified': flow.unclassified.paise,
  'openingAdded': flow.openingAdded.paise,
};

/// All lines zero except [line] (none when null) = [paise].
Map<String, int> _only(String? line, int paise) => {
  for (final name in _lines(_build()).keys) name: name == line ? paise : 0,
};

final _isOverflow = throwsA(
  isA<ReportException>().having(
    (e) => e.code,
    'code',
    ReportErrorCode.overflow,
  ),
);

void main() {
  test('isCashAccount covers every account type', () {
    final expected = {
      AccountType.bank: true,
      AccountType.cash: true,
      AccountType.wallet: true,
      AccountType.creditCard: false,
      AccountType.loan: false,
    };
    expect(expected.keys, unorderedEquals(AccountType.values));
    for (final type in AccountType.values) {
      expect(isCashAccount(type), expected[type], reason: type.name);
    }
  });

  test('empty input: every line and total is zero; flags pass through', () {
    final flow = _build();
    expect(_lines(flow), _only(null, 0));
    for (final total in [
      flow.operating,
      flow.other,
      flow.opening,
      flow.closing,
      flow.change,
      flow.explained,
      flow.unexplained,
    ]) {
      expect(total, Money.zero);
    }
    expect(flow.period, _period);
    expect(flow.flags, ReportFlags.none);
    final flags = ReportFlags(unclassifiedCount: 2, inTransit: true);
    expect(_build(flags: flags).flags, flags, reason: 'flags pass through');
  });

  test('each kind on a cash account lands in exactly one line', () {
    final expected = <TransactionKind, String?>{
      TransactionKind.income: 'income',
      TransactionKind.expense: 'expenses',
      TransactionKind.refund: 'refunds',
      TransactionKind.reimbursement: 'reimbursements',
      TransactionKind.cardPayment: 'cardSettlements',
      TransactionKind.investment: 'investing',
      TransactionKind.adjustment: 'adjustments',
      TransactionKind.unclassified: 'unclassified',
      TransactionKind.transfer: null,
    };
    expect(expected.keys, unorderedEquals(TransactionKind.values));
    for (final type in [
      AccountType.bank,
      AccountType.cash,
      AccountType.wallet,
    ]) {
      for (final kind in TransactionKind.values) {
        for (final signed in [70, -70]) {
          expect(
            _lines(_build(facts: [_fact(kind, signed, type: type)])),
            _only(expected[kind], signed),
            reason: '${type.name} ${kind.name} $signed',
          );
        }
      }
    }
  });

  test('operating and other add their lines', () {
    final flow = _build(
      facts: [
        _fact(TransactionKind.income, 1000),
        _fact(TransactionKind.expense, -200),
        _fact(TransactionKind.refund, 30),
        _fact(TransactionKind.reimbursement, 4),
        _fact(TransactionKind.cardPayment, -500),
        _fact(TransactionKind.adjustment, 7),
        _fact(TransactionKind.unclassified, -9),
      ],
      legs: [_leg(AccountType.creditCard, -60)],
      balances: [
        _balance(
          AccountType.wallet,
          configured: 50,
          closing: 50,
          openingDate: LocalDate(2024, 1, 2),
        ),
      ],
    );
    expect(flow.cardSettlements, const Money(-560));
    expect(flow.operating, const Money(1000 - 200 + 30 + 4 - 560));
    expect(flow.openingAdded, const Money(50));
    expect(flow.other, const Money(7 - 9 + 50));
  });

  test('facts on card and loan accounts change nothing', () {
    for (final type in [AccountType.creditCard, AccountType.loan]) {
      for (final kind in TransactionKind.values) {
        final flow = _build(facts: [_fact(kind, 100, type: type)]);
        expect(_lines(flow), _only(null, 0), reason: '${type.name} $kind');
        expect(flow.explained, Money.zero);
      }
    }
  });

  test('transfer facts are ignored (legs come from transferLegs)', () {
    final flow = _build(
      facts: [_fact(TransactionKind.transfer, -500)],
      legs: [_leg(AccountType.loan, -500)],
    );
    expect(_lines(flow), _only('financing', -500));
  });

  test('each counterpart type and outside flag picks one line', () {
    final cases = <(AccountType, bool, String?)>[
      (AccountType.bank, false, null),
      (AccountType.bank, true, 'transfersInTransit'),
      (AccountType.cash, false, null),
      (AccountType.cash, true, 'transfersInTransit'),
      (AccountType.wallet, false, null),
      (AccountType.wallet, true, 'transfersInTransit'),
      (AccountType.loan, false, 'financing'),
      (AccountType.loan, true, 'financing'),
      (AccountType.creditCard, false, 'cardSettlements'),
      (AccountType.creditCard, true, 'cardSettlements'),
    ];
    expect(cases.map((c) => c.$1).toSet(), unorderedEquals(AccountType.values));
    for (final (counterpart, outside, line) in cases) {
      for (final signed in [40, -40]) {
        expect(
          _lines(_build(legs: [_leg(counterpart, signed, outside: outside)])),
          _only(line, signed),
          reason: '${counterpart.name} outside=$outside $signed',
        );
      }
    }
  });

  test('a cash-to-cash pair inside the period cancels and is hidden', () {
    final flow = _build(
      legs: [
        _leg(AccountType.cash, -300),
        _leg(AccountType.bank, 300, type: AccountType.cash, account: 'a-cash'),
      ],
      balances: [
        _balance(AccountType.bank, opening: 1000, closing: 700),
        _balance(AccountType.cash, closing: 300),
      ],
    );
    expect(_lines(flow), _only(null, 0));
    expect(flow.change, Money.zero);
    expect(flow.unexplained, Money.zero);
  });

  test('opening, closing and openingAdded use cash accounts only', () {
    final flow = _build(
      facts: [_fact(TransactionKind.income, 250)],
      balances: [
        _balance(AccountType.bank, opening: 1000, closing: 1250),
        _balance(AccountType.creditCard, opening: -9, closing: -99),
        _balance(
          AccountType.loan,
          configured: -5000,
          closing: -5000,
          openingDate: LocalDate(2024, 1, 15),
        ),
        _balance(
          AccountType.wallet,
          configured: 40,
          closing: 40,
          openingDate: LocalDate(2024, 1, 31),
        ),
        // Opened on `from`: already in the opening, not "added".
        _balance(
          AccountType.cash,
          configured: 5,
          opening: 5,
          closing: 5,
          openingDate: LocalDate(2024, 1, 1),
        ),
      ],
    );
    expect(flow.opening, const Money(1005));
    expect(flow.closing, const Money(1295));
    expect(flow.openingAdded, const Money(40));
    expect(flow.change, const Money(290));
    expect(flow.explained, const Money(290));
    expect(flow.unexplained, Money.zero);
  });

  test('an orphan (balance moved, no leg) is unexplained', () {
    final flow = _build(
      balances: [_balance(AccountType.bank, opening: 1000, closing: 600)],
    );
    expect(flow.change, const Money(-400));
    expect(flow.explained, Money.zero);
    expect(flow.unexplained, const Money(-400));
  });

  test('an unequal cash pair inside the period shows as unexplained', () {
    final flow = _build(
      legs: [
        _leg(AccountType.cash, -300),
        _leg(AccountType.bank, 299, type: AccountType.cash, account: 'a-cash'),
      ],
      balances: [
        _balance(AccountType.bank, opening: 1000, closing: 700),
        _balance(AccountType.cash, closing: 299),
      ],
    );
    expect(flow.unexplained, const Money(-1));
  });

  test('a leg month outside the period is an ArgumentError', () {
    for (final month in [YearMonth(2024, 2), YearMonth(2023, 12)]) {
      expect(
        () => _build(legs: [_leg(AccountType.loan, -1, month: month)]),
        throwsArgumentError,
      );
    }
  });

  test('a leg in any month of a multi-month period is accepted', () {
    final flow = _build(
      period: ReportPeriod.custom(
        LocalDate(2024, 1, 31),
        LocalDate(2024, 3, 1),
      ),
      legs: [
        _leg(AccountType.loan, -100, month: YearMonth(2024, 1)),
        _leg(AccountType.loan, -100, month: YearMonth(2024, 3)),
      ],
    );
    expect(flow.financing, const Money(-200));
  });

  test('CashTransferLeg validates its fields', () {
    for (final type in [AccountType.creditCard, AccountType.loan]) {
      expect(() => _leg(AccountType.bank, 1, type: type), throwsArgumentError);
    }
    expect(() => _leg(AccountType.bank, 0), throwsArgumentError);
    expect(() => _leg(AccountType.bank, 1, account: ' '), throwsArgumentError);
    expect(() => _leg(AccountType.bank, 1, count: 0), throwsArgumentError);
    expect(_leg(AccountType.cash, -100).signedAmount, const Money(-100));
    expect(_leg(AccountType.cash, 100).signedAmount, const Money(100));
  });

  group('overflow', () {
    test('a line that overflows', () {
      expect(
        () => _build(
          facts: [
            _fact(TransactionKind.income, _max, account: 'a'),
            _fact(TransactionKind.income, 1, account: 'b'),
          ],
        ),
        _isOverflow,
      );
    });

    test('a total that overflows', () {
      expect(
        () => _build(
          facts: [
            _fact(TransactionKind.income, _max),
            _fact(TransactionKind.adjustment, 1),
          ],
        ),
        _isOverflow,
      );
    });

    test('transfer legs that overflow', () {
      expect(
        () => _build(
          legs: [_leg(AccountType.loan, -_max), _leg(AccountType.loan, -2)],
        ),
        _isOverflow,
      );
    });

    test('the most negative opening still gives an exact unexplained', () {
      final flow = _build(
        balances: [
          _balance(AccountType.bank, opening: -_max - 1, closing: -_max),
        ],
      );
      expect(flow.change, const Money(1));
      expect(flow.unexplained, const Money(1));
    });
  });
}
