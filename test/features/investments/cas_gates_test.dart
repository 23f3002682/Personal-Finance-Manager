import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

typedef _T = InvestmentTxnType;
typedef _C = CasIssueCode;

// ₹50.0000 NAV and 100.000 units: ₹5,000.00 at the registrar's price.
const int _nav50 = 50 * unit;
const int _units100 = 100 * unit;

List<CasIssue> _gate(ParsedCasScheme scheme) {
  final cas = casOne(scheme);
  return checkSchemeInFile(cas, cas.folios.single.schemes.single);
}

/// A scheme with one 100-unit buy at ₹50 for [amount] paise.
List<CasIssue> _buy100At50(int amount) => _gate(
  casScheme(
    closing: _units100,
    txns: [
      casRow(
        '2026-05-10',
        _T.buy,
        units: _units100,
        price: _nav50,
        amount: amount,
        line: 12,
      ),
    ],
  ),
);

PlannedCasTxn _planned(
  String date,
  InvestmentTxnType type, {
  int? units,
  int? price,
  int? amount,
  int? line = 10,
}) => PlannedCasTxn(
  date: d(date),
  type: type,
  units: units == null ? null : Units(units),
  price: price == null ? null : UnitPrice(price),
  amount: amount == null ? null : Money(amount),
  sourceLine: line,
  rawText: line == null ? null : synRawText,
);

InvestmentTxn _casStored(
  String id,
  String date,
  InvestmentTxnType type, {
  int? units,
  int? price,
  int? amount,
}) => storedTxn(
  id,
  date,
  type,
  units: units,
  price: price,
  amount: amount,
  source: TxnSource.cas,
);

