import 'dart:math';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/domain/recurring_detector.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';

final _through = YearMonth(2026, 6);
var _seq = 0;

DetectorEntry e(
  int year,
  int month,
  int day,
  int paise, {
  String account = 'a1',
  String payee = 'netflix',
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.expense,
  String narration = 'Netflix',
  String? id,
}) {
  _seq++;
  return DetectorEntry(
    entryId: id ?? 'e$_seq',
    accountId: account,
    date: LocalDate(year, month, day),
    amount: Money(paise),
    direction: direction,
    kind: kind,
    payeeKey: payee,
    narration: narration,
  );
}

// Window for through = 2026-06 is Mar, Apr, May, Jun.
List<DetectorEntry> threeMonths({int d1 = 10, int d2 = 10, int d3 = 10}) => [
  e(2026, 3, d1, 10000),
  e(2026, 4, d2, 10000),
  e(2026, 5, d3, 10000),
];

List<RecurringSuggestion> detect(
  List<DetectorEntry> entries, {
  Set<String> matched = const {},
  Set<String> scheduled = const {},
  Set<String> dismissed = const {},
  YearMonth? through,
}) => detectRecurringPayments(
  entries: entries,
  through: through ?? _through,
  matchedEntryIds: matched,
  scheduledGroupKeys: scheduled,
  dismissedGroupKeys: dismissed,
);

