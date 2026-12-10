import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/portfolio_value.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:expense_manager/features/networth/domain/close_record.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/balance_sheet.dart';
import 'package:expense_manager/features/reports/domain/balances.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:flutter_test/flutter_test.dart';

final _date = LocalDate(2024, 3, 31);
const _maxPaise = 9223372036854775807; // 2^63 - 1
typedef _Json = Map<String, Object?>;

PeriodBalance _balance(String id, AccountType type, int closing) =>
    PeriodBalance(
      accountId: id,
      accountType: type,
      openingDate: LocalDate(2024, 1, 1),
      configuredOpening: Money.zero,
      opening: Money(closing),
      closing: Money(closing),
    );

({String categoryId, HoldingValue value}) _holding(
  String category,
  int? paise,
) => (
  categoryId: category,
  value: HoldingValue(
    value: paise == null ? null : Money(paise),
    asOf: paise == null ? null : LocalDate(2024, 3, 15),
    basis: paise == null ? ValueBasis.unknown : ValueBasis.nav,
  ),
);

BalanceSheet _sheet(
  List<PeriodBalance> balances, [
  List<({String categoryId, HoldingValue value})> holdings = const [],
]) => buildBalanceSheet(
  date: _date,
  balances: balances,
  portfolio: totalOf(holdings),
  holdingValues: [for (final h in holdings) h.value],
  statementGaps: (incomplete: 1, missing: 2),
);

CloseTotals _roundTrip(CloseTotals totals) {
  final parsed = CloseTotals.tryParse(totals.encode());
  expect(parsed, isNotNull);
  expect(parsed, totals);
  expect(parsed!.encode(), totals.encode());
  return parsed;
}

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

void _rejects(String reason, void Function(_Json json) edit) {
  final json = _valid();
  edit(json);
  expect(CloseTotals.tryParse(jsonEncode(json)), isNull, reason: reason);
}

