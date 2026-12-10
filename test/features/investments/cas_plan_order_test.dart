import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/cas_plan.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

/// TASK-091 (D-060 a): Gate 2 step 5b, commit order = periodEnd order.

typedef _T = InvestmentTxnType;
typedef _C = CasIssueCode;
typedef _S = CasSchemeStatus;

const String _end = '2026-08-31';

/// A 1-unit SIP of ₹50.00 (no printed price) on [date].
ParsedCasTxn _sip(String date, {int line = 10}) =>
    casRow(date, _T.sip, units: unit, amount: 5000, line: line);

/// A stored `cas` SIP (1 unit, ₹50.00, no price) of batch [batchId].
InvestmentTxn _casSip(String id, String date, {String batchId = 'b1'}) =>
    InvestmentTxn(
      id: id,
      holdingId: 'h1',
      date: d(date),
      type: _T.sip,
      units: const Units(unit),
      amount: const Money(5000),
      source: TxnSource.cas,
      casBatchId: batchId,
    );

/// The base stored cas rows of batch b1: SIPs on 05-10 and 07-10.
List<InvestmentTxn> _baseRows() => [
  _casSip('s1', '2026-05-10'),
  _casSip('s2', '2026-07-10'),
];

/// Instrument `i1`, holding `h1` on [synFolio] opened 2026-03-31, with [txns].
CasStoredState _stored(
  List<InvestmentTxn> txns,
  Map<String, LocalDate> periodEnds,
) => CasStoredState(
  instruments: [storedInstrument()],
  holdings: [storedRecords(storedHolding(openedOn: '2026-03-31'), txns: txns)],
  committedCasPeriodEnds: periodEnds,
);

/// The base file scheme: opening 0, SIPs on 05-10, 06-10, 07-10, closing 3.
ParsedCasScheme _baseScheme({String isin = synIsin}) => casScheme(
  isin: isin,
  name: isin == synIsin ? synSchemeName : synSchemeName2,
  closing: 3 * unit,
  txns: [
    _sip('2026-05-10', line: 11),
    _sip('2026-06-10', line: 12),
    _sip('2026-07-10', line: 13),
  ],
);

CasSchemePlan _plan(ParsedCasScheme scheme, CasStoredState stored) =>
    planCasImport(casOne(scheme, end: _end), stored).schemes.single;

void _expectBlockedByOrder(CasSchemePlan plan) {
  expect(plan.status, _S.blocked);
  expect(plan.issues, [const CasIssue(_C.periodEndBeforeCommittedBatch)]);
  expect(plan.toCreate, isEmpty);
  expect(plan.prices, isEmpty);
}

void _expectReadyWithJune(CasSchemePlan plan) {
  expect(plan.status, _S.ready);
  expect(plan.issues, isEmpty);
  expect(plan.toCreate.map((r) => r.date), [d('2026-06-10')]);
  expect(plan.duplicatesSkipped, 2);
}

void main() {
  group('known holding with stored cas rows', () {
    test('a committed batch ending later blocks the scheme (AF-1)', () {
      final plan = _plan(
        _baseScheme(),
        _stored(_baseRows(), {'b1': d('2026-09-30')}),
      );
      _expectBlockedByOrder(plan);
      expect(plan.holdingId, 'h1');
    });

    test('an equal periodEnd is not blocked', () {
      final plan = _plan(_baseScheme(), _stored(_baseRows(), {'b1': d(_end)}));
      _expectReadyWithJune(plan);
    });

    test('an earlier periodEnd is not blocked', () {
      final plan = _plan(
        _baseScheme(),
        _stored(_baseRows(), {'b1': d('2026-07-31')}),
      );
      _expectReadyWithJune(plan);
    });

    test('a batch that is not committed sets no bound', () {
      final plan = _plan(_baseScheme(), _stored(_baseRows(), const {}));
      _expectReadyWithJune(plan);
    });

    test('two batches on the holding: the latest periodEnd is used', () {
      final plan = _plan(
        _baseScheme(),
        _stored(
          [
            _casSip('s1', '2026-05-10'),
            _casSip('s2', '2026-07-10', batchId: 'b2'),
          ],
          {'b1': d('2026-06-30'), 'b2': d('2026-10-31')},
        ),
      );
      _expectBlockedByOrder(plan);
    });

    test('nothing to create is nothingToDo, never blocked by order', () {
      final scheme = casScheme(
        closing: 2 * unit,
        txns: [_sip('2026-05-10', line: 11), _sip('2026-07-10', line: 13)],
      );
      final plan = _plan(scheme, _stored(_baseRows(), {'b1': d('2026-09-30')}));
      expect(plan.status, _S.nothingToDo);
      expect(plan.issues, isEmpty);
      expect(plan.duplicatesSkipped, 2);
    });

    test('a lone dividend payout to create is blocked too (D-060 a)', () {
      final scheme = casScheme(
        closing: 2 * unit,
        txns: [
          _sip('2026-05-10', line: 11),
          casRow('2026-06-15', _T.dividendPayout, amount: 500, line: 12),
          _sip('2026-07-10', line: 13),
        ],
      );
      final plan = _plan(scheme, _stored(_baseRows(), {'b1': d('2026-09-30')}));
      _expectBlockedByOrder(plan);
    });

    test('an earlier issue keeps precedence: closingMismatch wins', () {
      final stored = _stored(
        [
          ..._baseRows(),
          storedTxn('m1', '2026-06-01', _T.sip, units: unit, amount: 5000),
        ],
        {'b1': d('2026-09-30')},
      );
      final plan = _plan(_baseScheme(), stored);
      expect(plan.status, _S.blocked);
      expect(plan.issues, [
        const CasIssue(
          _C.closingMismatch,
          expectedUnits: Units(3 * unit),
          foundUnits: Units(4 * unit),
        ),
      ]);
    });
  });

  group('bounds come only from the holding\'s own cas rows', () {
    test('a holding without rows ignores an unrelated later batch', () {
      final plan = _plan(
        _baseScheme(),
        _stored(const [], {'bx': d('2026-12-31')}),
      );
      expect(plan.status, _S.ready);
      expect(plan.holdingId, 'h1');
      expect(plan.toCreate, hasLength(3));
    });

    test('a new holding is never blocked by order', () {
      final plan = _plan(
        _baseScheme(isin: synIsin2),
        _stored(_baseRows(), {'b1': d('2026-12-31')}),
      );
      expect(plan.status, _S.ready);
      expect(plan.holdingId, isNull);
      expect(plan.toCreate, hasLength(3));
    });
  });

  test('only the scheme is blocked; the other scheme plans as before', () {
    final cas = casFile([
      casFolio([_baseScheme(), _baseScheme(isin: synIsin2)]),
    ], end: _end);
    final plan = planCasImport(
      cas,
      _stored(_baseRows(), {'b1': d('2026-09-30')}),
    );
    _expectBlockedByOrder(plan.schemes[0]);
    expect(plan.schemes[1].status, _S.ready);
    expect(plan.blockedCount, 1);
    expect(plan.readyCount, 1);
    expect(plan.signature, contains('periodEndBeforeCommittedBatch'));
  });

  test('the new issue prints its code only', () {
    expect(
      const CasIssue(_C.periodEndBeforeCommittedBatch).toString(),
      'CasIssue(periodEndBeforeCommittedBatch)',
    );
  });
}
