import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/networth/domain/close_record.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balance_sheet.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:flutter_test/flutter_test.dart';

// `CloseTotals.sameFigures` and `CloseRecord` equality (TASK-118); split from
// close_record_test.dart to keep each file under 400 lines.

typedef _Json = Map<String, Object?>;

BalanceSheet _sheet(List<PeriodBalance> balances) => buildBalanceSheet(
  date: LocalDate(2024, 3, 31),
  balances: balances,
  portfolio: totalOf(const []),
  holdingValues: const [],
  statementGaps: (incomplete: 0, missing: 0),
);

PeriodBalance _balance(String id, AccountType type, int closing) =>
    PeriodBalance(
      accountId: id,
      accountType: type,
      openingDate: LocalDate(2024, 1, 1),
      configuredOpening: Money.zero,
      opening: Money(closing),
      closing: Money(closing),
    );

/// A valid v1 object: bank 1000 + cash 500, a 300 loan, 400 + 300 invested.
_Json _valid() => {
  'version': 1,
  'date': '2024-03-31',
  'accountAssets': 1500,
  'liabilities': 300,
  'investments': 700,
  'totalAssets': 2200,
  'netWorth': 1900,
  'assetsByAccountType': {'bank': 1000, 'cash': 500},
  'liabilitiesByAccountType': {'loan': 300},
  'investmentsByCategory': {'equity': 400, 'gold': 300},
  'categoriesWithUnknown': ['debt'],
  'investmentsAsOf': '2024-03-15',
  'flags': {
    'unclassifiedCount': 0,
    'incompleteStatementMonths': 1,
    'missingStatementMonths': 0,
    'unknownValues': true,
    'staleValues': false,
    'estimatedValues': false,
    'inTransit': false,
  },
};

_Json _flagsOf(_Json json) => json['flags']! as _Json;
_Json _mapOf(_Json json, String key) => json[key]! as _Json;

void main() {
  group('sameFigures', () {
    final base = CloseTotals.tryParse(jsonEncode(_valid()))!;
    CloseTotals edited(void Function(_Json json) edit) {
      final json = _valid();
      edit(json);
      return CloseTotals.tryParse(jsonEncode(json))!;
    }

    test('ignores flags, investmentsAsOf and date', () {
      final other = edited((j) {
        j['date'] = '2024-04-30';
        j['investmentsAsOf'] = '2024-03-01';
        j['flags'] = {
          ..._flagsOf(j),
          'unknownValues': false,
          'missingStatementMonths': 3,
        };
      });
      expect(base.sameFigures(other), isTrue);
      expect(base == other, isFalse);
    });

    test('a 1-paisa change in each total is a difference', () {
      final changes = <void Function(_Json)>[
        (j) {
          j['accountAssets'] = 1501;
          _mapOf(j, 'assetsByAccountType')['bank'] = 1001;
          j['totalAssets'] = 2201;
          j['netWorth'] = 1901;
        },
        (j) {
          j['liabilities'] = 301;
          _mapOf(j, 'liabilitiesByAccountType')['loan'] = 301;
          j['netWorth'] = 1899;
        },
        (j) {
          j['investments'] = 701;
          _mapOf(j, 'investmentsByCategory')['gold'] = 301;
          j['totalAssets'] = 2201;
          j['netWorth'] = 1901;
        },
      ];
      for (final change in changes) {
        expect(base.sameFigures(edited(change)), isFalse);
      }
      // totalAssets and netWorth on their own (identities skipped on purpose).
      final t = CloseTotals.fromSheet(
        _sheet([_balance('b', AccountType.bank, 9)]),
      );
      CloseTotals copy({int? total, int? net}) => CloseTotals(
        date: t.date,
        accountAssets: t.accountAssets,
        liabilities: t.liabilities,
        investments: t.investments,
        totalAssets: Money(total ?? t.totalAssets.paise),
        netWorth: Money(net ?? t.netWorth.paise),
        assetsByAccountType: t.assetsByAccountType,
        liabilitiesByAccountType: t.liabilitiesByAccountType,
        investmentsByCategory: t.investmentsByCategory,
        categoriesWithUnknown: t.categoriesWithUnknown,
        investmentsAsOf: t.investmentsAsOf,
        flags: t.flags,
      );
      expect(t.sameFigures(copy()), isTrue);
      expect(t.sameFigures(copy(total: 10)), isFalse);
      expect(t.sameFigures(copy(net: 10)), isFalse);
    });

    test('a changed map value, an added key or a changed unknown list', () {
      expect(
        base.sameFigures(
          edited((j) {
            j['assetsByAccountType'] = {'bank': 900, 'cash': 600};
          }),
        ),
        isFalse,
      );
      expect(
        base.sameFigures(
          edited((j) {
            j['assetsByAccountType'] = {
              'bank': 1000,
              'cash': 400,
              'wallet': 100,
            };
          }),
        ),
        isFalse,
      );
      expect(
        base.sameFigures(
          edited((j) {
            j['investmentsByCategory'] = {'equity': 400, 'gold': 300, 'x': 0};
          }),
        ),
        isFalse,
      );
      expect(
        base.sameFigures(
          edited((j) {
            j['liabilitiesByAccountType'] = {'creditCard': 300};
          }),
        ),
        isFalse,
      );
      expect(
        base.sameFigures(edited((j) => j['categoriesWithUnknown'] = ['gold'])),
        isFalse,
      );
      expect(
        base.sameFigures(
          edited((j) => j['categoriesWithUnknown'] = <String>[]),
        ),
        isFalse,
      );
    });
  });

  test('CloseRecord has value equality', () {
    final totals = CloseTotals.tryParse(jsonEncode(_valid()))!;
    CloseRecord record(int second) => CloseRecord(
      month: YearMonth(2024, 3),
      totals: totals,
      closedAt: DateTime.utc(2024, 4, 1, 0, 0, second),
    );
    expect(record(1), record(1));
    expect(record(1).hashCode, record(1).hashCode);
    expect(record(1), isNot(record(2)));
  });
}