void main() {
  test('constants', () {
    expect(detectorWindowMonths, 4);
    expect(detectorMinMonths, 3);
    expect(detectorMaxDaySpread, 5);
    expect(detectorAmountSpreadPercent, 10);
    expect(recurringGroupKey('a', 'b'), 'a\nb');
  });

  group('minimum pattern', () {
    test('qualifies at exactly the minimum', () {
      final r = detect([
        e(2026, 3, 10, 9000),
        e(2026, 4, 15, 10000),
        e(2026, 5, 12, 11000),
      ]);
      expect(r, hasLength(1));
      expect(r.single.firstMonth, YearMonth(2026, 3));
      expect(r.single.lastMonth, YearMonth(2026, 5));
    });

    test('two months is not enough', () {
      expect(detect([e(2026, 4, 10, 10000), e(2026, 5, 10, 10000)]), isEmpty);
    });

    test('a gap (months 1, 2 and 4) fails', () {
      expect(
        detect([
          e(2026, 3, 10, 10000),
          e(2026, 4, 10, 10000),
          e(2026, 6, 10, 10000),
        ]),
        isEmpty,
      );
    });

    test('day spread 6 fails', () {
      expect(
        detect([
          e(2026, 3, 10, 10000),
          e(2026, 4, 16, 10000),
          e(2026, 5, 10, 10000),
        ]),
        isEmpty,
      );
    });

    test('amount one paisa beyond 10 percent fails', () {
      expect(
        detect([
          e(2026, 3, 10, 9000),
          e(2026, 4, 10, 10000),
          e(2026, 5, 10, 11001),
        ]),
        isEmpty,
      );
      expect(
        detect([
          e(2026, 3, 10, 8999),
          e(2026, 4, 10, 10000),
          e(2026, 5, 10, 10000),
        ]),
        isEmpty,
      );
    });
  });

  group('runs', () {
    test('all four months', () {
      final r = detect([...threeMonths(), e(2026, 6, 10, 10000)]);
      expect(r.single.firstMonth, YearMonth(2026, 3));
      expect(r.single.lastMonth, YearMonth(2026, 6));
      expect(r.single.entryIds, hasLength(4));
    });

    test('months 1-3 with current month empty', () {
      final r = detect(threeMonths());
      expect(r.single.lastMonth, YearMonth(2026, 5));
    });

    test('months 2-4', () {
      final r = detect([
        e(2026, 4, 10, 10000),
        e(2026, 5, 10, 10000),
        e(2026, 6, 10, 10000),
      ]);
      expect(r.single.firstMonth, YearMonth(2026, 4));
      expect(r.single.lastMonth, YearMonth(2026, 6));
    });

    test('two entries in one month means no suggestion', () {
      expect(detect([...threeMonths(), e(2026, 5, 11, 10000)]), isEmpty);
    });

    test('window across a year end', () {
      final r = detect([
        e(2025, 11, 5, 10000),
        e(2025, 12, 5, 10000),
        e(2026, 1, 5, 10000),
      ], through: YearMonth(2026, 1));
      expect(r.single.firstMonth, YearMonth(2025, 11));
      expect(r.single.lastMonth, YearMonth(2026, 1));
    });

    test('month ends 29, 30, 31 with spread within 5', () {
      final r = detect([
        e(2026, 3, 31, 10000),
        e(2026, 4, 30, 10000),
        e(2026, 5, 29, 10000),
      ]);
      expect(r.single.dayOfMonth, 30);
    });

    test('no wrap across the month end', () {
      expect(
        detect([
          e(2026, 3, 30, 10000),
          e(2026, 4, 2, 10000),
          e(2026, 5, 30, 10000),
        ]),
        isEmpty,
      );
    });
  });

  group('median and suggestion values', () {
    test('even count uses the lower middle amount', () {
      // Sorted: 9000, 9500, 10400, 10450. Lower middle = 9500 (limit 950:
      // 10450 is 950 away: ok). Upper middle 10400 would reject 9000.
      final r = detect([
        e(2026, 3, 10, 9000),
        e(2026, 4, 10, 10400),
        e(2026, 5, 10, 9500),
        e(2026, 6, 10, 10450),
      ]);
      expect(r, hasLength(1));
    });

    test('even count lower middle rejects where upper would accept', () {
      // Sorted: 9000, 9100, 9900, 10000. Lower middle 9100 (limit 910):
      // 10000 is 900 away, ok; use 10010 -> 910 ok; 10011 -> 911 fails.
      // Upper middle 9900 (limit 990) would accept 10011 and 9000.
      final r = detect([
        e(2026, 3, 10, 9000),
        e(2026, 4, 10, 9100),
        e(2026, 5, 10, 9900),
        e(2026, 6, 10, 10011),
      ]);
      expect(r, isEmpty);
    });

    test('dayOfMonth is the median day, amount is the latest entry', () {
      final r = detect([
        e(2026, 3, 8, 10000),
        e(2026, 4, 12, 10100),
        e(2026, 5, 10, 10500),
      ]);
      expect(r.single.dayOfMonth, 10);
      expect(r.single.amount, const Money(10500));
    });

    test('even day count uses the lower middle day', () {
      final r = detect([
        e(2026, 3, 10, 10000),
        e(2026, 4, 12, 10000),
        e(2026, 5, 14, 10000),
        e(2026, 6, 15, 10000),
      ]);
      expect(r.single.dayOfMonth, 12);
    });

    test('entryIds oldest first, unmodifiable; groupKey', () {
      final r = detect([
        e(2026, 5, 10, 10000, id: 'c'),
        e(2026, 3, 10, 10000, id: 'a'),
        e(2026, 4, 10, 10000, id: 'b'),
      ]);
      expect(r.single.entryIds, ['a', 'b', 'c']);
      expect(() => r.single.entryIds.add('x'), throwsUnsupportedError);
      expect(r.single.groupKey, 'a1\nnetflix');
    });

    test('large amounts near the maximum do not overflow', () {
      const big = 9223372036854775807;
      final r = detect([
        e(2026, 3, 10, big),
        e(2026, 4, 10, big),
        e(2026, 5, 10, big),
      ]);
      expect(r, hasLength(1));
      expect(r.single.amount, const Money(big));
      expect(
        detect([
          e(2026, 3, 10, big),
          e(2026, 4, 10, big ~/ 2),
          e(2026, 5, 10, big),
        ]),
        isEmpty,
      );
    });
  });

  group('eligibility', () {
    test('credit is ignored', () {
      expect(
        detect(
          threeMonths()
              .map((x) => _with(x, direction: EntryDirection.credit))
              .toList(),
        ),
        isEmpty,
      );
    });

    for (final kind in [
      TransactionKind.transfer,
      TransactionKind.cardPayment,
      TransactionKind.refund,
      TransactionKind.reimbursement,
      TransactionKind.adjustment,
      TransactionKind.income,
    ]) {
      test('$kind is ignored', () {
        expect(
          detect(threeMonths().map((x) => _with(x, kind: kind)).toList()),
          isEmpty,
        );
      });
    }

    test('unclassified and investment are eligible', () {
      expect(
        detect(
          threeMonths()
              .map((x) => _with(x, kind: TransactionKind.unclassified))
              .toList(),
        ),
        hasLength(1),
      );
    });

    test('entry 5 months back is outside the window', () {
      expect(
        detect([
          e(2026, 1, 10, 10000),
          e(2026, 4, 10, 10000),
          e(2026, 5, 10, 10000),
        ]),
        isEmpty,
      );
      // 5 months back (Jan) does not create a window-spanning run.
      expect(
        detect([e(2026, 1, 10, 10000), ...threeMonths()]).single.entryIds,
        hasLength(3),
      );
    });

    test('future month after through is ignored', () {
      expect(
        detect([
          e(2026, 4, 10, 10000),
          e(2026, 5, 10, 10000),
          e(2026, 7, 10, 10000),
        ]),
        isEmpty,
      );
    });

    test('empty payee key is ignored', () {
      expect(
        detect(threeMonths().map((x) => _with(x, payee: '')).toList()),
        isEmpty,
      );
    });

    test('zero amount is ignored', () {
      expect(
        detect([e(2026, 3, 10, 0), e(2026, 4, 10, 0), e(2026, 5, 10, 0)]),
        isEmpty,
      );
    });

    test('matched entry is dropped and the rest fail the count', () {
      final entries = threeMonths();
      expect(detect(entries, matched: {entries[1].entryId}), isEmpty);
      expect(detect(entries, matched: {'unrelated'}), hasLength(1));
    });

    test('duplicate entry id throws without leaking data', () {
      expect(
        () => detect([e(2026, 3, 10, 1, id: 'x'), e(2026, 4, 10, 1, id: 'x')]),
        throwsA(
          isA<ArgumentError>().having(
            (x) => x.toString(),
            'message',
            contains('Duplicate entry id.'),
          ),
        ),
      );
    });
  });

  group('groups', () {
    test('same payee on two accounts gives two groups, ordered', () {
      final r = detect([
        ...threeMonths().map((x) => _with(x, account: 'b2')),
        ...threeMonths(),
      ]);
      expect(r.map((s) => s.accountId), ['a1', 'b2']);
    });

    test('result ordered by account then payee', () {
      final r = detect([
        ...threeMonths().map((x) => _with(x, payee: 'zed')),
        ...threeMonths().map((x) => _with(x, payee: 'alpha')),
      ]);
      expect(r.map((s) => s.payeeKey), ['alpha', 'zed']);
    });

    test('scheduled and dismissed suppress only their group', () {
      final entries = [
        ...threeMonths(),
        ...threeMonths().map((x) => _with(x, payee: 'spotify')),
        ...threeMonths().map((x) => _with(x, payee: 'gym')),
      ];
      final r = detect(
        entries,
        scheduled: {recurringGroupKey('a1', 'netflix')},
      );
      expect(r.map((s) => s.payeeKey), ['gym', 'spotify']);
      final r2 = detect(
        entries,
        dismissed: {recurringGroupKey('a1', 'spotify')},
      );
      expect(r2.map((s) => s.payeeKey), ['gym', 'netflix']);
      expect(
        detect(entries, scheduled: {recurringGroupKey('other', 'netflix')}),
        hasLength(3),
      );
    });
  });

  group('type', () {
    List<DetectorEntry> withNarration(String n, {TransactionKind? kind}) =>
        threeMonths()
            .map((x) => _with(x, narration: n, kind: kind ?? x.kind))
            .toList();

    test('investment kind gives sip', () {
      final r = detect(withNarration('x', kind: TransactionKind.investment));
      expect(r.single.type, ScheduleType.sip);
    });

    test('SIP word in narration gives sip', () {
      expect(
        detect(withNarration('SIP HDFC FLEXI')).single.type,
        ScheduleType.sip,
      );
      expect(
        detect(withNarration('UPI-Systematic/Plan')).single.type,
        ScheduleType.sip,
      );
    });

    test('sip inside a larger word is not a sip', () {
      expect(
        detect(withNarration('GOSIPURA STORE')).single.type,
        ScheduleType.subscription,
      );
      expect(
        detect(withNarration('sip2')).single.type,
        ScheduleType.subscription,
      );
    });

    test('Netflix and mandate give subscription', () {
      expect(
        detect(withNarration('Netflix')).single.type,
        ScheduleType.subscription,
      );
      expect(
        detect(withNarration('UPI AutoPay mandate')).single.type,
        ScheduleType.subscription,
      );
    });

    test('one sip narration among several is enough', () {
      final entries = threeMonths();
      entries[1] = _with(entries[1], narration: 'monthly sip');
      expect(detect(entries).single.type, ScheduleType.sip);
    });
  });

  test('determinism: shuffled input gives the same result', () {
    final entries = [
      ...threeMonths(),
      ...threeMonths().map((x) => _with(x, payee: 'gym', account: 'b')),
      e(2026, 6, 11, 10300),
    ];
    String dump(List<RecurringSuggestion> r) => r
        .map(
          (s) =>
              '${s.groupKey}|${s.type}|${s.dayOfMonth}|${s.amount.paise}|'
              '${s.firstMonth}|${s.lastMonth}|${s.entryIds}',
        )
        .join(';');
    final expected = dump(detect(entries));
    final rng = Random(42);
    for (var i = 0; i < 10; i++) {
      final copy = [...entries]..shuffle(rng);
      expect(dump(detect(copy)), expected);
    }
  });

  test('20,000 entries run quickly', () {
    final entries = <DetectorEntry>[];
    for (var i = 0; i < 20000; i++) {
      entries.add(
        e(2026, 3 + (i % 4), 1 + (i % 28), 10000 + i, payee: 'p${i ~/ 4}'),
      );
    }
    final sw = Stopwatch()..start();
    final r = detect(entries);
    expect(r, isNotEmpty);
    expect(sw.elapsed.inSeconds, lessThan(10));
  });
}

DetectorEntry _with(
  DetectorEntry x, {
  EntryDirection? direction,
  TransactionKind? kind,
  String? payee,
  String? account,
  String? narration,
}) => DetectorEntry(
  entryId: x.entryId,
  accountId: account ?? x.accountId,
  date: x.date,
  amount: x.amount,
  direction: direction ?? x.direction,
  kind: kind ?? x.kind,
  payeeKey: payee ?? x.payeeKey,
  narration: narration ?? x.narration,
);
