import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/cas_gates.dart';
import 'package:expense_manager/features/investments/domain/cas_models.dart';
import 'package:expense_manager/features/investments/domain/cas_plan.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_cas.dart';

typedef _T = InvestmentTxnType;
typedef _C = CasIssueCode;
typedef _S = CasSchemeStatus;

/// A valid scheme: opening 0, one 1-unit SIP of ₹50.00 on 2026-05-10.
ParsedCasScheme _sipScheme({
  String name = synSchemeName,
  String? isin = synIsin,
}) => casScheme(
  name: name,
  isin: isin,
  closing: unit,
  txns: [casRow('2026-05-10', _T.sip, units: unit, amount: 5000)],
);

CasSchemePlan _planOne(
  CasStoredState stored, {
  String? isin = synIsin,
  String folio = synFolio,
  String name = synSchemeName,
}) => planCasImport(
  casOne(
    _sipScheme(isin: isin, name: name),
    folio: folio,
  ),
  stored,
).schemes.single;

CasStoredState _stored({
  List<Instrument> instruments = const [],
  List<CasHoldingRecords> holdings = const [],
}) => CasStoredState(
  instruments: instruments,
  holdings: holdings,
  committedCasPeriodEnds: const {},
);

void main() {
  group('mapping', () {
    test('an unknown ISIN plans a new instrument and holding', () {
      final plan = _planOne(emptyStored);
      expect(plan.status, _S.ready);
      expect(plan.instrumentId, isNull);
      expect(plan.holdingId, isNull);
      expect(plan.newHoldingOpenedOn, d('2026-05-10'));
      expect(plan.isin, synIsin);
      expect(plan.folio, synFolio);
      expect(plan.schemeName, synSchemeName);
    });

    test('a known ISIN with an unknown folio plans a new holding', () {
      final stored = _stored(
        instruments: [storedInstrument()],
        holdings: [storedRecords(storedHolding(accountRef: synFolio2))],
      );
      final plan = _planOne(stored);
      expect(plan.status, _S.ready);
      expect(plan.instrumentId, 'i1');
      expect(plan.holdingId, isNull);
      expect(plan.newHoldingOpenedOn, d('2026-05-10'));
    });

    test('a known ISIN and folio map to both ids', () {
      final stored = _stored(
        instruments: [storedInstrument()],
        holdings: [storedRecords(storedHolding())],
      );
      final plan = _planOne(stored);
      expect(plan.status, _S.ready);
      expect(plan.instrumentId, 'i1');
      expect(plan.holdingId, 'h1');
      expect(plan.newHoldingOpenedOn, isNull);
    });

    test('the file folio is trimmed before matching', () {
      final stored = _stored(
        instruments: [storedInstrument()],
        holdings: [storedRecords(storedHolding(accountRef: '123'))],
      );
      final plan = _planOne(stored, folio: '  123  ');
      expect(plan.holdingId, 'h1');
      expect(plan.folio, '123');
    });

    test('never folio-only: an unknown ISIN on a known folio is new', () {
      final stored = _stored(
        instruments: [storedInstrument(isin: synIsin2)],
        holdings: [storedRecords(storedHolding())],
      );
      final plan = _planOne(stored);
      expect(plan.status, _S.ready);
      expect(plan.instrumentId, isNull);
      expect(plan.holdingId, isNull);
    });

    test('never by name: an instrument without an ISIN is not matched', () {
      final stored = _stored(
        instruments: [storedInstrument(isin: null)],
        holdings: [storedRecords(storedHolding())],
      );
      final plan = _planOne(stored);
      expect(plan.instrumentId, isNull);
      expect(plan.holdingId, isNull);
    });

    test('a missing or blank ISIN is missingIsin', () {
      final none = _planOne(emptyStored, isin: null);
      final blank = _planOne(emptyStored, isin: '   ');
      for (final plan in [none, blank]) {
        expect(plan.status, _S.blocked);
        expect(plan.issues, [const CasIssue(_C.missingIsin)]);
        expect(plan.isin, isNull);
      }
    });

    test('a lowercase ISIN is invalidIsin', () {
      final plan = _planOne(emptyStored, isin: 'inf000s01ab2');
      expect(plan.issues, [const CasIssue(_C.invalidIsin)]);
    });

    test('an ISIN with spaces around it is trimmed and accepted', () {
      final plan = _planOne(emptyStored, isin: ' $synIsin ');
      expect(plan.status, _S.ready);
      expect(plan.isin, synIsin);
    });

    test('a 41-rune or blank folio is invalidFolio; 40 runes is fine', () {
      expect(_planOne(emptyStored, folio: '9' * 41).issues, [
        const CasIssue(_C.invalidFolio),
      ]);
      expect(_planOne(emptyStored, folio: '   ').issues, [
        const CasIssue(_C.invalidFolio),
      ]);
      expect(_planOne(emptyStored, folio: '9' * 40).status, _S.ready);
    });

    test('a blank scheme name is blankSchemeName', () {
      expect(_planOne(emptyStored, name: '  ').issues, [
        const CasIssue(_C.blankSchemeName),
      ]);
    });

    test(
      'a duplicate (folio, ISIN) anywhere in the file blocks all of them',
      () {
        final cas = casFile([
          casFolio([_sipScheme()]),
          casFolio([_sipScheme(isin: synIsin2)], folio: synFolio2),
          casFolio([_sipScheme(isin: ' $synIsin')], folio: ' $synFolio'),
        ]);
        final plan = planCasImport(cas, emptyStored);
        expect(plan.schemes.map((s) => s.status), [
          _S.blocked,
          _S.ready,
          _S.blocked,
        ]);
        expect(plan.schemes[0].issues, [const CasIssue(_C.duplicateScheme)]);
        expect(plan.schemes[2].issues, [const CasIssue(_C.duplicateScheme)]);
      },
    );

    test('a stored instrument valued by price is instrumentNotNav', () {
      final stored = _stored(
        instruments: [storedInstrument(method: ValuationMethod.price)],
      );
      final plan = _planOne(stored);
      expect(plan.issues, [const CasIssue(_C.instrumentNotNav)]);
      expect(plan.instrumentId, 'i1');
      expect(plan.toCreate, isEmpty);
    });

    test('an archived instrument without the holding is blocked', () {
      final stored = _stored(instruments: [storedInstrument(archived: true)]);
      final plan = _planOne(stored);
      expect(plan.issues, [const CasIssue(_C.instrumentArchived)]);
      expect(plan.instrumentId, 'i1');
      expect(plan.holdingId, isNull);
    });

    test('an archived instrument with the holding is not blocked', () {
      final stored = _stored(
        instruments: [storedInstrument(archived: true)],
        holdings: [storedRecords(storedHolding())],
      );
      final plan = _planOne(stored);
      expect(plan.status, _S.ready);
      expect(plan.holdingId, 'h1');
    });

    test('a blank-folio holding on the instrument blocks a new holding', () {
      final stored = _stored(
        instruments: [storedInstrument()],
        holdings: [storedRecords(storedHolding(accountRef: ''))],
      );
      final plan = _planOne(stored);
      expect(plan.issues, [const CasIssue(_C.blankFolioHoldingExists)]);
      expect(plan.instrumentId, 'i1');
      expect(plan.holdingId, isNull);
    });

    test('a blank-folio holding on another instrument does not block', () {
      final stored = _stored(
        instruments: [
          storedInstrument(),
          storedInstrument(id: 'i2', isin: synIsin2),
        ],
        holdings: [
          storedRecords(
            storedHolding(id: 'h2', instrumentId: 'i2', accountRef: ''),
          ),
        ],
      );
      expect(_planOne(stored).status, _S.ready);
    });

    test('Gate 1 issues block before mapping, all of them', () {
      final scheme = casScheme(
        isin: null,
        closing: 2 * unit,
        txns: [
          casRow('2026-03-01', _T.sip, units: unit, amount: 5000, line: 4),
        ],
      );
      final plan = planCasImport(casOne(scheme), emptyStored).schemes.single;
      expect(plan.status, _S.blocked);
      expect(plan.issues, [
        const CasIssue(_C.dateOutsidePeriod, sourceLine: 4),
        const CasIssue(
          _C.unitsDoNotReconcile,
          expectedUnits: Units(2 * unit),
          foundUnits: Units(unit),
        ),
      ]);
    });
  });

  group('partial plan', () {
    test('one blocked scheme never blocks another; counts and new ISINs', () {
      final bad = casScheme(isin: synIsin3, closing: 7);
      final empty = casScheme(name: synSchemeName2, isin: synIsin2, closing: 0);
      final cas = casFile([
        casFolio([_sipScheme(isin: synIsin2), _sipScheme(), bad]),
        casFolio([_sipScheme(), empty], folio: synFolio2),
      ]);
      final plan = planCasImport(cas, emptyStored);
      expect(plan.schemes.map((s) => (s.folioIndex, s.schemeIndex, s.status)), [
        (0, 0, _S.ready),
        (0, 1, _S.ready),
        (0, 2, _S.blocked),
        (1, 0, _S.ready),
        (1, 1, _S.nothingToDo),
      ]);
      expect(plan.readyCount, 3);
      expect(plan.blockedCount, 1);
      expect(plan.nothingToDoCount, 1);
      expect(plan.newInstrumentIsins, [synIsin, synIsin2]);
      expect(plan.periodStart, d(synStart));
      expect(plan.periodEnd, d(synEnd));
    });

    test('a known instrument is not in newInstrumentIsins', () {
      final stored = _stored(instruments: [storedInstrument()]);
      final cas = casFile([
        casFolio([_sipScheme(), _sipScheme(isin: synIsin2)]),
      ]);
      expect(planCasImport(cas, stored).newInstrumentIsins, [synIsin2]);
    });

    test('an empty file plans nothing', () {
      final plan = planCasImport(casFile([]), emptyStored);
      expect(plan.schemes, isEmpty);
      expect(plan.signature, '');
      expect(plan.newInstrumentIsins, isEmpty);
    });
  });

  group('prices', () {
    test('navDate/nav first, then row prices in file order, one per date', () {
      final scheme = casScheme(
        closing: 3 * unit,
        navDate: synEnd,
        nav: 52 * unit,
        txns: [
          casRow(
            '2026-05-10',
            _T.sip,
            units: unit,
            price: 50 * unit,
            amount: 5000,
          ),
          // Same date as the row above: its price is not repeated.
          casRow(
            '2026-05-10',
            _T.buy,
            units: unit,
            price: 50500000,
            amount: 5050,
          ),
          casRow('2026-06-10', _T.charge, amount: 10),
          casRow(
            '2026-06-11',
            _T.sell,
            units: unit,
            price: 51 * unit,
            amount: 5100,
          ),
          casRow('2026-07-01', _T.dividendReinvest, units: unit),
          // The NAV date already has a price.
          casRow(synEnd, _T.sip, units: unit, price: 51 * unit, amount: 5100),
        ],
      );
      final plan = planCasImport(casOne(scheme), emptyStored).schemes.single;
      expect(plan.status, _S.ready);
      expect(plan.prices, [
        CasPricePoint(d(synEnd), const UnitPrice(52 * unit)),
        CasPricePoint(d('2026-05-10'), const UnitPrice(50 * unit)),
        CasPricePoint(d('2026-06-11'), const UnitPrice(51 * unit)),
      ]);
    });

    test('a scheme without NAV or row prices has none', () {
      expect(_planOne(emptyStored).prices, isEmpty);
    });

    test('a blocked scheme has no prices', () {
      final scheme = casScheme(
        isin: null,
        closing: unit,
        navDate: synEnd,
        nav: 50 * unit,
        txns: [
          casRow(
            '2026-05-10',
            _T.sip,
            units: unit,
            price: 50 * unit,
            amount: 5000,
          ),
        ],
      );
      final plan = planCasImport(casOne(scheme), emptyStored).schemes.single;
      expect(plan.status, _S.blocked);
      expect(plan.prices, isEmpty);
    });
  });

  group('signature', () {
    ParsedCas file() => casFile([
      casFolio([_sipScheme(), _sipScheme(isin: null)]),
    ]);

    test('has the documented shape', () {
      expect(
        planCasImport(file(), emptyStored).signature,
        '0:0:ready:-:-:1:0:|0:1:blocked:-:-:0:0:missingIsin',
      );
    });

    test('identical inputs give identical text', () {
      final stored = _stored(
        instruments: [storedInstrument()],
        holdings: [storedRecords(storedHolding())],
      );
      expect(
        planCasImport(file(), stored).signature,
        planCasImport(file(), stored).signature,
      );
      expect(
        planCasImport(file(), stored).signature,
        '0:0:ready:i1:h1:1:0:|0:1:blocked:-:-:0:0:missingIsin',
      );
    });

    test('a stored manual row that changes a status changes it', () {
      final before = _stored(
        instruments: [storedInstrument()],
        holdings: [storedRecords(storedHolding())],
      );
      final after = _stored(
        instruments: [storedInstrument()],
        holdings: [
          storedRecords(
            storedHolding(),
            txns: [
              storedTxn('m1', '2026-05-10', _T.sip, units: unit, amount: 5000),
            ],
          ),
        ],
      );
      final a = planCasImport(file(), before);
      final b = planCasImport(file(), after);
      expect(b.schemes.first.status, _S.blocked);
      expect(b.signature, isNot(a.signature));
      expect(b.signature, startsWith('0:0:blocked:i1:h1:0:0:closingMismatch|'));
    });

    test('contains no folio, ISIN, name or figure', () {
      final scheme = casScheme(
        opening: 12345678,
        closing: 12345678 + unit,
        txns: [casRow('2026-05-10', _T.sip, units: unit, amount: 98765)],
      );
      final signature = planCasImport(casOne(scheme), emptyStored).signature;
      for (final secret in [
        synFolio,
        synIsin,
        synSchemeName,
        '12345678',
        '12.345678',
        '98765',
        '987.65',
        '2026',
      ]) {
        expect(signature, isNot(contains(secret)));
      }
    });
  });

  group('privacy', () {
    test('CasSchemePlan.toString prints the status only', () {
      final plan = _planOne(emptyStored);
      expect(plan.toString(), 'CasSchemePlan(ready)');
      for (final secret in [synFolio, synIsin, synSchemeName, synRawText]) {
        expect(plan.toString(), isNot(contains(secret)));
      }
    });
  });
}
