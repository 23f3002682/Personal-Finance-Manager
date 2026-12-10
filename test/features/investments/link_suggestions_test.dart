import 'dart:math';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/ledger_links.dart';
import 'package:expense_manager/features/investments/domain/link_suggestions.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

final _day = LocalDate(2026, 3, 10);

LinkCandidateTxn _txn(
  String id, {
  String holding = 'hold-a',
  LocalDate? date,
  InvestmentTxnType type = InvestmentTxnType.sip,
  int paise = 500000,
}) => LinkCandidateTxn(
  id: id,
  holdingId: holding,
  date: date ?? _day,
  type: type,
  amount: Money(paise),
);

LinkCandidateEntry _entry(
  String id, {
  LocalDate? date,
  int paise = 500000,
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.investment,
  AccountType accountType = AccountType.bank,
  bool isImport = true,
  String? preferred,
}) => LinkCandidateEntry(
  id: id,
  date: date ?? _day,
  amount: Money(paise),
  direction: direction,
  kind: kind,
  accountType: accountType,
  isImport: isImport,
  preferredHoldingId: preferred,
);

LinkSuggestion _only(List<LinkSuggestion> suggestions) {
  expect(suggestions, hasLength(1));
  return suggestions.single;
}

LinkSuggestion _of(List<LinkSuggestion> suggestions, String holding) =>
    suggestions.singleWhere((s) => s.holdingId == holding);

/// Comparable form of a suggestion list.
List<Object?> _shape(List<LinkSuggestion> suggestions) => [
  for (final s in suggestions)
    [
      s.holdingId,
      s.date,
      s.kind,
      s.txnIds,
      s.amount,
      s.direction,
      s.candidateEntryIds,
      s.offeredEntryId,
    ],
];

