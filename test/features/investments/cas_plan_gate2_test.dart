import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/cas_plan.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

typedef _T = InvestmentTxnType;
typedef _C = CasIssueCode;
typedef _S = CasSchemeStatus;

/// The stored instrument `i1` with one holding `h1` on [synFolio].
CasStoredState _known(
  List<InvestmentTxn> txns, {
  String openedOn = '2020-01-01',
  Map<String, LocalDate> periodEnds = const {},
}) => CasStoredState(
  instruments: [storedInstrument()],
  holdings: [storedRecords(storedHolding(openedOn: openedOn), txns: txns)],
  committedCasPeriodEnds: periodEnds,
);

CasSchemePlan _plan(
  ParsedCasScheme scheme,
  CasStoredState stored, {
  String start = synStart,
  String end = synEnd,
}) => planCasImport(
  casOne(scheme, start: start, end: end),
  stored,
).schemes.single;

/// A 1-unit SIP of ₹50.00 (no printed price) on [date].
ParsedCasTxn _sip(String date, {int line = 10}) =>
    casRow(date, _T.sip, units: unit, amount: 5000, line: line);

InvestmentTxn _casSip(String id, String date) => storedTxn(
  id,
  date,
  _T.sip,
  units: unit,
  amount: 5000,
  source: TxnSource.cas,
);

InvestmentTxn _manualSip(String id, String date) =>
    storedTxn(id, date, _T.sip, units: unit, amount: 5000);

/// What TASK-084 would store after committing [plan] as a new holding:
/// instrument `i1`, holding `h1` on [synFolio], the planned rows as `cas`.
CasStoredState _persist(CasSchemePlan plan, {String end = synEnd}) =>
    CasStoredState(
      instruments: [storedInstrument()],
      holdings: [
        storedRecords(
          Holding(
            id: 'h1',
            instrumentId: 'i1',
            accountRef: synFolio,
            openedOn: plan.newHoldingOpenedOn!,
          ),
          txns: [
            for (final (i, r) in plan.toCreate.indexed)
              InvestmentTxn(
                id: 'p$i',
                holdingId: 'h1',
                date: r.date,
                type: r.type,
                units: r.units,
                price: r.price,
                amount: r.amount,
                source: TxnSource.cas,
                casBatchId: 'b1',
              ),
          ],
        ),
      ],
      committedCasPeriodEnds: {'b1': d(end)},
    );

const List<String> _aprToSep = [
  '2026-04-05',
  '2026-05-05',
  '2026-06-05',
  '2026-07-05',
  '2026-08-05',
  '2026-09-05',
];