void main() {
  group('model invariants', () {
    test('sourceLine 0 is refused on rows and parse issues', () {
      expect(
        () => casRow('2026-05-10', _T.buy, units: unit, amount: 100, line: 0),
        throwsArgumentError,
      );
      expect(
        () => CasParseIssue(CasParseProblem.unparsedLine, sourceLine: 0),
        throwsArgumentError,
      );
      expect(
        casRow(
          '2026-05-10',
          _T.buy,
          units: unit,
          amount: 100,
          line: 1,
        ).sourceLine,
        1,
      );
    });

    test('periodEnd one day before periodStart is refused; equal is fine', () {
      expect(
        () => casFile([], start: '2026-04-01', end: '2026-03-31'),
        throwsArgumentError,
      );
      final same = casFile([], start: '2026-04-01', end: '2026-04-01');
      expect(same.periodEnd, d('2026-04-01'));
    });

    test('blank parserVersion is refused without echoing input', () {
      expect(
        () => ParsedCas(
          periodStart: d(synStart),
          periodEnd: d(synEnd),
          folios: const [],
          parserVersion: '   ',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message.toString(),
            'message',
            isNot(contains(synStart)),
          ),
        ),
      );
    });

    test('negative ignoredLines is refused on file and scheme', () {
      expect(
        () => ParsedCas(
          periodStart: d(synStart),
          periodEnd: d(synEnd),
          folios: const [],
          parserVersion: 'synthetic-1',
          ignoredLines: -1,
        ),
        throwsArgumentError,
      );
      expect(
        () => ParsedCasScheme(
          name: synSchemeName,
          openingUnits: Units.zero,
          closingUnits: Units.zero,
          txns: const [],
          ignoredLines: -1,
        ),
        throwsArgumentError,
      );
    });

    test('lists are unmodifiable copies of the inputs', () {
      final rows = [casRow('2026-05-10', _T.buy, units: unit, amount: 5000)];
      final issues = [
        CasParseIssue(CasParseProblem.unparsedLine, sourceLine: 3),
      ];
      final scheme = casScheme(closing: unit, txns: rows, issues: issues);
      final schemes = [scheme];
      final folio = casFolio(schemes);
      final folios = [folio];
      final cas = casFile(folios);

      rows.add(casRow('2026-05-11', _T.buy, units: unit, amount: 5000));
      issues.clear();
      schemes.clear();
      folios.clear();

      expect(scheme.txns, hasLength(1));
      expect(scheme.issues, hasLength(1));
      expect(folio.schemes, hasLength(1));
      expect(cas.folios, hasLength(1));
      expect(() => scheme.txns.clear(), throwsUnsupportedError);
      expect(() => cas.folios.clear(), throwsUnsupportedError);
    });
  });

  group(
    'Gate 1 amount tolerance (₹50.0000 × 100.000 = ₹5,000.00 ± 4 paise)',
    () {
      test('5000.04 passes', () => expect(_buy100At50(500004), isEmpty));

      test('5000.05 fails with both amounts', () {
        expect(_buy100At50(500005), [
          CasIssue(
            _C.amountMismatch,
            sourceLine: 12,
            expectedAmount: const Money(500000),
            foundAmount: const Money(500005),
          ),
        ]);
      });

      test('4999.96 passes', () => expect(_buy100At50(499996), isEmpty));

      test('4999.95 fails', () {
        expect(_buy100At50(499995).single.code, _C.amountMismatch);
      });

      test('a row without a price gets no amount check', () {
        final issues = _gate(
          casScheme(
            closing: _units100,
            txns: [
              casRow('2026-05-10', _T.buy, units: _units100, amount: 999999),
            ],
          ),
        );
        expect(issues, isEmpty);
      });

      test(
        'a product beyond 64 bits is a mismatch without expected amount',
        () {
          const huge = 9000000000000000000; // 9e12 units, near the int maximum
          final issues = _gate(
            casScheme(
              closing: huge,
              txns: [
                casRow(
                  '2026-05-10',
                  _T.buy,
                  units: huge,
                  price: 100000 * unit,
                  amount: 1,
                  line: 4,
                ),
              ],
            ),
          );
          expect(issues, [
            const CasIssue(
              _C.amountMismatch,
              sourceLine: 4,
              foundAmount: Money(1),
            ),
          ]);
        },
      );
    },
  );

  group('Gate 1 units', () {
    test('opening 0 + buy 10 − sell 4 = closing 6 passes', () {
      final scheme = casScheme(
        closing: 6 * unit,
        txns: [
          casRow('2026-05-10', _T.buy, units: 10 * unit, amount: 50000),
          casRow('2026-06-10', _T.sell, units: 4 * unit, amount: 20000),
        ],
      );
      expect(_gate(scheme), isEmpty);
    });

    test('closing 6.000001 does not reconcile, with both figures', () {
      final scheme = casScheme(
        closing: 6000001,
        txns: [
          casRow('2026-05-10', _T.buy, units: 10 * unit, amount: 50000),
          casRow('2026-06-10', _T.sell, units: 4 * unit, amount: 20000),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.unitsDoNotReconcile,
          expectedUnits: Units(6000001),
          foundUnits: Units(6000000),
        ),
      ]);
    });

    test('charge and dividend payout rows do not move units', () {
      final scheme = casScheme(
        opening: 5 * unit,
        closing: 5 * unit,
        txns: [
          casRow('2026-05-10', _T.charge, amount: 100),
          casRow('2026-06-10', _T.dividendPayout, amount: 2000),
        ],
      );
      expect(_gate(scheme), isEmpty);
    });

    test('a units sum beyond 64 bits has no found figure', () {
      const huge = 9000000000000000000;
      final scheme = casScheme(
        closing: 1,
        txns: [
          casRow('2026-05-10', _T.dividendReinvest, units: huge),
          casRow('2026-05-11', _T.dividendReinvest, units: huge),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(_C.unitsDoNotReconcile, expectedUnits: Units(1)),
      ]);
    });

    test('printed running balances that all match pass', () {
      final scheme = casScheme(
        opening: 2 * unit,
        closing: 9 * unit,
        txns: [
          casRow(
            '2026-05-10',
            _T.dividendReinvest,
            units: 5 * unit,
            balanceAfter: 7 * unit,
          ),
          casRow('2026-05-11', _T.charge, amount: 10, balanceAfter: 7 * unit),
          casRow(
            '2026-05-12',
            _T.dividendReinvest,
            units: 2 * unit,
            balanceAfter: 9 * unit,
          ),
        ],
      );
      expect(_gate(scheme), isEmpty);
    });

    test('wrong balances on rows 2 and 3 give exactly one issue, row 2', () {
      final scheme = casScheme(
        opening: 2 * unit,
        closing: 10 * unit,
        txns: [
          casRow(
            '2026-05-10',
            _T.dividendReinvest,
            units: 5 * unit,
            balanceAfter: 7 * unit,
            line: 20,
          ),
          casRow(
            '2026-05-11',
            _T.dividendReinvest,
            units: 2 * unit,
            balanceAfter: 8 * unit,
            line: 21,
          ),
          casRow(
            '2026-05-12',
            _T.dividendReinvest,
            units: unit,
            balanceAfter: 11 * unit,
            line: 22,
          ),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.runningBalanceMismatch,
          sourceLine: 21,
          expectedUnits: Units(8 * unit),
          foundUnits: Units(9 * unit),
        ),
      ]);
    });

    test('a negative opening balance is reported', () {
      final scheme = casScheme(
        opening: -unit,
        closing: unit,
        txns: [casRow('2026-05-10', _T.dividendReinvest, units: 2 * unit)],
      );
      expect(_gate(scheme), [
        const CasIssue(_C.negativeBalance, foundUnits: Units(-unit)),
      ]);
    });

    test('a negative closing balance is reported after the opening', () {
      final scheme = casScheme(opening: -unit, closing: -unit);
      expect(_gate(scheme), [
        const CasIssue(_C.negativeBalance, foundUnits: Units(-unit)),
        const CasIssue(_C.negativeBalance, foundUnits: Units(-unit)),
      ]);
    });
  });

  group('Gate 1 rows', () {
    test('rows dated periodStart and periodEnd pass', () {
      final scheme = casScheme(
        closing: 2 * unit,
        txns: [
          casRow(synStart, _T.dividendReinvest, units: unit),
          casRow(synEnd, _T.dividendReinvest, units: unit),
        ],
      );
      expect(_gate(scheme), isEmpty);
    });

    test('a row a day outside the period fails, either side', () {
      final scheme = casScheme(
        closing: 2 * unit,
        txns: [
          casRow('2026-03-31', _T.dividendReinvest, units: unit, line: 5),
          casRow('2026-10-01', _T.dividendReinvest, units: unit, line: 6),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(_C.dateOutsidePeriod, sourceLine: 5),
        const CasIssue(_C.dateOutsidePeriod, sourceLine: 6),
      ]);
    });

    test('opening, adjust_add and interest are not allowed in a file', () {
      final opening = casScheme(
        closing: unit,
        txns: [casRow('2026-05-10', _T.opening, units: unit, line: 7)],
      );
      final adjust = casScheme(
        closing: unit,
        txns: [casRow('2026-05-10', _T.adjustAdd, units: unit, line: 8)],
      );
      final interest = casScheme(
        closing: 0,
        txns: [casRow('2026-05-10', _T.interest, amount: 500, line: 9)],
      );
      expect(_gate(opening), [
        const CasIssue(_C.typeNotAllowed, sourceLine: 7),
      ]);
      expect(_gate(adjust), [const CasIssue(_C.typeNotAllowed, sourceLine: 8)]);
      expect(_gate(interest), [
        const CasIssue(_C.typeNotAllowed, sourceLine: 9),
      ]);
    });

    test('a disallowed type skips the other row checks', () {
      final scheme = casScheme(
        closing: unit,
        txns: [
          casRow('2026-01-10', _T.adjustAdd, units: unit, amount: 5, line: 7),
        ],
      );
      expect(_gate(scheme), [const CasIssue(_C.typeNotAllowed, sourceLine: 7)]);
    });

    test('a buy without units is unitsRequired', () {
      final scheme = casScheme(
        closing: 0,
        txns: [casRow('2026-05-10', _T.buy, amount: 1000, line: 3)],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.rowShape,
          shape: TxnShapeProblem.unitsRequired,
          sourceLine: 3,
        ),
      ]);
    });

    test('a dividend reinvest with an amount is amountNotAllowed', () {
      final scheme = casScheme(
        closing: unit,
        txns: [
          casRow(
            '2026-05-10',
            _T.dividendReinvest,
            units: unit,
            amount: 50,
            line: 3,
          ),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.rowShape,
          shape: TxnShapeProblem.amountNotAllowed,
          sourceLine: 3,
        ),
      ]);
    });

    test('a charge with units is unitsNotAllowed', () {
      final scheme = casScheme(
        closing: 0,
        txns: [
          casRow('2026-05-10', _T.charge, units: unit, amount: 50, line: 3),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.rowShape,
          shape: TxnShapeProblem.unitsNotAllowed,
          sourceLine: 3,
        ),
      ]);
    });

    test('parser issues come first, in list order', () {
      final scheme = casScheme(
        closing: unit,
        txns: [casRow('2026-05-10', _T.adjustAdd, units: unit, line: 9)],
        issues: [
          CasParseIssue(CasParseProblem.unparsedLine, sourceLine: 7),
          CasParseIssue(CasParseProblem.unrecognisedDescription, sourceLine: 3),
        ],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.parserIssue,
          parseProblem: CasParseProblem.unparsedLine,
          sourceLine: 7,
        ),
        const CasIssue(
          _C.parserIssue,
          parseProblem: CasParseProblem.unrecognisedDescription,
          sourceLine: 3,
        ),
        const CasIssue(_C.typeNotAllowed, sourceLine: 9),
      ]);
    });

    test('several problems come back together in the §3 order', () {
      final scheme = casScheme(
        closing: -1,
        nav: _nav50,
        txns: [
          casRow('2026-05-01', _T.interest, amount: 100, line: 5),
          casRow('2026-03-01', _T.buy, units: unit, line: 6),
          casRow(
            '2026-05-10',
            _T.sip,
            units: _units100,
            price: _nav50,
            amount: 500005,
            balanceAfter: 999,
            line: 7,
          ),
        ],
        issues: [CasParseIssue(CasParseProblem.unparsedLine, sourceLine: 2)],
      );
      expect(_gate(scheme), [
        const CasIssue(
          _C.parserIssue,
          parseProblem: CasParseProblem.unparsedLine,
          sourceLine: 2,
        ),
        const CasIssue(_C.negativeBalance, foundUnits: Units(-1)),
        const CasIssue(_C.typeNotAllowed, sourceLine: 5),
        const CasIssue(
          _C.rowShape,
          shape: TxnShapeProblem.amountRequired,
          sourceLine: 6,
        ),
        const CasIssue(_C.dateOutsidePeriod, sourceLine: 6),
        const CasIssue(
          _C.amountMismatch,
          sourceLine: 7,
          expectedAmount: Money(500000),
          foundAmount: Money(500005),
        ),
        const CasIssue(
          _C.runningBalanceMismatch,
          sourceLine: 7,
          expectedUnits: Units(999),
          foundUnits: Units(101 * unit),
        ),
        const CasIssue(
          _C.unitsDoNotReconcile,
          expectedUnits: Units(-1),
          foundUnits: Units(101 * unit),
        ),
        const CasIssue(_C.valuationIncomplete),
      ]);
    });
  });

  group('Gate 1 NAV and valuation (100 units × ₹50 = ₹5,000.00 ± ₹1)', () {
    List<CasIssue> valued({
      String? navDate = synEnd,
      int? nav = _nav50,
      int? valuation,
    }) => _gate(
      casScheme(
        opening: _units100,
        closing: _units100,
        navDate: navDate,
        nav: nav,
        valuation: valuation,
      ),
    );

    test('5001.00 passes', () => expect(valued(valuation: 500100), isEmpty));

    test('5001.01 fails with both figures', () {
      expect(valued(valuation: 500101), [
        const CasIssue(
          _C.valuationMismatch,
          expectedAmount: Money(500000),
          foundAmount: Money(500101),
        ),
      ]);
    });

    test('4999.00 passes, 4998.99 fails', () {
      expect(valued(valuation: 499900), isEmpty);
      expect(valued(valuation: 499899).single.code, _C.valuationMismatch);
    });

    test('nav without navDate is incomplete', () {
      expect(valued(navDate: null), [const CasIssue(_C.valuationIncomplete)]);
    });

    test('navDate without nav is incomplete', () {
      expect(valued(nav: null), [const CasIssue(_C.valuationIncomplete)]);
    });

    test('valuation without nav is incomplete', () {
      expect(valued(navDate: null, nav: null, valuation: 500000), [
        const CasIssue(_C.valuationIncomplete),
      ]);
    });

    test('nav 0 is invalid and skips the valuation check', () {
      expect(valued(nav: 0, valuation: 1), [const CasIssue(_C.invalidNav)]);
    });

    test('navDate after periodEnd is reported', () {
      expect(valued(navDate: '2026-10-01', valuation: 500000), [
        const CasIssue(_C.navDateAfterPeriod),
      ]);
    });

    test('no NAV and no valuation passes', () {
      expect(valued(navDate: null, nav: null), isEmpty);
    });
  });

  group('CasIssue', () {
    test('toString prints codes only', () {
      const issue = CasIssue(
        _C.amountMismatch,
        sourceLine: 4321,
        expectedAmount: Money(500000),
        foundAmount: Money(500005),
      );
      expect(issue.toString(), 'CasIssue(amountMismatch)');
      const shaped = CasIssue(
        _C.rowShape,
        shape: TxnShapeProblem.unitsRequired,
        sourceLine: 3,
      );
      expect(shaped.toString(), 'CasIssue(rowShape, unitsRequired)');
      const rule = CasIssue(
        _C.recordRule,
        recordProblem: InvestmentProblem.unitsNegative,
      );
      expect(rule.toString(), 'CasIssue(recordRule, unitsNegative)');
    });

    test('equality covers every field', () {
      const a = CasIssue(_C.continuityGap, foundUnits: Units(1));
      expect(a, const CasIssue(_C.continuityGap, foundUnits: Units(1)));
      expect(a, isNot(const CasIssue(_C.continuityGap, foundUnits: Units(2))));
      expect(
        a,
        isNot(const CasIssue(_C.continuityGap, expectedUnits: Units(1))),
      );
      expect(
        a.hashCode,
        const CasIssue(_C.continuityGap, foundUnits: Units(1)).hashCode,
      );
    });
  });

  group('fingerprints (skipStoredCasRows)', () {
    final row = _planned(
      '2026-05-10',
      _T.sip,
      units: 2 * unit,
      price: 50 * unit,
      amount: 10000,
    );

    test('a first import keeps two identical same-day purchases', () {
      final result = skipStoredCasRows([row, row], const []);
      expect(result.fresh, hasLength(2));
      expect(result.skipped, 0);
    });

    test('a re-import of the same rows skips both', () {
      final stored = [
        _casStored(
          's1',
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
        ),
        _casStored(
          's2',
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
        ),
      ];
      final result = skipStoredCasRows([row, row], stored);
      expect(result.fresh, isEmpty);
      expect(result.skipped, 2);
    });

    test('three identical file rows against two stored keep the third', () {
      final stored = [
        _casStored(
          's1',
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
        ),
        _casStored(
          's2',
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
        ),
      ];
      final rows = [
        _planned(
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
          line: 1,
        ),
        _planned(
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
          line: 2,
        ),
        _planned(
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
          line: 3,
        ),
      ];
      final result = skipStoredCasRows(rows, stored);
      expect(result.fresh.map((r) => r.sourceLine), [3]);
      expect(result.skipped, 2);
    });

    test(
      'a stored manual row with the same tuple is not a fingerprint match',
      () {
        final stored = [
          storedTxn(
            'm1',
            '2026-05-10',
            _T.sip,
            units: 2 * unit,
            price: 50 * unit,
            amount: 10000,
          ),
        ];
        final result = skipStoredCasRows([row], stored);
        expect(result.fresh, hasLength(1));
        expect(result.skipped, 0);
      },
    );

    test('a row differing only in units, price or amount is new', () {
      final stored = [
        _casStored(
          's1',
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
        ),
      ];
      final rows = [
        _planned(
          '2026-05-10',
          _T.sip,
          units: 2 * unit + 1,
          price: 50 * unit,
          amount: 10000,
          line: 1,
        ),
        _planned(
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit + 1,
          amount: 10000,
          line: 2,
        ),
        _planned(
          '2026-05-10',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10001,
          line: 3,
        ),
        _planned(
          '2026-05-10',
          _T.buy,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
          line: 4,
        ),
        _planned(
          '2026-05-11',
          _T.sip,
          units: 2 * unit,
          price: 50 * unit,
          amount: 10000,
          line: 5,
        ),
      ];
      final result = skipStoredCasRows(rows, stored);
      expect(result.fresh.map((r) => r.sourceLine), [1, 2, 3, 4, 5]);
      expect(result.skipped, 0);
    });

    test('null-amount rows match null-amount stored rows', () {
      final stored = [
        _casStored('s1', '2026-06-01', _T.dividendReinvest, units: unit),
      ];
      final rows = [
        _planned('2026-06-01', _T.dividendReinvest, units: unit, line: 1),
        _planned('2026-06-01', _T.dividendReinvest, units: unit, line: 2),
      ];
      final result = skipStoredCasRows(rows, stored);
      expect(result.fresh.map((r) => r.sourceLine), [2]);
      expect(result.skipped, 1);
    });

    test('kept rows stay in file order and the input is not mutated', () {
      final stored = [
        _casStored('s1', '2026-05-02', _T.dividendReinvest, units: unit),
      ];
      final rows = [
        _planned('2026-05-03', _T.dividendReinvest, units: unit, line: 1),
        _planned('2026-05-02', _T.dividendReinvest, units: unit, line: 2),
        _planned('2026-05-01', _T.dividendReinvest, units: unit, line: 3),
      ];
      final result = skipStoredCasRows(rows, stored);
      expect(result.fresh.map((r) => r.sourceLine), [1, 3]);
      expect(rows, hasLength(3));
    });
  });

  group('manual matches', () {
    final casSip = _planned(
      '2026-05-10',
      _T.sip,
      units: 2 * unit,
      price: 50 * unit,
      amount: 10000,
    );

    test('a manual sip on the same date and amount is suggested', () {
      final stored = [
        storedTxn('m1', '2026-05-10', _T.sip, units: 3 * unit, amount: 10000),
      ];
      expect(manualMatchIds([casSip], stored), ['m1']);
    });

    test('the same date and amount with type buy is not matched', () {
      final stored = [
        storedTxn('m1', '2026-05-10', _T.buy, units: 2 * unit, amount: 10000),
      ];
      expect(manualMatchIds([casSip], stored), isEmpty);
    });

    test('two manual rows against one CAS row give the lower id', () {
      final stored = [
        storedTxn('m2', '2026-05-10', _T.sip, units: 2 * unit, amount: 10000),
        storedTxn('m1', '2026-05-10', _T.sip, units: 2 * unit, amount: 10000),
      ];
      expect(manualMatchIds([casSip], stored), ['m1']);
      expect(manualMatchIds([casSip, casSip], stored), ['m1', 'm2']);
    });

    test('stored cas rows are never suggested', () {
      final stored = [
        _casStored('s1', '2026-05-10', _T.sip, units: 2 * unit, amount: 10000),
      ];
      expect(manualMatchIds([casSip], stored), isEmpty);
    });

    test('the derived opening row is never matched', () {
      final opening = _planned(
        '2026-04-01',
        _T.opening,
        units: unit,
        line: null,
      );
      expect(opening.isDerivedOpening, isTrue);
      final stored = [storedTxn('m1', '2026-04-01', _T.opening, units: unit)];
      expect(manualMatchIds([opening], stored), isEmpty);
    });

    test('ids come back in file-row order', () {
      final later = _planned('2026-06-10', _T.sip, units: unit, amount: 5000);
      final stored = [
        storedTxn('a9', '2026-05-10', _T.sip, units: unit, amount: 10000),
        storedTxn('z1', '2026-06-10', _T.sip, units: unit, amount: 5000),
      ];
      expect(manualMatchIds([later, casSip], stored), ['z1', 'a9']);
    });
  });

  group('PlannedCasTxn.fromParsed and privacy', () {
    test('copies every field except balanceAfter', () {
      final parsed = casRow(
        '2026-05-10',
        _T.sip,
        units: _units100,
        price: _nav50,
        amount: 500000,
        balanceAfter: _units100,
        line: 42,
      );
      final planned = PlannedCasTxn.fromParsed(parsed);
      expect(planned.date, d('2026-05-10'));
      expect(planned.type, _T.sip);
      expect(planned.units, const Units(_units100));
      expect(planned.price, const UnitPrice(_nav50));
      expect(planned.amount, const Money(500000));
      expect(planned.sourceLine, 42);
      expect(planned.rawText, synRawText);
      expect(planned.isDerivedOpening, isFalse);
    });

    test('toString of parsed rows and issues leaks no row data', () {
      final parsed = casRow(
        '2026-05-10',
        _T.sip,
        units: 123456789,
        price: _nav50,
        amount: 6172839,
        line: 42,
      );
      final issue = CasIssue(
        _C.amountMismatch,
        sourceLine: 42,
        date: d('2026-05-10'),
        expectedAmount: const Money(6172839),
        foundAmount: const Money(6172840),
      );
      for (final text in [
        parsed.toString(),
        PlannedCasTxn.fromParsed(parsed).toString(),
        issue.toString(),
      ]) {
        for (final secret in [
          synRawText,
          '123456789',
          '6172839',
          '2026-05-10',
          '42',
          synIsin,
          synFolio,
          synSchemeName,
        ]) {
          expect(text, isNot(contains(secret)));
        }
      }
    });
  });
}