void main() {
  group('suggestLinks basics', () {
    test('empty txns give no suggestions', () {
      expect(suggestLinks(txns: const [], entries: [_entry('e1')]), isEmpty);
    });

    test('txns without entries give suggestions with no candidates', () {
      final s = _only(suggestLinks(txns: [_txn('t1')], entries: const []));
      expect(s.candidateEntryIds, isEmpty);
      expect(s.offeredEntryId, isNull);
      expect(s.txnIds, ['t1']);
      expect(s.amount, Money(500000));
      expect(s.direction, EntryDirection.debit);
      expect(s.kind, TransactionKind.investment);
    });

    test('one sip and one matching debit: offered', () {
      final s = _only(
        suggestLinks(txns: [_txn('t1')], entries: [_entry('e1')]),
      );
      expect(s.candidateEntryIds, ['e1']);
      expect(s.offeredEntryId, 'e1');
    });

    test('buy + charge on one day form one group paid by the sum', () {
      final txns = [
        _txn('t2', type: InvestmentTxnType.charge, paise: 125),
        _txn('t1', type: InvestmentTxnType.buy, paise: 500000),
      ];
      final sum = _only(
        suggestLinks(txns: txns, entries: [_entry('e1', paise: 500125)]),
      );
      expect(sum.txnIds, ['t1', 't2']);
      expect(sum.amount, Money(500125));
      expect(sum.offeredEntryId, 'e1');

      final buyOnly = _only(
        suggestLinks(txns: txns, entries: [_entry('e1', paise: 500000)]),
      );
      expect(buyOnly.candidateEntryIds, isEmpty);
      expect(buyOnly.offeredEntryId, isNull);
    });

    test('two equal debits within 7 days: both listed, none offered', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1')],
          entries: [
            _entry('e2', date: _day.addDays(7)),
            _entry('e1', date: _day.addDays(-2)),
          ],
        ),
      );
      expect(s.candidateEntryIds, ['e1', 'e2']);
      expect(s.offeredEntryId, isNull);
    });

    test('a debit 8 days away is not a candidate', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1')],
          entries: [
            _entry('e1', date: _day.addDays(8)),
            _entry('e2', date: _day.addDays(-8)),
          ],
        ),
      );
      expect(s.candidateEntryIds, isEmpty);
      expect(s.offeredEntryId, isNull);
    });

    test('one debit fitting two groups is offered to neither', () {
      final result = suggestLinks(
        txns: [
          _txn('t1', holding: 'hold-a'),
          _txn('t2', holding: 'hold-b'),
        ],
        entries: [_entry('e1')],
      );
      expect(result, hasLength(2));
      for (final s in result) {
        expect(s.candidateEntryIds, ['e1']);
        expect(s.offeredEntryId, isNull);
      }
    });

    test('ranking: nearest date, then earlier date, then id', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1')],
          entries: [
            _entry('e5', date: _day.addDays(3)),
            _entry('e4', date: _day.addDays(-3)),
            _entry('e3', date: _day),
            _entry('e2', date: _day.addDays(-3)),
          ],
        ),
      );
      expect(s.candidateEntryIds, ['e3', 'e2', 'e4', 'e5']);
      expect(s.offeredEntryId, isNull);
    });
  });

  group('SIP preference', () {
    test('preferred entry is offered to its holding, never to another', () {
      final result = suggestLinks(
        txns: [
          _txn('t1', holding: 'hold-a'),
          _txn('t2', holding: 'hold-b', date: _day.addDays(7)),
        ],
        entries: [
          // In both windows (2 days from hold-b's date); preferred for hold-a.
          _entry('e1', date: _day.addDays(5), preferred: 'hold-a'),
          // Only in hold-b's window.
          _entry('e2', date: _day.addDays(10)),
        ],
      );
      final a = _of(result, 'hold-a');
      expect(a.candidateEntryIds, ['e1']);
      expect(a.offeredEntryId, 'e1');

      final b = _of(result, 'hold-b');
      // e1 is nearer (2 days vs 3) but conflicting, so it ranks last.
      expect(b.candidateEntryIds, ['e2', 'e1']);
      expect(b.offeredEntryId, 'e2');
    });

    test('preferred entry outranks a nearer neutral one', () {
      final result = suggestLinks(
        txns: [
          _txn('t1', holding: 'hold-a'),
          _txn('t2', holding: 'hold-b'),
        ],
        entries: [
          _entry('e1', date: _day.addDays(5), preferred: 'hold-a'),
          _entry('e2'),
        ],
      );
      final a = _of(result, 'hold-a');
      expect(a.candidateEntryIds, ['e1', 'e2']);
      expect(a.offeredEntryId, 'e1');
      // e2 is neutral for both groups, so it is not unique from its side.
      final b = _of(result, 'hold-b');
      expect(b.candidateEntryIds, ['e2', 'e1']);
      expect(b.offeredEntryId, isNull);
    });

    test('a conflicting entry is never offered, even alone', () {
      final result = suggestLinks(
        txns: [_txn('t2', holding: 'hold-b')],
        entries: [_entry('e1', preferred: 'hold-a')],
      );
      final b = _only(result);
      expect(b.candidateEntryIds, ['e1']);
      expect(b.offeredEntryId, isNull);
    });

    test('neutral entry fitting two groups stays unoffered in B', () {
      // e2 is neutral for both A and B; A has a preferred e1, but e2's best
      // groups are still {A, B}: not unique.
      final result = suggestLinks(
        txns: [
          _txn('t1', holding: 'hold-a'),
          _txn('t2', holding: 'hold-b'),
        ],
        entries: [
          _entry('e1', preferred: 'hold-a'),
          _entry('e2'),
          _entry('e3'),
        ],
      );
      expect(_of(result, 'hold-a').offeredEntryId, 'e1');
      final b = _of(result, 'hold-b');
      expect(b.candidateEntryIds, ['e2', 'e3', 'e1']);
      expect(b.offeredEntryId, isNull);
    });

    test('weekly SIPs with two debits: none offered', () {
      final d2 = _day.addDays(7);
      final result = suggestLinks(
        txns: [
          _txn('t1'),
          _txn('t2', date: d2),
        ],
        entries: [
          _entry('e1'),
          _entry('e2', date: d2),
        ],
      );
      expect(result, hasLength(2));
      for (final s in result) {
        expect(s.candidateEntryIds.toSet(), {'e1', 'e2'});
        expect(s.offeredEntryId, isNull);
      }
      // Nearest first.
      expect(result.first.candidateEntryIds, ['e1', 'e2']);
      expect(result.last.candidateEntryIds, ['e2', 'e1']);
    });
  });

  group('entry kinds and accounts', () {
    test(
      'unclassified imported debit is a candidate of an investment group',
      () {
        final s = _only(
          suggestLinks(
            txns: [_txn('t1')],
            entries: [_entry('e1', kind: TransactionKind.unclassified)],
          ),
        );
        expect(s.candidateEntryIds, ['e1']);
        expect(s.offeredEntryId, 'e1');
      },
    );

    test('unclassified manual debit is not a candidate', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1')],
          entries: [
            _entry('e1', kind: TransactionKind.unclassified, isImport: false),
          ],
        ),
      );
      expect(s.candidateEntryIds, isEmpty);
    });

    test('unclassified imported credit is not a candidate for a dividend', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1', type: InvestmentTxnType.dividendPayout)],
          entries: [
            _entry(
              'e1',
              kind: TransactionKind.unclassified,
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      expect(s.kind, TransactionKind.income);
      expect(s.direction, EntryDirection.credit);
      expect(s.candidateEntryIds, isEmpty);
    });

    test('income credit is a candidate for a dividend', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1', type: InvestmentTxnType.dividendPayout)],
          entries: [
            _entry(
              'e1',
              kind: TransactionKind.income,
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      expect(s.candidateEntryIds, ['e1']);
      expect(s.offeredEntryId, 'e1');
    });

    test('an income entry never pays an investment group', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1', type: InvestmentTxnType.sell)],
          entries: [
            _entry(
              'e1',
              kind: TransactionKind.income,
              direction: EntryDirection.credit,
            ),
          ],
        ),
      );
      expect(s.candidateEntryIds, isEmpty);
    });

    test('expense and transfer entries are never candidates', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1')],
          entries: [
            _entry('e1', kind: TransactionKind.expense),
            _entry('e2', kind: TransactionKind.transfer),
          ],
        ),
      );
      expect(s.candidateEntryIds, isEmpty);
    });

    test('card and loan accounts are never candidates', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1')],
          entries: [
            _entry('e1', accountType: AccountType.creditCard),
            _entry('e2', accountType: AccountType.loan),
            _entry('e3', accountType: AccountType.wallet),
          ],
        ),
      );
      expect(s.candidateEntryIds, ['e3']);
    });

    test('a debit is never a candidate for a credit group', () {
      final s = _only(
        suggestLinks(
          txns: [_txn('t1', type: InvestmentTxnType.sell)],
          entries: [_entry('e1')],
        ),
      );
      expect(s.candidateEntryIds, isEmpty);
    });
  });

  group('groups', () {
    test('sell + charge needs a credit of the net', () {
      final s = _only(
        suggestLinks(
          txns: [
            _txn('t1', type: InvestmentTxnType.sell, paise: 1000000),
            _txn('t2', type: InvestmentTxnType.charge, paise: 2000),
          ],
          entries: [
            _entry('e1', paise: 998000, direction: EntryDirection.credit),
          ],
        ),
      );
      expect(s.direction, EntryDirection.credit);
      expect(s.amount, Money(998000));
      expect(s.offeredEntryId, 'e1');
    });

    test('a group with net 0 gives no suggestion', () {
      final result = suggestLinks(
        txns: [
          _txn('t1', type: InvestmentTxnType.sell, paise: 2000),
          _txn('t2', type: InvestmentTxnType.charge, paise: 2000),
        ],
        entries: [_entry('e1', paise: 2000)],
      );
      expect(result, isEmpty);
    });

    test('dividend_reinvest, switch_in and opening txns are ignored', () {
      final result = suggestLinks(
        txns: [
          _txn('t1', type: InvestmentTxnType.dividendReinvest),
          _txn('t2', type: InvestmentTxnType.switchIn),
          _txn('t3', type: InvestmentTxnType.opening),
        ],
        entries: [_entry('e1')],
      );
      expect(result, isEmpty);
    });

    test('investment and income txns of one holding and day stay apart', () {
      final result = suggestLinks(
        txns: [
          _txn('t1'),
          _txn('t2', type: InvestmentTxnType.dividendPayout, paise: 3000),
        ],
        entries: const [],
      );
      expect(result.map((s) => s.kind), [
        TransactionKind.income,
        TransactionKind.investment,
      ]);
    });

    test('output order: date, holding, kind name', () {
      final result = suggestLinks(
        txns: [
          _txn('t1', holding: 'hold-b', date: _day.addDays(1)),
          _txn('t2', holding: 'hold-b'),
          _txn('t3', holding: 'hold-a', date: _day.addDays(1)),
          _txn('t4', holding: 'hold-a'),
        ],
        entries: const [],
      );
      expect(result.map((s) => s.txnIds.single), ['t4', 't2', 't3', 't1']);
    });
  });

  test('every candidate passes the link rule; at most one offer', () {
    final txns = _mixedTxns();
    final entries = _mixedEntries();
    final byId = {for (final t in txns) t.id: t};
    final entryById = {for (final e in entries) e.id: e};
    final result = suggestLinks(txns: txns, entries: entries);
    expect(result, isNotEmpty);
    for (final s in result) {
      final facts = [
        for (final id in s.txnIds)
          LinkTxnFacts(
            date: byId[id]!.date,
            type: byId[id]!.type,
            amount: byId[id]!.amount,
          ),
      ];
      for (final id in s.candidateEntryIds) {
        final e = entryById[id]!;
        expect(
          ledgerLinkProblem(
            LinkEntryFacts(
              date: e.date,
              amount: e.amount,
              direction: e.direction,
              kind: s.kind,
              accountType: e.accountType,
            ),
            facts,
          ),
          isNull,
        );
      }
      if (s.offeredEntryId != null) {
        expect(s.candidateEntryIds, contains(s.offeredEntryId));
      }
    }
    // An entry is offered to at most one group.
    final offered = [
      for (final s in result)
        if (s.offeredEntryId != null) s.offeredEntryId,
    ];
    expect(offered.toSet(), hasLength(offered.length));
  });

  test('input order does not matter (seeded shuffles)', () {
    final txns = _mixedTxns();
    final entries = _mixedEntries();
    final expected = _shape(suggestLinks(txns: txns, entries: entries));
    final random = Random(7);
    for (var i = 0; i < 20; i++) {
      final t = List.of(txns)..shuffle(random);
      final e = List.of(entries)..shuffle(random);
      expect(_shape(suggestLinks(txns: t, entries: e)), expected);
    }
  });
}

