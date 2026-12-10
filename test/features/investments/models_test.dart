import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _P = InvestmentProblem;

LocalDate _d(String iso) => LocalDate.parse(iso);

Matcher _fails(
  InvestmentProblem problem, {
  TxnShapeProblem? shape,
  HoldingTermsProblem? terms,
  String? date,
}) => throwsA(
  isA<InvestmentException>()
      .having((e) => e.problem, 'problem', problem)
      .having((e) => e.shape, 'shape', shape)
      .having((e) => e.terms, 'terms', terms)
      .having((e) => e.date, 'date', date == null ? isNull : _d(date))
      .having((e) => e.units, 'units', isNull),
);

InstrumentCategory _category({String id = 'c1', String name = 'Funds'}) =>
    InstrumentCategory(id: id, name: name, assetClass: AssetClass.equity);

Instrument _instrument({
  String id = 'i1',
  String categoryId = 'c1',
  String name = 'Fund',
  String? isin,
  String? amfiCode,
  String? symbol,
}) => Instrument(
  id: id,
  categoryId: categoryId,
  name: name,
  isin: isin,
  amfiCode: amfiCode,
  symbol: symbol,
  valuationMethod: ValuationMethod.nav,
);

Holding _holding({
  String id = 'h1',
  String instrumentId = 'i1',
  String accountRef = '',
  String openedOn = '2024-01-10',
  String? closedOn,
  int? rateBp,
  Compounding? compounding,
  FdPayout? payout,
  String? maturityDate,
}) => Holding(
  id: id,
  instrumentId: instrumentId,
  accountRef: accountRef,
  openedOn: _d(openedOn),
  closedOn: closedOn == null ? null : _d(closedOn),
  rateBp: rateBp,
  compounding: compounding,
  payout: payout,
  maturityDate: maturityDate == null ? null : _d(maturityDate),
);

InvestmentTxn _txn({
  String id = 't1',
  String holdingId = 'h1',
  String date = '2024-02-29',
  InvestmentTxnType type = InvestmentTxnType.buy,
  Units? units,
  UnitPrice? price,
  Money? amount,
  TxnSource source = TxnSource.manual,
  String? casBatchId,
  String? ledgerEntryId,
}) => InvestmentTxn(
  id: id,
  holdingId: holdingId,
  date: _d(date),
  type: type,
  units: units,
  price: price,
  amount: amount,
  source: source,
  casBatchId: casBatchId,
  ledgerEntryId: ledgerEntryId,
);

