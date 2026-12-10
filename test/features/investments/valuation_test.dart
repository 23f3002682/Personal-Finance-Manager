import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/valuation.dart';
import 'package:flutter_test/flutter_test.dart';

// ------------------------------------------------------------------ helpers

const InvestmentTxnType buy = InvestmentTxnType.buy;
const InvestmentTxnType sip = InvestmentTxnType.sip;
const InvestmentTxnType sell = InvestmentTxnType.sell;
const InvestmentTxnType opening = InvestmentTxnType.opening;
const InvestmentTxnType maturity = InvestmentTxnType.maturity;
const InvestmentTxnType interest = InvestmentTxnType.interest;

LocalDate day(int y, int m, int d) => LocalDate(y, m, d);

Instrument instrumentOf(ValuationMethod method) => Instrument(
  id: 'i1',
  categoryId: 'c1',
  name: 'Synthetic',
  valuationMethod: method,
);

Holding holdingOf({
  String instrumentId = 'i1',
  LocalDate? openedOn,
  LocalDate? closedOn,
  int? rateBp,
  Compounding? compounding,
  FdPayout? payout,
  LocalDate? maturityDate,
}) => Holding(
  id: 'h1',
  instrumentId: instrumentId,
  accountRef: '',
  openedOn: openedOn ?? LocalDate(2024, 1, 1),
  closedOn: closedOn,
  rateBp: rateBp,
  compounding: compounding,
  payout: payout,
  maturityDate: maturityDate,
);

/// [amount] in paise; [units] and [price] as decimal text.
InvestmentTxn txn(
  String id,
  LocalDate date,
  InvestmentTxnType type, {
  String? units,
  String? price,
  int? amount,
}) => InvestmentTxn(
  id: id,
  holdingId: 'h1',
  date: date,
  type: type,
  units: units == null ? null : Units.tryParse(units),
  price: price == null ? null : UnitPrice.tryParse(price),
  amount: amount == null ? null : Money(amount),
  source: TxnSource.manual,
);

Valuation valuationOf(String id, LocalDate date, int paise) =>
    Valuation(id: id, holdingId: 'h1', date: date, value: Money(paise));

PricePoint pricePoint(
  LocalDate date,
  String price, {
  String instrumentId = 'i1',
}) => PricePoint(
  instrumentId: instrumentId,
  date: date,
  price: UnitPrice.tryParse(price)!,
);

Matcher argumentError(String message) =>
    throwsA(isA<ArgumentError>().having((e) => e.message, 'message', message));

// Rupees → paise.
int rs(int rupees) => rupees * 100;

