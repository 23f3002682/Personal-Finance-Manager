import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balance_sheet.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/facts.dart';
import 'package:expense_manager/features/reports/domain/report_errors.dart';
import 'package:flutter_test/flutter_test.dart';

final _date = LocalDate(2024, 3, 31);
const _maxPaise = 9223372036854775807; // 2^63 - 1

PeriodBalance _balance(
  String id,
  AccountType type,
  int closing, {
  LocalDate? openingDate,
}) => PeriodBalance(
  accountId: id,
  accountType: type,
  openingDate: openingDate ?? LocalDate(2024, 1, 1),
  configuredOpening: Money.zero,
  opening: Money(closing),
  closing: Money(closing),
);

HoldingValue _value(
  int? paise,
  LocalDate? asOf, {
  ValueBasis basis = ValueBasis.nav,
  bool stale = false,
  bool estimate = false,
}) => HoldingValue(
  value: paise == null ? null : Money(paise),
  asOf: asOf,
  basis: basis,
  stale: stale,
  estimate: estimate,
);

final _emptyPortfolio = totalOf(const []);

BalanceSheet _sheet({
  List<PeriodBalance> balances = const [],
  List<({String categoryId, HoldingValue value})> holdings = const [],
  PortfolioValue? portfolio,
  ({int incomplete, int missing}) gaps = (incomplete: 0, missing: 0),
}) => buildBalanceSheet(
  date: _date,
  balances: balances,
  portfolio: portfolio ?? totalOf(holdings),
  holdingValues: [for (final h in holdings) h.value],
  statementGaps: gaps,
);

List<(String, int)> _lines(List<BalanceSheetAccount> accounts) => [
  for (final a in accounts) (a.accountId, a.balance.paise),
];

