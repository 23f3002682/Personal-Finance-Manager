import 'dart:math';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/income/domain/salary_detection.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

int _n = 0;

SalaryEntry e(
  String payee,
  LocalDate date, {
  int paise = 5000000,
  String account = 'a1',
  AccountType type = AccountType.bank,
  EntryDirection direction = EntryDirection.credit,
  TransactionKind kind = TransactionKind.income,
  String? source,
  String? id,
}) => SalaryEntry(
  entryId: id ?? 'e${_n++}',
  accountId: account,
  accountType: type,
  date: date,
  amount: Money(paise),
  direction: direction,
  kind: kind,
  payeeKey: payee,
  incomeSourceId: source,
);

LocalDate d(int y, int m, int day) => LocalDate(y, m, day);

void main() {
  final today = d(2026, 11, 14); // complete months: Aug, Sep, Oct

  List<SalarySuggestion> run(
    List<SalaryEntry> entries, {
    LocalDate? now,
    Money? threshold,
    Set<String> declined = const {},
  }) => detectSalary(
    entries: entries,
    today: now ?? today,
    threshold: threshold ?? const Money(1000000),
    declinedPayeeKeys: declined,
  );

  test('constants', () {
    expect(salaryLookbackMonths, 3);
    expect(salaryMinMonths, 2);
    expect(salaryMaxDaySpread, 5);
  });

  group('threshold of the pattern', () {
    test('qualifies at exactly the minimum', () {
      final r = run([
        e('acme', d(2026, 8, 1), paise: 1000000),
        e('acme', d(2026, 9, 6), paise: 1000000),
      ]);
      expect(r, hasLength(1));
      expect(r.single.payeeKey, 'acme');
      expect(r.single.dayOfMonth, 1);
      expect(r.single.months, [YearMonth(2026, 8), YearMonth(2026, 9)]);
      expect(r.single.latestAmount, const Money(1000000));
    });

    test('one month only does not qualify', () {
      expect(run([e('acme', d(2026, 9, 1))]), isEmpty);
    });

    test('one paisa under the threshold in the second month fails', () {
      expect(
        run([
          e('acme', d(2026, 8, 1), paise: 1000000),
          e('acme', d(2026, 9, 1), paise: 999999),
        ]),
        isEmpty,
      );
    });

    test('day spread 6 fails', () {
      expect(
        run([e('acme', d(2026, 8, 1)), e('acme', d(2026, 9, 7))]),
        isEmpty,
      );
    });

    test('current month never counts', () {
      expect(
        run([e('acme', d(2026, 10, 1)), e('acme', d(2026, 11, 1))]),
        isEmpty,
      );
    });

    test('months older than the lookback do not count', () {
      expect(
        run([e('acme', d(2026, 7, 1)), e('acme', d(2026, 10, 1))]),
        isEmpty,
      );
    });
  });

  group('circular days', () {
    test('28 Oct and 1 Dec with today 14 Jan', () {
      final r = run([
        e('acme', d(2026, 10, 28)),
        e('acme', d(2026, 12, 1)),
      ], now: d(2027, 1, 14));
      expect(r, hasLength(1));
      expect(r.single.dayOfMonth, 28);
      expect(r.single.months, [YearMonth(2026, 10), YearMonth(2026, 12)]);
      expect(r.single.latestAmount, const Money(5000000));
    });

    test('days 30, 31, 2 give 30', () {
      final r = run([
        e('acme', d(2026, 8, 30)),
        e('acme', d(2026, 8, 31), paise: 4000000), // smaller, same month
        e('acme', d(2026, 9, 2)),
        e('acme', d(2026, 10, 31)),
      ]);
      // Representatives: Aug 30 (largest), Sep 2, Oct 31 -> days 30, 2, 31.
      expect(r.single.dayOfMonth, 30);
      expect(r.single.entryIds, hasLength(3));
    });

    test('days 3, 5, 1 gives 1', () {
      final r = run([
        e('acme', d(2026, 8, 3)),
        e('acme', d(2026, 9, 5)),
        e('acme', d(2026, 10, 1)),
      ]);
      expect(r.single.dayOfMonth, 1);
    });

    test('days 25 and 2 are 8 apart and do not qualify', () {
      expect(
        run([e('acme', d(2026, 8, 25)), e('acme', d(2026, 9, 2))]),
        isEmpty,
      );
    });
  });

  group('representatives', () {
    test(
      'largest credit in a month is the representative, no double count',
      () {
        final r = run([
          e('acme', d(2026, 9, 1), id: 'sal'),
          e('acme', d(2026, 9, 3), paise: 9000000, id: 'bonus'),
        ]);
        expect(r, isEmpty); // still only one month

        final r2 = run([
          e('acme', d(2026, 9, 1), id: 'sal', paise: 5000000),
          e('acme', d(2026, 9, 3), paise: 9000000, id: 'bonus'),
          e('acme', d(2026, 10, 4), id: 'sal2'),
        ]);
        expect(r2.single.entryIds, ['bonus', 'sal2']);
        expect(r2.single.months, hasLength(2));
      },
    );

    test('ties go to the earlier date, then entry id', () {
      final r = run([
        e('acme', d(2026, 9, 4), id: 'b'),
        e('acme', d(2026, 9, 2), id: 'z'),
        e('acme', d(2026, 9, 2), id: 'a'),
        e('acme', d(2026, 10, 2), id: 'o'),
      ]);
      expect(r.single.entryIds, ['a', 'o']);
      expect(r.single.dayOfMonth, 2);
    });
  });

  group('not considered', () {
    final base = e('acme', d(2026, 8, 1));
    SalaryEntry other(SalaryEntry x) => x;

    void notCounted(String name, SalaryEntry bad) {
      test(name, () {
        expect(run([base, other(bad)]), isEmpty);
      });
    }

    notCounted(
      'a debit',
      e('acme', d(2026, 9, 1), direction: EntryDirection.debit),
    );
    notCounted(
      'credit card account',
      e('acme', d(2026, 9, 1), type: AccountType.creditCard),
    );
    notCounted('cash', e('acme', d(2026, 9, 1), type: AccountType.cash));
    notCounted('wallet', e('acme', d(2026, 9, 1), type: AccountType.wallet));
    notCounted(
      'a transfer',
      e('acme', d(2026, 9, 1), kind: TransactionKind.transfer),
    );
    notCounted(
      'a refund',
      e('acme', d(2026, 9, 1), kind: TransactionKind.refund),
    );
    notCounted(
      'a reimbursement',
      e('acme', d(2026, 9, 1), kind: TransactionKind.reimbursement),
    );
    notCounted(
      'a card payment',
      e('acme', d(2026, 9, 1), kind: TransactionKind.cardPayment),
    );
    notCounted(
      'an adjustment',
      e('acme', d(2026, 9, 1), kind: TransactionKind.adjustment),
    );
    notCounted(
      'an investment',
      e('acme', d(2026, 9, 1), kind: TransactionKind.investment),
    );

    test('empty payee key', () {
      expect(run([e('', d(2026, 8, 1)), e('', d(2026, 9, 1))]), isEmpty);
    });

    test('unclassified credits are considered', () {
      final r = run([
        e('acme', d(2026, 8, 1), kind: TransactionKind.unclassified),
        e('acme', d(2026, 9, 1), kind: TransactionKind.unclassified),
      ]);
      expect(r, hasLength(1));
    });
  });

  group('skipped groups', () {
    test('declined payee key', () {
      expect(
        run(
          [e('acme', d(2026, 8, 1)), e('acme', d(2026, 9, 1))],
          declined: {'acme'},
        ),
        isEmpty,
      );
    });

    test('a linked entry in the current month skips the group', () {
      expect(
        run([
          e('acme', d(2026, 8, 1)),
          e('acme', d(2026, 9, 1)),
          e('acme', d(2026, 11, 1), source: 'inc1'),
        ]),
        isEmpty,
      );
    });

    test('a linked entry below the threshold skips the group', () {
      expect(
        run([
          e('acme', d(2026, 8, 1)),
          e('acme', d(2026, 9, 1)),
          e('acme', d(2026, 10, 1), paise: 100, source: 'inc1'),
        ]),
        isEmpty,
      );
    });

    test('a linked non-considered entry does not skip the group', () {
      final r = run([
        e('acme', d(2026, 8, 1)),
        e('acme', d(2026, 9, 1)),
        e(
          'acme',
          d(2026, 10, 1),
          direction: EntryDirection.debit,
          source: 'inc1',
        ),
      ]);
      expect(r, hasLength(1));
    });

    test('other payers are unaffected by a declined one', () {
      final r = run(
        [
          e('acme', d(2026, 8, 1)),
          e('acme', d(2026, 9, 1)),
          e('beta', d(2026, 8, 1)),
          e('beta', d(2026, 9, 1)),
        ],
        declined: {'acme'},
      );
      expect(r.map((s) => s.payeeKey), ['beta']);
    });
  });

  group('grouping and dates', () {
    test('same payer on two accounts is one group', () {
      final r = run([
        e('acme', d(2026, 8, 1), account: 'a1'),
        e('acme', d(2026, 9, 1), account: 'a2'),
      ]);
      expect(r, hasLength(1));
      expect(r.single.accountId, 'a2');
    });

    test('latest month supplies the amount', () {
      final r = run([
        e('acme', d(2026, 8, 1), paise: 5000000),
        e('acme', d(2026, 9, 1), paise: 5500000),
        e('acme', d(2026, 10, 1), paise: 6000000),
      ]);
      expect(r.single.latestAmount, const Money(6000000));
      expect(r.single.months, hasLength(3));
    });

    test('today in January crosses the year end', () {
      final r = run([
        e('acme', d(2026, 10, 1)),
        e('acme', d(2026, 12, 1)),
      ], now: d(2027, 1, 14));
      expect(r.single.months, [YearMonth(2026, 10), YearMonth(2026, 12)]);
    });

    test('today on the 1st and on the 31st', () {
      final entries = [e('acme', d(2026, 8, 1)), e('acme', d(2026, 9, 1))];
      expect(run(entries, now: d(2026, 11, 1)), hasLength(1));
      expect(run(entries, now: d(2026, 11, 30)), hasLength(1));
      // 31 Dec: complete months are Sep, Oct, Nov.
      expect(
        run([
          e('acme', d(2026, 9, 1)),
          e('acme', d(2026, 11, 1)),
        ], now: d(2026, 12, 31)),
        hasLength(1),
      );
    });

    test('two payers give two suggestions ordered by payee key', () {
      final r = run([
        e('zeta', d(2026, 8, 1)),
        e('zeta', d(2026, 9, 1)),
        e('alpha', d(2026, 8, 1)),
        e('alpha', d(2026, 9, 1)),
      ]);
      expect(r.map((s) => s.payeeKey), ['alpha', 'zeta']);
    });

    test('result lists are unmodifiable', () {
      final r = run([e('acme', d(2026, 8, 1)), e('acme', d(2026, 9, 1))]);
      expect(
        () => r.single.months.add(YearMonth(2026, 1)),
        throwsUnsupportedError,
      );
      expect(() => r.single.entryIds.add('x'), throwsUnsupportedError);
    });
  });

  group('errors', () {
    test('non-positive threshold', () {
      expect(() => run([], threshold: Money.zero), throwsArgumentError);
      expect(() => run([], threshold: const Money(-1)), throwsArgumentError);
    });

    test('duplicate entry id, without leaking payee', () {
      try {
        run([
          e('secretpayer', d(2026, 8, 1), id: 'x'),
          e('secretpayer', d(2026, 9, 1), id: 'x'),
        ]);
        fail('should throw');
      } on ArgumentError catch (err) {
        expect(err.toString(), isNot(contains('secretpayer')));
      }
    });

    test('empty input gives empty output', () {
      expect(run([]), isEmpty);
    });
  });

  test('shuffled input gives the same result', () {
    final entries = [
      for (final p in ['alpha', 'beta', 'gamma'])
        for (var m = 8; m <= 10; m++) ...[
          e(p, d(2026, m, 1 + p.length), id: '$p-$m'),
          e(p, d(2026, m, 3), paise: 2000000, id: '$p-$m-x'),
        ],
    ];
    String show(List<SalarySuggestion> r) => r
        .map(
          (s) =>
              '${s.payeeKey}|${s.accountId}|${s.dayOfMonth}|'
              '${s.latestAmount.paise}|${s.months}|${s.entryIds}',
        )
        .join(';');
    final expected = show(run(entries));
    expect(expected, isNotEmpty);
    final rng = Random(42);
    for (var i = 0; i < 10; i++) {
      final copy = [...entries]..shuffle(rng);
      expect(show(run(copy)), expected);
    }
  });
}