List<LinkCandidateTxn> _mixedTxns() => [
  _txn('t1', holding: 'hold-a'),
  _txn('t2', holding: 'hold-b'),
  _txn('t3', holding: 'hold-a', date: _day.addDays(7)),
  _txn('t4', holding: 'hold-c', type: InvestmentTxnType.buy, paise: 100000),
  _txn('t5', holding: 'hold-c', type: InvestmentTxnType.charge, paise: 50),
  _txn(
    't6',
    holding: 'hold-c',
    type: InvestmentTxnType.dividendPayout,
    paise: 7000,
  ),
  _txn('t7', holding: 'hold-d', type: InvestmentTxnType.sell, paise: 90000),
];

List<LinkCandidateEntry> _mixedEntries() => [
  _entry('e1', preferred: 'hold-a'),
  _entry('e2', date: _day.addDays(1)),
  _entry('e3', date: _day.addDays(7), preferred: 'hold-a'),
  _entry('e4', paise: 100050, kind: TransactionKind.unclassified),
  _entry(
    'e5',
    paise: 7000,
    kind: TransactionKind.income,
    direction: EntryDirection.credit,
  ),
  _entry(
    'e6',
    paise: 90000,
    direction: EntryDirection.credit,
    date: _day.addDays(-2),
  ),
  _entry(
    'e7',
    paise: 90000,
    direction: EntryDirection.credit,
    date: _day.addDays(2),
  ),
  _entry('e8', kind: TransactionKind.expense),
];
