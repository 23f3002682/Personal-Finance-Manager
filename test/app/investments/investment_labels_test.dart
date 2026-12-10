import 'package:expense_manager/app/investments/investment_labels.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/link_suggestions.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:expense_manager/features/investments/domain/xirr.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('basisLabel names every basis', () {
    expect(
      {for (final b in ValueBasis.values) b: basisLabel(b)},
      {
        ValueBasis.nav: 'NAV',
        ValueBasis.price: 'market price',
        ValueBasis.manual: 'manual valuation',
        ValueBasis.accrual: 'accrual estimate',
        ValueBasis.principal: 'principal',
        ValueBasis.lastTransaction: 'last transaction',
        ValueBasis.unknown: 'unknown',
        ValueBasis.notHeld: 'not held',
      },
    );
  });

  group('investedGainLines (INV-1)', () {
    test('nothing received back: plain lines, as before', () {
      final l = investedGainLines(
        invested: const Money(100000),
        gain: const Money(20000),
        returnBp: 2000,
        paidIn: const Money(100000),
      );
      expect(l.invested, 'Invested ₹1,000.00');
      expect(l.gain, 'Gain ₹200.00 (20.00%)');
    });

    test('money received back: both lines name their base', () {
      // The walkthrough holding: 2,02,042.77 ÷ 14,99,946.25 = 13.47%.
      final l = investedGainLines(
        invested: const Money(149403000),
        gain: const Money(20204277),
        returnBp: 1347,
        paidIn: const Money(149994625),
      );
      expect(
        l.invested,
        'Net invested ₹14,94,030.00 (paid in less money received back)',
      );
      expect(l.gain, 'Gain ₹2,02,042.77 (13.47% of ₹14,99,946.25 paid in)');
    });

    test('unknown cost, unknown value, no percentage', () {
      expect(
        investedGainLines(
          invested: null,
          gain: null,
          returnBp: null,
          paidIn: null,
        ),
        (invested: 'Invested: not available (cost unknown)', gain: null),
      );
      expect(
        investedGainLines(
          invested: const Money(100000),
          gain: null,
          returnBp: null,
          paidIn: null,
        ).gain,
        isNull,
      );
      expect(
        investedGainLines(
          invested: const Money(100000),
          gain: const Money(-5000),
          returnBp: null,
          paidIn: null,
        ).gain,
        'Gain -₹50.00',
      );
    });
  });

  group('valueLine', () {
    test('not held', () {
      expect(
        valueLine(
          const HoldingValue(
            value: Money.zero,
            asOf: null,
            basis: ValueBasis.notHeld,
          ),
        ),
        'Not held',
      );
    });

    test('unknown is never an amount', () {
      final line = valueLine(
        const HoldingValue(value: null, asOf: null, basis: ValueBasis.unknown),
      );
      expect(line, 'Value unknown');
      expect(line, isNot(contains('₹')));
    });

    test('no as-of date', () {
      expect(
        valueLine(
          const HoldingValue(
            value: Money.zero,
            asOf: null,
            basis: ValueBasis.nav,
          ),
        ),
        '₹0.00 · no as-of date · NAV',
      );
    });

    test('normal', () {
      expect(
        valueLine(
          HoldingValue(
            value: const Money(120000),
            asOf: LocalDate(2026, 11, 10),
            basis: ValueBasis.nav,
          ),
        ),
        '₹1,200.00 · as of 2026-11-10 · NAV',
      );
    });
  });

  test('valueBadges: none, and all three in order', () {
    expect(
      valueBadges(
        const HoldingValue(value: null, asOf: null, basis: ValueBasis.nav),
      ),
      isEmpty,
    );
    expect(
      valueBadges(
        const HoldingValue(
          value: null,
          asOf: null,
          basis: ValueBasis.nav,
          stale: true,
          estimate: true,
          pastMaturity: true,
        ),
      ),
      ['Stale', 'Estimate', 'Maturity passed'],
    );
  });

  test('parseRateBp', () {
    expect(parseRateBp('7'), 700);
    expect(parseRateBp('7.5'), 750);
    expect(parseRateBp('7.25'), 725);
    expect(parseRateBp('0.01'), 1);
    expect(parseRateBp(' 7.25 '), 725);
    expect(parseRateBp('100'), 10000);
    expect(parseRateBp('7.255'), isNull);
    expect(parseRateBp('-1'), isNull);
    expect(parseRateBp('1,000'), isNull);
    expect(parseRateBp('abc'), isNull);
    expect(parseRateBp(''), isNull);
    expect(parseRateBp('1000'), isNull);
  });

  test('formatBp', () {
    expect(formatBp(725), '7.25%');
    expect(formatBp(-1234), '-12.34%');
    expect(formatBp(5), '0.05%');
    expect(formatBp(0), '0.00%');
    expect(formatBp(-5), '-0.05%');
  });

  test('formatUtc pads and uses UTC', () {
    expect(formatUtc(DateTime.utc(2026, 1, 2, 3, 4)), '2026-01-02 03:04 UTC');
  });

  test('feedLabel and priceText', () {
    expect(feedLabel('amfi'), 'Mutual funds (AMFI)');
    expect(feedLabel('exchange'), 'Stocks and ETFs (NSE/BSE)');
    expect(feedLabel('other'), 'other');
    expect(priceText(UnitPrice.tryParse('125')!), '₹125.00');
    expect(priceText(UnitPrice.tryParse('12.3456')!), '₹12.3456');
  });

  group('xirrLine', () {
    test('a rate, with and without the short-period note', () {
      expect(xirrLine(const XirrRate(2000, shortPeriod: false)), 'XIRR 20.00%');
      expect(
        xirrLine(const XirrRate(2000, shortPeriod: true)),
        'XIRR 20.00% (annualised; held under a year)',
      );
      expect(
        xirrLine(const XirrRate(-1234, shortPeriod: false)),
        'XIRR -12.34%',
      );
    });

    test('every reason has its own words', () {
      expect(
        {for (final r in XirrReason.values) r: xirrLine(XirrNotAvailable(r))},
        {
          XirrReason.noFlows: 'XIRR not available (no cash flows)',
          XirrReason.sameSign: 'XIRR not available (money only went one way)',
          XirrReason.singleDate: 'XIRR not available (all on one date)',
          XirrReason.costUnknown: 'XIRR not available (cost unknown)',
          XirrReason.valueUnknown: 'XIRR not available (value unknown)',
          XirrReason.notConverged:
              'XIRR not available (could not be calculated)',
        },
      );
    });
  });

  group('txnLine', () {
    InvestmentTxn txn({
      InvestmentTxnType type = InvestmentTxnType.buy,
      String? units,
      String? price,
      int? paise,
      TxnSource source = TxnSource.manual,
    }) => InvestmentTxn(
      id: 't1',
      holdingId: 'h1',
      date: LocalDate(2026, 11, 3),
      type: type,
      units: units == null ? null : Units.tryParse(units),
      price: price == null ? null : UnitPrice.tryParse(price),
      amount: paise == null ? null : Money(paise),
      source: source,
      casBatchId: source == TxnSource.cas ? 'b1' : null,
    );

    test('a nav buy with units, price and amount', () {
      expect(
        txnLine(txn(units: '10', price: '100', paise: 100000)),
        '2026-11-03 · buy · 10 units · @ ₹100.00 · ₹1,000.00',
      );
    });

    test('an opening without an amount says cost unknown', () {
      expect(
        txnLine(txn(type: InvestmentTxnType.opening, units: '5')),
        '2026-11-03 · opening · 5 units · cost unknown',
      );
    });

    test('an opening with an amount does not', () {
      expect(
        txnLine(txn(type: InvestmentTxnType.opening, units: '5', paise: 500)),
        '2026-11-03 · opening · 5 units · ₹5.00',
      );
    });

    test('an imported row is marked', () {
      expect(
        txnLine(txn(paise: 100000, source: TxnSource.cas)),
        '2026-11-03 · buy · ₹1,000.00 · imported',
      );
    });

    test('an amount-only buy', () {
      expect(txnLine(txn(paise: 5000000)), '2026-11-03 · buy · ₹50,000.00');
    });
  });

  group('termsLine', () {
    test('null without a rate', () {
      final h = Holding(
        id: 'h1',
        instrumentId: 'i1',
        accountRef: '',
        openedOn: LocalDate(2025, 11, 1),
      );
      expect(termsLine(h), isNull);
    });

    test('rate, compounding and payout', () {
      final h = Holding(
        id: 'h1',
        instrumentId: 'i1',
        accountRef: '',
        openedOn: LocalDate(2025, 11, 1),
        rateBp: 725,
        compounding: Compounding.quarterly,
        payout: FdPayout.cumulative,
      );
      expect(termsLine(h), 'Rate 7.25% · quarterly · cumulative');
    });
  });

  group('link labels', () {
    LedgerTransaction entry({
      EntryDirection direction = EntryDirection.debit,
      TransactionKind kind = TransactionKind.investment,
      String? merchant,
      String narration = 'NACH SYNTHETIC',
    }) {
      final stamp = DateTime.utc(2026, 11, 3, 9);
      return LedgerTransaction(
        id: 'e1',
        accountId: 'a1',
        date: LocalDate(2026, 11, 3),
        amount: const Money(100000),
        direction: direction,
        kind: kind,
        merchant: merchant,
        narration: narration,
        createdAt: stamp,
        updatedAt: stamp,
      );
    }

    test('directionWord covers both directions', () {
      expect(directionWord(EntryDirection.debit), 'paid');
      expect(directionWord(EntryDirection.credit), 'received');
    });

    test('holdingLabel omits empty ref and masks non-empty ref', () {
      final inst = Instrument(
        id: 'i1',
        categoryId: 'equity_mf',
        name: 'Synthetic fund',
        valuationMethod: ValuationMethod.nav,
      );
      final withoutRef = Holding(
        id: 'h1',
        instrumentId: 'i1',
        accountRef: '',
        openedOn: LocalDate(2026, 1, 1),
      );
      final withRef = Holding(
        id: 'h2',
        instrumentId: 'i1',
        accountRef: '12345678',
        openedOn: LocalDate(2026, 1, 1),
      );

      expect(holdingLabel(inst, withoutRef), 'Synthetic fund');
      final masked = holdingLabel(inst, withRef);
      expect(masked, 'Synthetic fund · ••••5678');
      expect(masked, isNot(contains('12345678')));
    });

    test('entryLine formats debit and credit', () {
      expect(
        entryLine(entry(direction: EntryDirection.debit), 'Synthetic bank'),
        '2026-11-03 · ₹1,000.00 paid · Synthetic bank',
      );
      expect(
        entryLine(
          entry(direction: EntryDirection.credit, kind: TransactionKind.income),
          'Synthetic bank',
        ),
        '2026-11-03 · ₹1,000.00 received · Synthetic bank',
      );
    });

    test(
      'entryDetail prefers merchant, falls back to narration, else null',
      () {
        expect(
          entryDetail(entry(merchant: 'Synthetic AMC', narration: 'IGNORED')),
          'Synthetic AMC',
        );
        expect(
          entryDetail(entry(merchant: null, narration: '  NACH SYNTHETIC  ')),
          'NACH SYNTHETIC',
        );
        expect(entryDetail(entry(merchant: null, narration: '   ')), isNull);
      },
    );

    test('suggestionLine formats investment and income suggestions', () {
      final investment = LinkSuggestion(
        holdingId: 'h1',
        date: LocalDate(2026, 11, 2),
        kind: TransactionKind.investment,
        txnIds: const ['t1'],
        amount: const Money(100000),
        direction: EntryDirection.debit,
        candidateEntryIds: const ['e1'],
        offeredEntryId: 'e1',
      );
      final income = LinkSuggestion(
        holdingId: 'h1',
        date: LocalDate(2026, 11, 2),
        kind: TransactionKind.income,
        txnIds: const ['t2'],
        amount: const Money(25000),
        direction: EntryDirection.credit,
        candidateEntryIds: const ['e2'],
      );

      expect(suggestionLine(investment), '2026-11-02 · ₹1,000.00 paid');
      expect(suggestionLine(income), '2026-11-02 · ₹250.00 received · income');
    });
  });
}