void main() {
  group('accounts', () {
    final sheet = _sheet(
      balances: [
        _balance('bank-over', AccountType.bank, -100000),
        _balance('card-credit', AccountType.creditCard, 5000),
        _balance('home-loan', AccountType.loan, -2000000),
        _balance('bank-zero', AccountType.bank, 0),
        _balance(
          'wallet-later',
          AccountType.wallet,
          0,
          openingDate: LocalDate(2024, 6, 1),
        ),
        // Archived accounts come through like any other balance row.
        _balance('cash-archived', AccountType.cash, 700),
      ],
    );

    test('a negative balance is a liability, a positive one an asset', () {
      expect(_lines(sheet.assetAccounts), [
        ('cash-archived', 700),
        ('card-credit', 5000),
      ]);
      expect(_lines(sheet.liabilityAccounts), [
        ('bank-over', -100000),
        ('home-loan', -2000000),
      ]);
      expect(sheet.accountAssets, const Money(5700));
      expect(sheet.liabilities, const Money(2100000));
    });

    test('zero-balance and not-yet-open accounts are not listed', () {
      final ids = [
        for (final a in [...sheet.assetAccounts, ...sheet.liabilityAccounts])
          a.accountId,
      ];
      expect(ids, isNot(contains('bank-zero')));
      expect(ids, isNot(contains('wallet-later')));
    });

    test('lists are unmodifiable', () {
      expect(() => sheet.assetAccounts.clear(), throwsUnsupportedError);
      expect(() => sheet.liabilityAccounts.clear(), throwsUnsupportedError);
      expect(() => sheet.investmentsByCategory.clear(), throwsUnsupportedError);
      expect(() => sheet.categoriesWithUnknown.clear(), throwsUnsupportedError);
    });

    test('sorted by account type, then id, whatever the input order', () {
      final sorted = _sheet(
        balances: [
          _balance('z-loan', AccountType.loan, 10),
          _balance('b-card', AccountType.creditCard, 10),
          _balance('a-card', AccountType.creditCard, 10),
          _balance('z-bank', AccountType.bank, 10),
          _balance('c-cash', AccountType.cash, -10),
          _balance('a-loan', AccountType.loan, -10),
          _balance('y-bank', AccountType.bank, -10),
        ],
      );
      expect(sorted.assetAccounts.map((a) => a.accountId), [
        'z-bank',
        'a-card',
        'b-card',
        'z-loan',
      ]);
      expect(sorted.liabilityAccounts.map((a) => a.accountId), [
        'y-bank',
        'c-cash',
        'a-loan',
      ]);
    });

    test('overflow throws ReportException(overflow)', () {
      expect(
        () => _sheet(
          balances: [
            _balance('a', AccountType.bank, _maxPaise),
            _balance('b', AccountType.bank, _maxPaise),
          ],
        ),
        throwsA(
          isA<ReportException>().having(
            (e) => e.code,
            'code',
            ReportErrorCode.overflow,
          ),
        ),
      );
    });

    test('a liability of 2^63 is an overflow, not a RangeError', () {
      expect(
        () =>
            _sheet(balances: [_balance('a', AccountType.loan, -_maxPaise - 1)]),
        throwsA(isA<ReportException>()),
      );
    });

    group('BalanceSheetAccount.owed (EXP-1)', () {
      BalanceSheetAccount account(int paise) => BalanceSheetAccount(
        accountId: 'a',
        accountType: AccountType.loan,
        balance: Money(paise),
      );

      test('a negative balance is owed as a positive amount', () {
        expect(account(-9000).owed, const Money(9000));
        expect(account(-1).owed, const Money(1));
        expect(account(-_maxPaise).owed, const Money(_maxPaise));
        expect(account(-9000).balance, const Money(-9000));
      });

      test('a positive or zero balance owes nothing', () {
        expect(account(9000).owed, Money.zero);
        expect(account(_maxPaise).owed, Money.zero);
        expect(account(0).owed, Money.zero);
      });

      test('the minimum 64-bit balance → ReportException(overflow)', () {
        expect(
          () => account(-_maxPaise - 1).owed,
          throwsA(
            isA<ReportException>().having(
              (e) => e.code,
              'code',
              ReportErrorCode.overflow,
            ),
          ),
        );
      });

      test("the sheet's liability rows sum to its liabilities", () {
        final sheet = _sheet(
          balances: [
            _balance('card', AccountType.creditCard, -4000),
            _balance('loan', AccountType.loan, -5000),
            _balance('bank', AccountType.bank, 7000),
          ],
        );
        expect(
          sheet.liabilityAccounts.map((a) => a.owed).total,
          sheet.liabilities,
        );
        expect(sheet.liabilities, const Money(9000));
      });
    });

    test('negatedSummands sums to −value and never throws', () {
      expect(negatedSummands(const Money(5)), [const Money(-5)]);
      expect(negatedSummands(Money.zero), [Money.zero]);
      expect(negatedSummands(const Money(-7)), [
        const Money(6),
        const Money(1),
      ]);
      final minimum = negatedSummands(const Money(-_maxPaise - 1));
      expect(minimum, [const Money(_maxPaise), const Money(1)]);
    });
  });

  group('investments', () {
    final sheet = _sheet(
      balances: [_balance('bank', AccountType.bank, 1000)],
      holdings: [
        (
          categoryId: 'equity_mf',
          value: _value(300000, LocalDate(2024, 3, 28), stale: true),
        ),
        (
          categoryId: 'loans_given',
          value: _value(
            1000000,
            LocalDate(2024, 1, 1),
            basis: ValueBasis.principal,
          ),
        ),
        (
          categoryId: 'fd',
          value: _value(
            50000,
            LocalDate(2024, 3, 31),
            basis: ValueBasis.accrual,
            estimate: true,
          ),
        ),
        (categoryId: 'gold', value: _value(null, null)),
      ],
    );

    test('known values by category, loans given on its own line', () {
      expect(sheet.investmentsByCategory, {
        'equity_mf': const Money(300000),
        'fd': const Money(50000),
        'gold': Money.zero,
        'loans_given': const Money(1000000),
      });
      expect(sheet.investments, const Money(1350000));
      expect(sheet.totalAssets, const Money(1351000));
    });

    test('an all-unknown category is listed and flagged, never valued', () {
      expect(sheet.categoriesWithUnknown, ['gold']);
      expect(sheet.flags.unknownValues, isTrue);
    });

    test('stale and estimate flags are carried', () {
      expect(sheet.flags.staleValues, isTrue);
      expect(sheet.flags.estimatedValues, isTrue);
      final clean = _sheet(
        holdings: [(categoryId: 'equity_mf', value: _value(1, _date))],
      );
      expect(clean.flags.unknownValues, isFalse);
      expect(clean.flags.staleValues, isFalse);
      expect(clean.flags.estimatedValues, isFalse);
    });

    test('a negative category total stays under assets', () {
      final portfolio = PortfolioValue(
        knownTotal: const Money(-500),
        byCategory: const {'other': Money(-500)},
        categoriesWithUnknown: const [],
        unknownCount: 0,
        hasStale: false,
        hasEstimate: false,
      );
      final negative = _sheet(
        balances: [_balance('bank', AccountType.bank, 1000)],
        portfolio: portfolio,
      );
      expect(negative.investmentsByCategory, {'other': const Money(-500)});
      expect(negative.investments, const Money(-500));
      expect(negative.liabilities, Money.zero);
      expect(negative.liabilityAccounts, isEmpty);
      expect(negative.totalAssets, const Money(500));
      expect(negative.netWorth, const Money(500));
    });
  });

  group('investmentsAsOf', () {
    test('is the earliest as-of date of a known held value', () {
      final sheet = _sheet(
        holdings: [
          (categoryId: 'a', value: _value(10, LocalDate(2024, 3, 20))),
          (categoryId: 'a', value: _value(10, LocalDate(2024, 2, 10))),
          (categoryId: 'b', value: _value(null, null)),
          (categoryId: 'b', value: _value(10, LocalDate(2024, 3, 31))),
          // A notHeld value with an earlier date is ignored.
          (
            categoryId: 'c',
            value: _value(0, LocalDate(2023, 1, 1), basis: ValueBasis.notHeld),
          ),
        ],
      );
      expect(sheet.investmentsAsOf, LocalDate(2024, 2, 10));
    });

    test('is null without any known held value', () {
      expect(_sheet().investmentsAsOf, isNull);
      final sheet = _sheet(
        holdings: [
          (categoryId: 'a', value: _value(null, null)),
          (
            categoryId: 'c',
            value: _value(0, LocalDate(2023, 1, 1), basis: ValueBasis.notHeld),
          ),
        ],
      );
      expect(sheet.investmentsAsOf, isNull);
    });

    test('a known held value without an as-of date does not set it', () {
      final sheet = _sheet(
        holdings: [
          (
            categoryId: 'a',
            value: _value(1000, null, basis: ValueBasis.manual),
          ),
        ],
      );
      expect(sheet.investmentsAsOf, isNull);
    });

    test('an undated known held value is ignored next to a dated one', () {
      final sheet = _sheet(
        holdings: [
          (
            categoryId: 'a',
            value: _value(1000, null, basis: ValueBasis.manual),
          ),
          (categoryId: 'b', value: _value(10, LocalDate(2024, 3, 1))),
        ],
      );
      expect(sheet.investmentsAsOf, LocalDate(2024, 3, 1));
    });
  });

  group('totals and flags', () {
    test('netWorth = totalAssets − liabilities exactly', () {
      final sheet = _sheet(
        balances: [
          _balance('bank', AccountType.bank, 250001),
          _balance('card', AccountType.creditCard, -30000),
          _balance('loan', AccountType.loan, -2000000),
        ],
        holdings: [(categoryId: 'loans_given', value: _value(1000000, _date))],
      );
      expect(sheet.accountAssets, const Money(250001));
      expect(sheet.totalAssets, const Money(1250001));
      expect(sheet.liabilities, const Money(2030000));
      expect(sheet.netWorth, const Money(-779999));
      expect(sheet.date, _date);
    });

    test('statement gaps are copied; never provisional or in transit', () {
      final sheet = _sheet(gaps: (incomplete: 2, missing: 3));
      expect(sheet.flags.incompleteStatementMonths, 2);
      expect(sheet.flags.missingStatementMonths, 3);
      expect(sheet.flags.provisional, isFalse);
      expect(sheet.flags.inTransit, isFalse);
      expect(sheet.flags.unclassifiedCount, 0);
    });

    test('an empty sheet is all zero and clean', () {
      final sheet = buildBalanceSheet(
        date: _date,
        balances: const [],
        portfolio: _emptyPortfolio,
        holdingValues: const [],
        statementGaps: (incomplete: 0, missing: 0),
      );
      expect(sheet.netWorth, Money.zero);
      expect(sheet.totalAssets, Money.zero);
      expect(sheet.investmentsByCategory, isEmpty);
      expect(sheet.flags.isClean, isTrue);
    });
  });
}