void main() {
  group('fromSheet → encode → tryParse', () {
    test('an empty sheet is all zero with empty maps', () {
      final totals = CloseTotals.fromSheet(_sheet(const []));
      expect(totals.date, _date);
      expect(totals.netWorth, Money.zero);
      expect(totals.totalAssets, Money.zero);
      expect(totals.assetsByAccountType, isEmpty);
      expect(totals.liabilitiesByAccountType, isEmpty);
      expect(totals.investmentsByCategory, isEmpty);
      expect(totals.categoriesWithUnknown, isEmpty);
      expect(totals.investmentsAsOf, isNull);
      expect(
        totals.flags,
        ReportFlags(incompleteStatementMonths: 1, missingStatementMonths: 2),
      );
      _roundTrip(totals);
    });

    test('an overdrawn bank, a loan and a card in credit sum per type', () {
      final totals = CloseTotals.fromSheet(
        _sheet([
          _balance('bank-a', AccountType.bank, -500),
          _balance('bank-b', AccountType.bank, -250),
          _balance('loan', AccountType.loan, -10000),
          _balance('card', AccountType.creditCard, 200),
          _balance('cash', AccountType.cash, 300),
        ]),
      );
      expect(totals.assetsByAccountType, {
        AccountType.cash: const Money(300),
        AccountType.creditCard: const Money(200),
      });
      expect(totals.liabilitiesByAccountType, {
        AccountType.bank: const Money(750),
        AccountType.loan: const Money(10000),
      });
      expect(totals.accountAssets, const Money(500));
      expect(totals.liabilities, const Money(10750));
      expect(totals.netWorth, const Money(-10250));
      _roundTrip(totals);
    });

    test('an unknown holding keeps its category and the flag', () {
      final totals = CloseTotals.fromSheet(
        _sheet(
          [_balance('bank', AccountType.bank, 1000)],
          [_holding('gold', null), _holding('equity', 400)],
        ),
      );
      expect(totals.categoriesWithUnknown, ['gold']);
      expect(totals.investmentsByCategory, {
        'equity': const Money(400),
        'gold': Money.zero,
      });
      expect(totals.investmentsAsOf, LocalDate(2024, 3, 15));
      expect(totals.flags.unknownValues, isTrue);
      final parsed = _roundTrip(totals);
      expect(parsed.flags.unknownValues, isTrue);
    });

    test('a notHeld holding in another category is omitted (CL-1)', () {
      final notHeld = (
        categoryId: 'gold',
        value: const HoldingValue(
          value: Money.zero,
          asOf: null,
          basis: ValueBasis.notHeld,
        ),
      );
      final sheet = _sheet(
        [_balance('bank', AccountType.bank, 1000)],
        [_holding('equity', 400), notHeld],
      );
      expect(sheet.investmentsByCategory, containsPair('gold', Money.zero));
      final totals = CloseTotals.fromSheet(sheet);
      expect(totals.investmentsByCategory, {'equity': const Money(400)});
      expect(totals.categoriesWithUnknown, isEmpty);
      _roundTrip(totals);
    });

    test('encode is byte-identical whatever the map insertion order', () {
      CloseTotals build(bool reversed) {
        Map<K, Money> order<K>(List<MapEntry<K, Money>> e) =>
            Map.fromEntries(reversed ? e.reversed : e);
        return CloseTotals(
          date: _date,
          accountAssets: const Money(300),
          liabilities: const Money(50),
          investments: const Money(30),
          totalAssets: const Money(330),
          netWorth: const Money(280),
          assetsByAccountType: order([
            const MapEntry(AccountType.bank, Money(100)),
            const MapEntry(AccountType.cash, Money(200)),
          ]),
          liabilitiesByAccountType: order([
            const MapEntry(AccountType.loan, Money(20)),
            const MapEntry(AccountType.creditCard, Money(30)),
          ]),
          investmentsByCategory: order([
            const MapEntry('b', Money(10)),
            const MapEntry('a', Money(20)),
          ]),
          categoriesWithUnknown: const [],
          investmentsAsOf: null,
          flags: ReportFlags(),
        );
      }

      expect(build(true).encode(), build(false).encode());
      expect(build(true), build(false));
      expect(build(true).hashCode, build(false).hashCode);
      expect(jsonDecode(build(true).encode()), {
        ..._valid(),
        'accountAssets': 300,
        'liabilities': 50,
        'investments': 30,
        'totalAssets': 330,
        'netWorth': 280,
        'assetsByAccountType': {'bank': 100, 'cash': 200},
        'liabilitiesByAccountType': {'creditCard': 30, 'loan': 20},
        'investmentsByCategory': {'a': 20, 'b': 10},
        'categoriesWithUnknown': <String>[],
        'investmentsAsOf': null,
        'flags': {
          ..._flagsOf(_valid()),
          'incompleteStatementMonths': 0,
          'unknownValues': false,
        },
      });
      _roundTrip(build(true));
    });
  });

  group('tryParse rejects', () {
    test('the valid fixture itself parses', () {
      expect(CloseTotals.tryParse(jsonEncode(_valid())), isNotNull);
    });

    test('text that is not JSON', () {
      expect(CloseTotals.tryParse('not json'), isNull);
      expect(CloseTotals.tryParse(''), isNull);
    });

    test('a JSON array', () => expect(CloseTotals.tryParse('[]'), isNull));

    test('a missing key', () => _rejects('missing', (j) => j.remove('flags')));
    test('an extra key', () => _rejects('extra', (j) => j['extra'] = 1));
    test('version 2', () => _rejects('v2', (j) => j['version'] = 2));
    test('version "1"', () => _rejects('"1"', (j) => j['version'] = '1'));

    test(
      'date 2024-02-30',
      () => _rejects('date', (j) {
        j['date'] = '2024-02-30';
        j['investmentsAsOf'] = null;
      }),
    );
    test(
      'date 2024-2-01',
      () => _rejects('date', (j) {
        j['date'] = '2024-2-01';
        j['investmentsAsOf'] = null;
      }),
    );
    test('investmentsAsOf after date', () {
      _rejects('asOf', (j) => j['investmentsAsOf'] = '2024-04-01');
    });
    test('investmentsAsOf not a date', () {
      _rejects('asOf', (j) => j['investmentsAsOf'] = '2024-3-15');
    });

    test(
      '1.0 money',
      () => _rejects('double', (j) => j['investments'] = 700.0),
    );

    test(
      'negative accountAssets',
      () => _rejects('negative', (j) {
        j['accountAssets'] = -1;
        j['assetsByAccountType'] = <String, Object?>{};
        j['totalAssets'] = 699;
        j['netWorth'] = 399;
      }),
    );

    test(
      'totalAssets off by 1 paisa',
      () => _rejects('total', (j) {
        j['totalAssets'] = 2201;
        j['netWorth'] = 1901;
      }),
    );
    test('netWorth off by 1 paisa', () {
      _rejects('netWorth', (j) => j['netWorth'] = 1899);
      _rejects('netWorth', (j) => j['netWorth'] = 1901);
    });

    test('account-type key savings', () {
      _rejects('type', (j) {
        j['assetsByAccountType'] = {'bank': 1000, 'savings': 500};
      });
    });
    test('a by-type value 0', () {
      _rejects('zero', (j) => _mapOf(j, 'assetsByAccountType')['wallet'] = 0);
      _rejects(
        'zero',
        (j) => _mapOf(j, 'liabilitiesByAccountType')['bank'] = 0,
      );
    });
    test('a by-type sum that differs from its total', () {
      _rejects('sum', (j) => _mapOf(j, 'assetsByAccountType')['bank'] = 1001);
      _rejects(
        'sum',
        (j) => _mapOf(j, 'liabilitiesByAccountType')['loan'] = 299,
      );
    });

    test('a blank category key', () {
      _rejects('blank', (j) {
        j['investmentsByCategory'] = {'equity': 400, '  ': 300};
      });
    });
    test('a category value of −1', () {
      _rejects('neg', (j) {
        j['investmentsByCategory'] = {'equity': 401, 'gold': 300, 'x': -1};
      });
    });
    test('a category sum that differs from investments', () {
      _rejects('sum', (j) => _mapOf(j, 'investmentsByCategory')['gold'] = 301);
    });

    test('categoriesWithUnknown unsorted or duplicated', () {
      _rejects(
        'unsorted',
        (j) => j['categoriesWithUnknown'] = ['gold', 'debt'],
      );
      _rejects('dup', (j) => j['categoriesWithUnknown'] = ['debt', 'debt']);
      _rejects('blank', (j) => j['categoriesWithUnknown'] = [' ']);
    });

    test('a flag count of −1', () {
      _rejects('flag', (j) => _flagsOf(j)['unclassifiedCount'] = -1);
    });
    test('a flag "false"', () {
      _rejects('flag', (j) => _flagsOf(j)['inTransit'] = 'false');
    });
    test('a flags object with 6 keys', () {
      _rejects('flags', (j) => _flagsOf(j).remove('inTransit'));
    });

    test('values near 2^63 − 1 whose sum overflows 64 bits', () {
      _Json big(int totalAssets) => {
        ..._valid(),
        'accountAssets': _maxPaise - 1,
        'liabilities': 0,
        'investments': 1,
        'totalAssets': totalAssets,
        'netWorth': totalAssets,
        'assetsByAccountType': {'bank': _maxPaise - 1},
        'liabilitiesByAccountType': <String, Object?>{},
        'investmentsByCategory': {'equity': 1},
      };
      expect(CloseTotals.tryParse(jsonEncode(big(_maxPaise))), isNotNull);
      // max − 1 + 2 wraps to the 64-bit minimum; BigInt sees the difference.
      final wrapped = {
        ...big(_maxPaise),
        'investments': 2,
        'investmentsByCategory': {'equity': 2},
        'totalAssets': (_maxPaise - 1) + 2,
        'netWorth': (_maxPaise - 1) + 2,
      };
      expect(CloseTotals.tryParse(jsonEncode(wrapped)), isNull);
      // A by-type map whose members wrap around to the total.
      final mapWrap = {
        ...big(_maxPaise),
        'accountAssets': 1,
        'totalAssets': 2,
        'netWorth': 2,
        'assetsByAccountType': {
          'bank': _maxPaise,
          'cash': _maxPaise,
          'wallet': 3,
        },
      };
      expect(CloseTotals.tryParse(jsonEncode(mapWrap)), isNull);
    });
  });
}