void main() {
  group('ids', () {
    test('blank ids and foreign ids → blankId', () {
      expect(() => _category(id: '  '), _fails(_P.blankId));
      expect(() => _instrument(id: ''), _fails(_P.blankId));
      expect(() => _instrument(categoryId: ' '), _fails(_P.blankId));
      expect(() => _holding(id: ''), _fails(_P.blankId));
      expect(() => _holding(instrumentId: '\t'), _fails(_P.blankId));
      expect(() => _txn(id: ''), _fails(_P.blankId));
      expect(() => _txn(holdingId: ' '), _fails(_P.blankId));
      expect(
        () => Valuation(
          id: '',
          holdingId: 'h1',
          date: _d('2024-01-01'),
          value: Money.zero,
        ),
        _fails(_P.blankId),
      );
      expect(
        () => Valuation(
          id: 'v',
          holdingId: ' ',
          date: _d('2024-01-01'),
          value: Money.zero,
        ),
        _fails(_P.blankId),
      );
    });
  });

  group('names', () {
    test('trimmed; blank → blankName', () {
      expect(_category(name: '  Fund  ').name, 'Fund');
      expect(_instrument(name: '  Fund  ').name, 'Fund');
      expect(() => _category(name: '   '), _fails(_P.blankName));
      expect(() => _instrument(name: '   '), _fails(_P.blankName));
    });

    test('category keeps asset class and archived', () {
      final c = InstrumentCategory(
        id: 'c',
        name: 'Gold',
        assetClass: AssetClass.gold,
        archived: true,
      );
      expect(c.assetClass, AssetClass.gold);
      expect(c.archived, isTrue);
    });
  });

  group('instrument codes', () {
    test('ISIN shape', () {
      expect(_instrument(isin: 'INF000S01011').isin, 'INF000S01011');
      for (final bad in [
        'inf000s01011',
        ' INF000S01011',
        'INF000S0101A',
        'INF000S0101',
        'INF000S010111',
      ]) {
        expect(
          () => _instrument(isin: bad),
          _fails(_P.invalidIsin),
          reason: bad,
        );
      }
    });

    test('AMFI code: 1–10 ASCII digits', () {
      expect(_instrument(amfiCode: '1').amfiCode, '1');
      expect(_instrument(amfiCode: '1234567890').amfiCode, '1234567890');
      for (final bad in ['', '12a', '١٢', '12345678901']) {
        expect(
          () => _instrument(amfiCode: bad),
          _fails(_P.invalidAmfiCode),
          reason: bad,
        );
      }
    });

    test('symbol: non-empty and trimmed', () {
      expect(_instrument(symbol: 'SYNTH').symbol, 'SYNTH');
      expect(() => _instrument(symbol: ''), _fails(_P.invalidSymbol));
      expect(() => _instrument(symbol: ' X'), _fails(_P.invalidSymbol));
    });
  });

  group('holding', () {
    test('accountRef: trimmed, at most 40 runes', () {
      expect(_holding(accountRef: '').accountRef, '');
      final forty = '${'9' * 38}é😀';
      expect(forty.runes.length, 40);
      expect(_holding(accountRef: forty).accountRef, forty);
      expect(
        () => _holding(accountRef: '${'9' * 39}é😀'),
        _fails(_P.invalidAccountRef),
      );
      expect(() => _holding(accountRef: ' 12'), _fails(_P.invalidAccountRef));
    });

    test('closedOn on openedOn ok; a day before → closedBeforeOpened', () {
      expect(_holding(closedOn: '2024-01-10').closedOn, _d('2024-01-10'));
      expect(
        () => _holding(closedOn: '2024-01-09'),
        _fails(_P.closedBeforeOpened),
      );
    });

    test('maturity must be after openedOn; alone (no terms) ok', () {
      expect(
        () => _holding(maturityDate: '2024-01-10'),
        _fails(_P.maturityNotAfterOpened),
      );
      final h = _holding(maturityDate: '2024-01-11');
      expect(h.maturityDate, _d('2024-01-11'));
      expect(h.hasTerms, isFalse);
    });

    test('terms: all or none, rate 1..10000', () {
      expect(
        () => _holding(rateBp: 700),
        _fails(_P.invalidTerms, terms: HoldingTermsProblem.partialTerms),
      );
      for (final rate in [0, 10001]) {
        expect(
          () => _holding(
            rateBp: rate,
            compounding: Compounding.none,
            payout: FdPayout.payout,
          ),
          _fails(_P.invalidTerms, terms: HoldingTermsProblem.rateOutOfRange),
          reason: '$rate',
        );
      }
      for (final rate in [1, 10000]) {
        final h = _holding(
          rateBp: rate,
          compounding: Compounding.quarterly,
          payout: FdPayout.cumulative,
        );
        expect(h.hasTerms, isTrue);
      }
    });

    test('maskedAccountRef', () {
      expect(_holding(accountRef: '').maskedAccountRef, '');
      expect(_holding(accountRef: '1234').maskedAccountRef, '1234');
      expect(_holding(accountRef: '12345').maskedAccountRef, '••••2345');
      expect(
        _holding(accountRef: 'SYN-FOLIO-0001234').maskedAccountRef,
        '••••1234',
      );
      expect(_holding(accountRef: 'AB😀CDE').maskedAccountRef, '••••😀CDE');
    });
  });

  group('transaction', () {
    test('units zero or negative → unitsNotPositive with date', () {
      for (final u in [Units.zero, const Units(-1)]) {
        expect(
          () => _txn(units: u, amount: Money.zero),
          _fails(
            _P.invalidTxnShape,
            shape: TxnShapeProblem.unitsNotPositive,
            date: '2024-02-29',
          ),
        );
      }
    });

    test(
      'price 0 → priceNotPositive; price without units → priceNotAllowed',
      () {
        expect(
          () => _txn(units: const Units(1), price: const UnitPrice(0)),
          _fails(
            _P.invalidTxnShape,
            shape: TxnShapeProblem.priceNotPositive,
            date: '2024-02-29',
          ),
        );
        expect(
          () => _txn(price: const UnitPrice(5)),
          _fails(
            _P.invalidTxnShape,
            shape: TxnShapeProblem.priceNotAllowed,
            date: '2024-02-29',
          ),
        );
      },
    );

    test('amount −1 paisa → amountNegative', () {
      expect(
        () => _txn(date: '2024-03-31', amount: const Money(-1)),
        _fails(
          _P.invalidTxnShape,
          shape: TxnShapeProblem.amountNegative,
          date: '2024-03-31',
        ),
      );
      expect(_txn(amount: Money.zero).amount, Money.zero);
    });

    test('source and CAS batch', () {
      expect(() => _txn(source: TxnSource.cas), _fails(_P.invalidSource));
      expect(() => _txn(casBatchId: 'b1'), _fails(_P.invalidSource));
      expect(
        () => _txn(source: TxnSource.cas, casBatchId: '  '),
        _fails(_P.blankId),
      );
      expect(_txn(source: TxnSource.cas, casBatchId: 'b1').casBatchId, 'b1');
    });

    test('blank ledgerEntryId → blankId', () {
      expect(() => _txn(ledgerEntryId: ' '), _fails(_P.blankId));
      expect(_txn(ledgerEntryId: 'le1').ledgerEntryId, 'le1');
    });

    test('note is stored as given', () {
      final t = InvestmentTxn(
        id: 't',
        holdingId: 'h',
        date: _d('2024-01-01'),
        type: InvestmentTxnType.charge,
        amount: const Money(1),
        source: TxnSource.manual,
        note: '  spaced  ',
      );
      expect(t.note, '  spaced  ');
    });
  });

  group('valuation', () {
    test('−1 paisa → negativeValue; 0 ok', () {
      expect(
        () => Valuation(
          id: 'v',
          holdingId: 'h',
          date: _d('2024-01-01'),
          value: const Money(-1),
        ),
        _fails(_P.negativeValue),
      );
      final v = Valuation(
        id: 'v',
        holdingId: 'h',
        date: _d('2024-01-01'),
        value: Money.zero,
      );
      expect(v.value, Money.zero);
      expect(v.note, '');
    });
  });

  group('InvestmentException.toString', () {
    test('codes only, never the date or units', () {
      final e = InvestmentException(
        InvestmentProblem.unitsNegative,
        date: _d('2024-03-31'),
        units: const Units(-10000000),
      );
      final text = e.toString();
      expect(text, 'InvestmentException(unitsNegative)');
      expect(text, isNot(contains('2024')));
      expect(text, isNot(contains('10000000')));
      expect(text, isNot(contains('-10')));
    });

    test('shape and terms names are included', () {
      expect(
        InvestmentException(
          InvestmentProblem.invalidTxnShape,
          shape: TxnShapeProblem.amountNegative,
          date: _d('2024-03-31'),
        ).toString(),
        'InvestmentException(invalidTxnShape, amountNegative)',
      );
      expect(
        const InvestmentException(
          InvestmentProblem.invalidTerms,
          terms: HoldingTermsProblem.partialTerms,
        ).toString(),
        'InvestmentException(invalidTerms, partialTerms)',
      );
    });
  });
}