void main() {
  group('businessDaysAfter', () {
    final fri = LocalDate(2024, 3, 1);
    test('Fri → Sun is 0', () {
      expect(businessDaysAfter(fri, LocalDate(2024, 3, 3)), 0);
    });
    test('Fri → next Fri is 5', () {
      expect(businessDaysAfter(fri, LocalDate(2024, 3, 8)), 5);
    });
    test('Fri → Mon after next is 6', () {
      expect(businessDaysAfter(fri, LocalDate(2024, 3, 11)), 6);
    });
    test('same date is 0', () {
      expect(businessDaysAfter(fri, fri), 0);
    });
    test('to before from is 0', () {
      expect(businessDaysAfter(fri, LocalDate(2024, 2, 20)), 0);
    });
    test('long spans count whole weeks', () {
      // Mon 2024-03-04 → Mon 2024-04-01: four weeks.
      expect(
        businessDaysAfter(LocalDate(2024, 3, 4), LocalDate(2024, 4, 1)),
        20,
      );
    });
  });

  group('argument checks', () {
    final i = instrumentOf(ValuationMethod.nav);
    final h = holdingOf();
    test('price for another instrument', () {
      expect(
        () => valueOn(
          date: day(2024, 3, 8),
          instrument: i,
          holding: h,
          txns: const [],
          valuations: const [],
          price: pricePoint(day(2024, 3, 1), '10', instrumentId: 'other'),
        ),
        argumentError('Price is for another instrument.'),
      );
    });
    test('price after the valuation date', () {
      expect(
        () => valueOn(
          date: day(2024, 3, 8),
          instrument: i,
          holding: h,
          txns: const [],
          valuations: const [],
          price: pricePoint(day(2024, 3, 9), '10'),
        ),
        argumentError('Price is after the valuation date.'),
      );
    });
    test('holding of another instrument', () {
      expect(
        () => valueOn(
          date: day(2024, 3, 8),
          instrument: i,
          holding: holdingOf(instrumentId: 'other'),
          txns: const [],
          valuations: const [],
        ),
        argumentError('Holding is for another instrument.'),
      );
    });
  });

  group('not held', () {
    final i = instrumentOf(ValuationMethod.principal);
    final h = holdingOf(closedOn: day(2024, 6, 1));
    final txns = [txn('t1', day(2024, 1, 1), opening, amount: 100000)];
    HoldingValue at(LocalDate d) => valueOn(
      date: d,
      instrument: i,
      holding: h,
      txns: txns,
      valuations: const [],
    );

    test('before openedOn → 0, notHeld, no asOf', () {
      final v = at(day(2023, 12, 31));
      expect(v.value, Money.zero);
      expect(v.asOf, isNull);
      expect(v.basis, ValueBasis.notHeld);
    });
    test('on closedOn → 0, notHeld', () {
      final v = at(day(2024, 6, 1));
      expect(v.value, Money.zero);
      expect(v.basis, ValueBasis.notHeld);
    });
    test('the day before closedOn → normal value', () {
      final v = at(day(2024, 5, 31));
      expect(v.value, const Money(100000));
      expect(v.basis, ValueBasis.principal);
    });
  });

  group('nav / price', () {
    final nav = instrumentOf(ValuationMethod.nav);
    final stock = instrumentOf(ValuationMethod.price);
    final h = holdingOf();
    final bought = [
      txn('t1', day(2024, 1, 2), buy, units: '12.345', amount: 50000),
    ];
    HoldingValue at(
      LocalDate d, {
      Instrument? instrument,
      List<InvestmentTxn>? txns,
      PricePoint? price,
    }) => valueOn(
      date: d,
      instrument: instrument ?? nav,
      holding: h,
      txns: txns ?? bought,
      valuations: const [],
      price: price,
    );

    test('units × price, asOf the price date, basis nav', () {
      final v = at(
        day(2024, 3, 8),
        price: pricePoint(day(2024, 3, 1), '48.1234'),
      );
      expect(v.value, const Money(59408));
      expect(v.asOf, day(2024, 3, 1));
      expect(v.basis, ValueBasis.nav);
      expect(v.stale, isFalse);
      expect(v.estimate, isFalse);
      expect(v.pastMaturity, isFalse);
    });
    test('price method gives basis price', () {
      final v = at(
        day(2024, 3, 8),
        instrument: stock,
        price: pricePoint(day(2024, 3, 8), '48.1234'),
      );
      expect(v.value, const Money(59408));
      expect(v.basis, ValueBasis.price);
    });
    test('price exactly 5 business days old is not stale', () {
      final v = at(day(2024, 3, 8), price: pricePoint(day(2024, 3, 1), '10'));
      expect(v.stale, isFalse);
    });
    test('price 6 business days old is stale', () {
      final v = at(day(2024, 3, 11), price: pricePoint(day(2024, 3, 1), '10'));
      expect(v.stale, isTrue);
      expect(v.basis, ValueBasis.nav);
    });
    test('units zero (all sold) and no price → 0, not unknown', () {
      final v = at(
        day(2024, 3, 8),
        txns: [
          ...bought,
          txn('t2', day(2024, 2, 1), sell, units: '12.345', amount: 60000),
        ],
      );
      expect(v.value, Money.zero);
      expect(v.asOf, isNull);
      expect(v.basis, ValueBasis.nav);
      expect(v.stale, isFalse);
    });
    test('units zero with a price → 0, asOf the price date', () {
      final v = at(
        day(2024, 3, 8),
        txns: const [],
        price: pricePoint(day(2024, 3, 1), '10'),
      );
      expect(v.value, Money.zero);
      expect(v.asOf, day(2024, 3, 1));
    });
    test('no price → latest priced transaction, lastTransaction, stale', () {
      final v = at(
        day(2024, 3, 8),
        txns: [
          txn('t1', day(2024, 1, 2), buy, units: '10', price: '40', amount: 1),
          txn('t2', day(2024, 2, 1), buy, units: '2', price: '50', amount: 1),
          txn('t3', day(2024, 2, 5), opening, units: '1'),
        ],
      );
      // 13 units × ₹50 (t2: t3 has no price).
      expect(v.value, const Money(65000));
      expect(v.asOf, day(2024, 2, 1));
      expect(v.basis, ValueBasis.lastTransaction);
      expect(v.stale, isTrue);
    });
    test('fallback ties on the same date go to the larger id', () {
      final v = at(
        day(2024, 3, 8),
        txns: [
          txn('t9', day(2024, 2, 1), buy, units: '1', price: '30', amount: 1),
          txn('t2', day(2024, 2, 1), buy, units: '1', price: '20', amount: 1),
        ],
      );
      expect(v.value, const Money(6000));
    });
    test('no price and no priced transaction → unknown, value null', () {
      final v = at(
        day(2024, 3, 8),
        txns: [txn('t1', day(2024, 1, 2), opening, units: '5')],
      );
      expect(v.value, isNull);
      expect(v.asOf, isNull);
      expect(v.basis, ValueBasis.unknown);
      expect(v.stale, isFalse);
    });
    test('a transaction after the date is ignored for units and price', () {
      final v = at(
        day(2024, 3, 8),
        txns: [
          txn('t1', day(2024, 1, 2), buy, units: '10', price: '40', amount: 1),
          txn('t2', day(2024, 3, 9), buy, units: '5', price: '99', amount: 1),
        ],
      );
      expect(v.value, const Money(40000));
      expect(v.asOf, day(2024, 1, 2));
    });
    test('negative units is a StateError', () {
      expect(
        () => at(
          day(2024, 3, 8),
          txns: [txn('t1', day(2024, 1, 2), sell, units: '1', amount: 1)],
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('manual (PPF)', () {
    final ppf = instrumentOf(ValuationMethod.manual);
    final h = holdingOf(openedOn: day(2020, 4, 1));
    HoldingValue at(
      LocalDate d, {
      List<InvestmentTxn> txns = const [],
      List<Valuation> valuations = const [],
    }) => valueOn(
      date: d,
      instrument: ppf,
      holding: h,
      txns: txns,
      valuations: valuations,
    );
    final march = [valuationOf('v1', day(2024, 3, 31), rs(100000))];

    test('valuation plus a later deposit, asOf the valuation date', () {
      final v = at(
        day(2024, 4, 30),
        valuations: march,
        txns: [txn('t1', day(2024, 4, 5), sip, amount: rs(150000))],
      );
      expect(v.value, Money(rs(250000)));
      expect(v.asOf, day(2024, 3, 31));
      expect(v.basis, ValueBasis.manual);
      expect(v.stale, isFalse);
      expect(v.estimate, isFalse);
    });
    test('a deposit dated on the valuation date is not added again', () {
      final v = at(
        day(2024, 4, 30),
        valuations: march,
        txns: [txn('t1', day(2024, 3, 31), buy, amount: rs(150000))],
      );
      expect(v.value, Money(rs(100000)));
    });
    test('withdrawals subtract; other types do not change the value', () {
      final v = at(
        day(2024, 4, 30),
        valuations: march,
        txns: [
          txn('t1', day(2024, 4, 2), sell, amount: rs(30000)),
          txn('t2', day(2024, 4, 3), interest, amount: rs(5000)),
          txn('t3', day(2024, 4, 4), InvestmentTxnType.charge, amount: 500),
          txn('t4', day(2024, 4, 5), opening, amount: rs(1000)),
        ],
      );
      expect(v.value, Money(rs(71000)));
    });
    test('a withdrawal larger than value + deposits → 0', () {
      final v = at(
        day(2024, 4, 30),
        valuations: march,
        txns: [
          txn('t1', day(2024, 4, 2), buy, amount: rs(1000)),
          txn('t2', day(2024, 4, 3), maturity, amount: rs(120000)),
        ],
      );
      expect(v.value, Money.zero);
      expect(v.basis, ValueBasis.manual);
    });
    test('a valuation on the exact date is used', () {
      final v = at(
        day(2024, 3, 31),
        valuations: [valuationOf('v0', day(2023, 3, 31), rs(50000)), ...march],
      );
      expect(v.value, Money(rs(100000)));
      expect(v.asOf, day(2024, 3, 31));
    });
    test('a valuation after the date is ignored', () {
      final v = at(
        day(2024, 3, 30),
        valuations: [valuationOf('v0', day(2023, 3, 31), rs(50000)), ...march],
      );
      expect(v.value, Money(rs(50000)));
      expect(v.asOf, day(2023, 3, 31));
    });
    test('400 days old is not stale; 401 is', () {
      final valuedOn = day(2024, 3, 31);
      expect(at(valuedOn.addDays(400), valuations: march).stale, isFalse);
      expect(at(valuedOn.addDays(401), valuations: march).stale, isTrue);
    });
    test('no valuation: net deposits, lastTransaction, stale, asOf the last '
        'deposit', () {
      final v = at(
        day(2024, 4, 30),
        txns: [
          txn('t1', day(2023, 4, 5), sip, amount: rs(150000)),
          txn('t2', day(2024, 4, 5), sip, amount: rs(150000)),
          txn('t3', day(2024, 4, 20), interest, amount: rs(9000)),
          txn('t4', day(2024, 5, 5), sip, amount: rs(150000)),
        ],
      );
      expect(v.value, Money(rs(300000)));
      expect(v.asOf, day(2024, 4, 5));
      expect(v.basis, ValueBasis.lastTransaction);
      expect(v.stale, isTrue);
    });
    test('no valuation and no transactions → unknown, null', () {
      final v = at(day(2024, 4, 30));
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('no valuation and only an interest row → unknown', () {
      final v = at(
        day(2024, 4, 30),
        txns: [txn('t1', day(2024, 4, 5), interest, amount: 100)],
      );
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('no valuation and an opening without amount → unknown', () {
      final v = at(
        day(2024, 4, 30),
        txns: [
          txn('t1', day(2020, 4, 1), opening),
          txn('t2', day(2024, 4, 5), sip, amount: rs(1000)),
        ],
      );
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('an opening without amount after the valuation → unknown', () {
      final v = at(
        day(2024, 4, 30),
        valuations: march,
        txns: [txn('t1', day(2024, 4, 1), opening)],
      );
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test(
      'an opening without amount on the valuation date is covered by it',
      () {
        final v = at(
          day(2024, 4, 30),
          valuations: march,
          txns: [txn('t1', day(2024, 3, 31), opening)],
        );
        expect(v.value, Money(rs(100000)));
        expect(v.basis, ValueBasis.manual);
      },
    );
  });

  group('principal (loan / payout FD)', () {
    final loan = instrumentOf(ValuationMethod.principal);
    final h = holdingOf(maturityDate: day(2025, 1, 1));
    final lent = txn('t1', day(2024, 1, 1), opening, amount: rs(1000000));
    HoldingValue at(LocalDate d, [List<InvestmentTxn>? txns]) => valueOn(
      date: d,
      instrument: loan,
      holding: h,
      txns: txns ?? [lent],
      valuations: const [],
    );

    test('opening 10,00,000 → same on a later date, asOf = date', () {
      final v = at(day(2024, 9, 1));
      expect(v.value, Money(rs(1000000)));
      expect(v.asOf, day(2024, 9, 1));
      expect(v.basis, ValueBasis.principal);
      expect([v.stale, v.estimate, v.pastMaturity], [false, false, false]);
    });
    test('a partial repayment reduces it', () {
      final v = at(day(2024, 9, 1), [
        lent,
        txn('t2', day(2024, 6, 1), sell, amount: rs(200000)),
      ]);
      expect(v.value, Money(rs(800000)));
    });
    test('repayment exceeding the money lent → 0', () {
      final v = at(day(2024, 9, 1), [
        lent,
        txn('t2', day(2024, 6, 1), sell, amount: rs(1100000)),
      ]);
      expect(v.value, Money.zero);
    });
    test('interest rows do not change it', () {
      final v = at(day(2024, 9, 1), [
        lent,
        txn('t2', day(2024, 4, 1), interest, amount: rs(18000)),
      ]);
      expect(v.value, Money(rs(1000000)));
    });
    test('an opening without amount → unknown', () {
      final v = at(day(2024, 9, 1), [txn('t1', day(2024, 1, 1), opening)]);
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('no transactions → 0, principal', () {
      final v = at(day(2024, 9, 1), const []);
      expect(v.value, Money.zero);
      expect(v.basis, ValueBasis.principal);
    });
    test('maturity passed with no maturity row → same value, pastMaturity', () {
      final v = at(day(2025, 1, 2));
      expect(v.value, Money(rs(1000000)));
      expect(v.pastMaturity, isTrue);
      expect(at(day(2025, 1, 1)).pastMaturity, isFalse);
    });
    test('a maturity row for the full amount → 0, not pastMaturity', () {
      final v = at(day(2025, 2, 1), [
        lent,
        txn('t2', day(2025, 1, 1), maturity, amount: rs(1000000)),
      ]);
      expect(v.value, Money.zero);
      expect(v.pastMaturity, isFalse);
    });
  });

  group('fd_accrual', () {
    final fd = instrumentOf(ValuationMethod.fdAccrual);
    final h = holdingOf(
      rateBp: 725,
      compounding: Compounding.quarterly,
      payout: FdPayout.cumulative,
      maturityDate: day(2024, 7, 1),
    );
    final deposit = txn('t1', day(2024, 1, 1), opening, amount: rs(100000));
    HoldingValue at(LocalDate d, [List<InvestmentTxn>? txns]) => valueOn(
      date: d,
      instrument: fd,
      holding: h,
      txns: txns ?? [deposit],
      valuations: const [],
    );

    test('one quarter → 10,181,250, accrual, estimate', () {
      final v = at(day(2024, 4, 1));
      expect(v.value, const Money(10181250));
      expect(v.asOf, day(2024, 4, 1));
      expect(v.basis, ValueBasis.accrual);
      expect(v.estimate, isTrue);
      expect(v.stale, isFalse);
      expect(v.pastMaturity, isFalse);
    });
    test('after maturity → value at maturity, asOf maturity, pastMaturity', () {
      final v = at(day(2024, 9, 1));
      expect(v.value, const Money(10365785));
      expect(v.asOf, day(2024, 7, 1));
      expect(v.pastMaturity, isTrue);
    });
    test('a maturity row → 0, notHeld, asOf its date', () {
      final v = at(day(2024, 9, 1), [
        deposit,
        txn('t2', day(2024, 7, 2), maturity, amount: 10365785),
      ]);
      expect(v.value, Money.zero);
      expect(v.asOf, day(2024, 7, 2));
      expect(v.basis, ValueBasis.notHeld);
      expect(v.pastMaturity, isFalse);
    });
    test('interest rows are ignored', () {
      final v = at(day(2024, 4, 1), [
        deposit,
        txn('t2', day(2024, 2, 1), interest, amount: 100),
      ]);
      expect(v.value, const Money(10181250));
    });
    test('a second deposit dated later → unknown', () {
      final v = at(day(2024, 4, 1), [
        deposit,
        txn('t2', day(2024, 2, 1), buy, amount: rs(1000)),
      ]);
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('a second deposit dated after the valuation date is ignored', () {
      final v = at(day(2024, 4, 1), [
        deposit,
        txn('t2', day(2024, 5, 1), buy, amount: rs(1000)),
      ]);
      expect(v.value, const Money(10181250));
    });
    test('a sell → unknown', () {
      final v = at(day(2024, 4, 1), [
        deposit,
        txn('t2', day(2024, 2, 1), sell, amount: rs(1000)),
      ]);
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('an opening without amount → unknown', () {
      final v = at(day(2024, 4, 1), [txn('t1', day(2024, 1, 1), opening)]);
      expect(v.value, isNull);
      expect(v.basis, ValueBasis.unknown);
    });
    test('no deposit → 0, accrual', () {
      final v = at(day(2024, 4, 1), const []);
      expect(v.value, Money.zero);
      expect(v.asOf, day(2024, 4, 1));
      expect(v.basis, ValueBasis.accrual);
    });
    test('two deposits on openedOn are one principal', () {
      final v = at(day(2024, 4, 1), [
        txn('t1', day(2024, 1, 1), opening, amount: rs(60000)),
        txn('t2', day(2024, 1, 1), buy, amount: rs(40000)),
      ]);
      expect(v.value, const Money(10181250));
    });
    test('missing terms → StateError', () {
      expect(
        () => valueOn(
          date: day(2024, 4, 1),
          instrument: fd,
          holding: holdingOf(),
          txns: [deposit],
          valuations: const [],
        ),
        throwsA(isA<StateError>()),
      );
    });
    test('E-07: payout (not cumulative) terms → StateError', () {
      expect(
        () => valueOn(
          date: day(2024, 4, 1),
          instrument: fd,
          holding: holdingOf(
            rateBp: 725,
            compounding: Compounding.quarterly,
            payout: FdPayout.payout,
            maturityDate: day(2024, 7, 1),
          ),
          txns: [deposit],
          valuations: const [],
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Deposit terms missing.',
          ),
        ),
      );
    });
  });

  group('valuation values', () {
    test(
      'HoldingValue defaults: not stale, not estimate, not past maturity',
      () {
        const v = HoldingValue(
          value: null,
          asOf: null,
          basis: ValueBasis.unknown,
        );
        expect([v.stale, v.estimate, v.pastMaturity], [false, false, false]);
      },
    );
    test('PricePoint keeps its fields', () {
      final p = pricePoint(day(2024, 1, 1), '1.5');
      expect(p.price, const UnitPrice(1500000));
      expect(p.instrumentId, 'i1');
    });
  });
}