void main() {
  group('new holding', () {
    test('opening 12.5 gets a derived opening with price and amount null', () {
      final scheme = casScheme(
        opening: 12500000,
        closing: 13500000,
        txns: [_sip('2026-05-10', line: 30)],
      );
      final plan = _plan(scheme, emptyStored);
      expect(plan.status, _S.ready);
      // The opening balance is held at the end of periodStart − 1.
      expect(plan.newHoldingOpenedOn, d('2026-03-31'));
      expect(plan.toCreate, hasLength(2));
      final opening = plan.toCreate.first;
      expect(opening.isDerivedOpening, isTrue);
      expect(opening.type, _T.opening);
      expect(opening.date, d('2026-03-31'));
      expect(opening.units, const Units(12500000));
      expect(opening.price, isNull);
      expect(opening.amount, isNull);
      expect(opening.sourceLine, isNull);
      expect(opening.rawText, isNull);
      expect(plan.toCreate[1].sourceLine, 30);
      expect(plan.toCreate[1].isDerivedOpening, isFalse);
      expect(plan.duplicatesSkipped, 0);
      expect(plan.manualMatchIds, isEmpty);
    });

    test('opening 0 has no opening row and opens on the earliest row', () {
      final scheme = casScheme(
        closing: 2 * unit,
        txns: [_sip('2026-05-20', line: 1), _sip('2026-05-10', line: 2)],
      );
      final plan = _plan(scheme, emptyStored);
      expect(plan.status, _S.ready);
      expect(plan.toCreate.map((r) => r.sourceLine), [1, 2]);
      expect(plan.newHoldingOpenedOn, d('2026-05-10'));
    });

    test('opening 0 and no rows is nothingToDo and plans nothing', () {
      final plan = _plan(casScheme(closing: 0), emptyStored);
      expect(plan.status, _S.nothingToDo);
      expect(plan.toCreate, isEmpty);
      expect(plan.newHoldingOpenedOn, isNull);
      expect(plan.issues, isEmpty);
    });

    test('a sell that goes negative mid-period is a record rule', () {
      final scheme = casScheme(
        closing: 0,
        txns: [
          casRow('2026-05-01', _T.buy, units: 5 * unit, amount: 25000),
          casRow('2026-06-01', _T.sell, units: 8 * unit, amount: 40000),
          casRow('2026-07-01', _T.buy, units: 3 * unit, amount: 15000),
        ],
      );
      final plan = _plan(scheme, emptyStored);
      expect(plan.status, _S.blocked);
      expect(plan.issues, [
        CasIssue(
          _C.recordRule,
          recordProblem: InvestmentProblem.unitsNegative,
          date: d('2026-06-01'),
        ),
      ]);
      expect(plan.toCreate, isEmpty);
      expect(plan.newHoldingOpenedOn, isNull);
    });
  });

  group('known holding continuity', () {
    test('equal units on periodStart − 1 plans only the new rows', () {
      final stored = _known([
        storedTxn('m1', '2026-03-15', _T.buy, units: 10 * unit, amount: 50000),
      ]);
      final scheme = casScheme(
        opening: 10 * unit,
        closing: 11 * unit,
        txns: [_sip('2026-04-10')],
      );
      final plan = _plan(scheme, stored);
      expect(plan.status, _S.ready);
      expect(plan.holdingId, 'h1');
      expect(plan.instrumentId, 'i1');
      expect(plan.newHoldingOpenedOn, isNull);
      expect(plan.toCreate.map((r) => r.date), [d('2026-04-10')]);
      expect(plan.toCreate.single.isDerivedOpening, isFalse);
    });

    test('a known holding never gets a derived opening', () {
      final stored = _known([
        storedTxn('m1', '2026-03-15', _T.buy, units: 10 * unit, amount: 50000),
      ]);
      final scheme = casScheme(opening: 10 * unit, closing: 10 * unit);
      final plan = _plan(scheme, stored);
      expect(plan.status, _S.nothingToDo);
      expect(plan.toCreate, isEmpty);
    });

    test('a stored row dated on periodStart is not counted by continuity', () {
      final stored = _known([
        storedTxn('m1', '2026-01-01', _T.buy, units: 10 * unit, amount: 50000),
        _casSip('s1', synStart),
      ]);
      final scheme = casScheme(
        opening: 10 * unit,
        closing: 11 * unit,
        txns: [_sip(synStart)],
      );
      final plan = _plan(scheme, stored);
      expect(plan.issues, isEmpty);
      expect(plan.status, _S.nothingToDo);
      expect(plan.duplicatesSkipped, 1);
    });

    test('different stored units are a continuityGap with both figures', () {
      final stored = _known([
        storedTxn('m1', '2026-03-15', _T.buy, units: 8 * unit, amount: 40000),
        _manualSip('m2', '2026-04-10'),
      ]);
      final scheme = casScheme(
        opening: 10 * unit,
        closing: 11 * unit,
        txns: [_sip('2026-04-10')],
      );
      final plan = _plan(scheme, stored);
      expect(plan.status, _S.blocked);
      expect(plan.issues, [
        const CasIssue(
          _C.continuityGap,
          expectedUnits: Units(10 * unit),
          foundUnits: Units(8 * unit),
        ),
      ]);
      expect(plan.holdingId, 'h1');
      // Blocked before step 3b: no suggestions.
      expect(plan.manualMatchIds, isEmpty);
    });
  });

  group('re-import', () {
    final storedAprToSep = _known([
      for (var i = 0; i < _aprToSep.length; i++) _casSip('s$i', _aprToSep[i]),
    ], openedOn: '2026-04-05');

    test('an overlapping CAS plans only the October row', () {
      final scheme = casScheme(
        closing: 7 * unit,
        txns: [
          for (final date in _aprToSep) _sip(date),
          _sip('2026-10-05', line: 99),
        ],
      );
      final plan = _plan(scheme, storedAprToSep, end: '2026-10-31');
      expect(plan.status, _S.ready);
      expect(plan.duplicatesSkipped, 6);
      expect(plan.toCreate.map((r) => r.sourceLine), [99]);
      expect(plan.prices, isEmpty);
    });

    test('the identical CAS again is nothingToDo', () {
      final scheme = casScheme(
        closing: 6 * unit,
        txns: [for (final date in _aprToSep) _sip(date)],
      );
      final plan = _plan(scheme, storedAprToSep);
      expect(plan.status, _S.nothingToDo);
      expect(plan.duplicatesSkipped, 6);
      expect(plan.toCreate, isEmpty);
      expect(plan.issues, isEmpty);
    });

    test(
      'manual SIPs duplicating CAS rows give closingMismatch and matches',
      () {
        final stored = _known([
          _manualSip('m3', '2026-06-05'),
          _manualSip('m1', '2026-04-05'),
          _manualSip('m2', '2026-05-05'),
        ]);
        final scheme = casScheme(
          closing: 3 * unit,
          txns: [for (final date in _aprToSep.take(3)) _sip(date)],
        );
        final plan = _plan(scheme, stored);
        expect(plan.status, _S.blocked);
        expect(plan.issues, [
          const CasIssue(
            _C.closingMismatch,
            expectedUnits: Units(3 * unit),
            foundUnits: Units(6 * unit),
          ),
        ]);
        expect(plan.manualMatchIds, ['m1', 'm2', 'm3']);
        expect(plan.toCreate, isEmpty);
        expect(plan.prices, isEmpty);
      },
    );

    test('a full-history CAS over a derived opening is closingMismatch', () {
      final stored = _known([
        storedTxn(
          's0',
          '2026-03-31',
          _T.opening,
          units: 10 * unit,
          source: TxnSource.cas,
        ),
        _casSip('s1', '2026-05-05'),
      ], openedOn: '2026-03-31');
      final scheme = casScheme(
        closing: 11 * unit,
        txns: [
          casRow('2025-01-10', _T.buy, units: 10 * unit, amount: 50000),
          _sip('2026-05-05'),
        ],
      );
      final plan = _plan(scheme, stored, start: '2020-01-01');
      expect(plan.issues, [
        const CasIssue(
          _C.closingMismatch,
          expectedUnits: Units(11 * unit),
          foundUnits: Units(21 * unit),
        ),
      ]);
    });
  });

  group('re-import after a first import with opening > 0', () {
    // First partial CAS: opening 12.5, a row on periodStart and two later.
    ParsedCasScheme firstScheme({bool october = false}) => casScheme(
      opening: 12500000,
      closing: october ? 16500000 : 15500000,
      txns: [
        _sip(synStart, line: 1),
        _sip('2026-05-05', line: 2),
        _sip('2026-06-05', line: 3),
        if (october) _sip('2026-10-05', line: 4),
      ],
    );

    CasStoredState firstImport() {
      final plan = _plan(firstScheme(), emptyStored);
      expect(plan.status, _S.ready);
      expect(plan.toCreate, hasLength(4));
      return _persist(plan);
    }

    test('the identical CAS again is nothingToDo', () {
      final plan = _plan(firstScheme(), firstImport());
      expect(plan.issues, isEmpty);
      expect(plan.status, _S.nothingToDo);
      expect(plan.toCreate, isEmpty);
      expect(plan.duplicatesSkipped, 3);
    });

    test('an overlapping FY-to-date CAS plans only the October row', () {
      final plan = _plan(
        firstScheme(october: true),
        firstImport(),
        end: '2026-10-31',
      );
      expect(plan.issues, isEmpty);
      expect(plan.status, _S.ready);
      expect(plan.toCreate.map((r) => r.sourceLine), [4]);
      expect(plan.duplicatesSkipped, 3);
    });

    test('an earlier CAS ending on periodStart − 1 is closingMismatch', () {
      final first = _plan(
        casScheme(opening: 12500000, closing: 12500000),
        emptyStored,
      );
      expect(first.status, _S.ready);
      expect(first.toCreate.single.date, d('2026-03-31'));
      final earlier = casScheme(
        closing: 12500000,
        txns: [casRow('2025-06-10', _T.buy, units: 12500000, amount: 62500)],
      );
      final plan = _plan(
        earlier,
        _persist(first),
        start: '2025-04-01',
        end: '2026-03-31',
      );
      expect(plan.issues, [
        const CasIssue(
          _C.closingMismatch,
          expectedUnits: Units(12500000),
          foundUnits: Units(25000000),
        ),
      ]);
    });
  });

  group('later records', () {
    test('a stored cas row after periodEnd blocks new unit rows', () {
      final stored = _known([_casSip('s1', '2026-10-05')]);
      final scheme = casScheme(closing: unit, txns: [_sip('2026-04-05')]);
      final plan = _plan(scheme, stored);
      expect(plan.issues, [const CasIssue(_C.laterStatementExists)]);
      expect(plan.holdingId, 'h1');
    });

    test('a stored cas row after periodEnd blocks even a lone dividend payout (D-060 a)', () {
      final stored = _known(
        [_casSip('s1', '2026-10-05')],
        periodEnds: {'b1': d('2026-10-31')},
      );
      final scheme = casScheme(
        closing: 0,
        txns: [casRow('2026-05-01', _T.dividendPayout, amount: 500)],
      );
      final plan = _plan(scheme, stored);
      expect(plan.status, _S.blocked);
      expect(plan.issues, [const CasIssue(_C.periodEndBeforeCommittedBatch)]);
    });

    test('a manual opening after periodEnd is laterOpeningExists', () {
      final stored = _known([
        storedTxn('m1', '2026-10-01', _T.opening, units: 5 * unit),
      ]);
      final scheme = casScheme(closing: unit, txns: [_sip('2026-04-05')]);
      final plan = _plan(scheme, stored);
      expect(plan.issues, [const CasIssue(_C.laterOpeningExists)]);
    });

    test('a manual sip after periodEnd does not block', () {
      final stored = _known([_manualSip('m1', '2026-10-05')]);
      final scheme = casScheme(closing: unit, txns: [_sip('2026-04-05')]);
      expect(_plan(scheme, stored).status, _S.ready);
    });
  });

  group('record rules on the projected set', () {
    test('a CAS row before a manual holding opened is dateBeforeOpened', () {
      final stored = _known(const [], openedOn: '2026-06-01');
      final scheme = casScheme(closing: unit, txns: [_sip('2026-05-05')]);
      final plan = _plan(scheme, stored);
      expect(plan.issues, [
        CasIssue(
          _C.recordRule,
          recordProblem: InvestmentProblem.dateBeforeOpened,
          date: d('2026-05-05'),
        ),
      ]);
      expect(plan.toCreate, isEmpty);
    });

    test('units beyond 64 bits inside the record rules block, never throw', () {
      const huge = 9000000000000000000;
      final scheme = casScheme(
        closing: 0,
        txns: [
          casRow('2026-05-01', _T.sell, units: huge, amount: 100),
          casRow('2026-05-01', _T.sell, units: huge, amount: 100),
          casRow('2026-05-02', _T.buy, units: huge, amount: 100),
          casRow('2026-05-02', _T.buy, units: huge, amount: 100),
        ],
      );
      final plan = _plan(scheme, emptyStored);
      expect(plan.status, _S.blocked);
      expect(plan.issues, [const CasIssue(_C.recordRule)]);
    });

    test('stored valuations take part in the record rules', () {
      final stored = CasStoredState(
        instruments: [storedInstrument()],
        holdings: [
          storedRecords(
            storedHolding(),
            valuations: [
              Valuation(
                id: 'v1',
                holdingId: 'h1',
                date: d('2026-05-01'),
                value: const Money(100),
              ),
            ],
          ),
        ],
        committedCasPeriodEnds: const {},
      );
      final scheme = casScheme(closing: unit, txns: [_sip('2026-04-05')]);
      expect(_plan(scheme, stored).issues, [
        const CasIssue(
          _C.recordRule,
          recordProblem: InvestmentProblem.valuationNotManual,
        ),
      ]);
    });

    test('periodStart == 0001-01-01 never throws RangeError', () {
      // Zero opening on 0001-01-01: ready without calling addDays(-1).
      final zeroOpen = casOne(
        casScheme(opening: 0, closing: unit, txns: [_sip('0001-01-01')]),
        start: '0001-01-01',
        end: '0001-01-31',
      );
      final readyPlan = planCasImport(zeroOpen, emptyStored).schemes.single;
      expect(readyPlan.status, _S.ready);
      expect(readyPlan.newHoldingOpenedOn, d('0001-01-01'));
      expect(readyPlan.toCreate, hasLength(1));

      // Existing holding with zero opening on 0001-01-01: prior units are 0.
      final stored = _known(const [], openedOn: '0001-01-01');
      final existingReady = planCasImport(zeroOpen, stored).schemes.single;
      expect(existingReady.status, _S.ready);

      // Positive opening on 0001-01-01: cannot precede 0001-01-01 → continuityGap.
      final posOpen = casOne(
        casScheme(opening: unit, closing: unit, txns: const []),
        start: '0001-01-01',
        end: '0001-01-31',
      );
      for (final state in [emptyStored, stored]) {
        final blocked = planCasImport(posOpen, state).schemes.single;
        expect(blocked.status, _S.blocked);
        expect(blocked.issues, [
          const CasIssue(
            _C.continuityGap,
            expectedUnits: Units(unit),
            foundUnits: Units.zero,
          ),
        ]);
      }
    });
  });
}
