import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/pairing.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'engines/engine_fixtures.dart';

void main() {
  group('moved card-payment scenarios', () {
    test(
      'cash debit suggests unlinked card credit payments on +/-5 day boundary',
      () {
        final row = parsedRow();
        final result = _pairs(
          [row],
          candidates: [
            ledgerEntry(
              id: 'earlier',
              accountId: 'card',
              date: '2026-09-05',
              direction: EntryDirection.credit,
              source: 'import',
            ),
            ledgerEntry(
              id: 'later',
              accountId: 'card',
              date: '2026-09-15',
              direction: EntryDirection.credit,
              source: 'import',
            ),
          ],
        ).single;
        expect(result.ordinal, 0);
        expect(result.candidates.map((c) => c.entryId), ['earlier', 'later']);
        expect(
          result.candidates.every((c) => c.kind == TransactionKind.cardPayment),
          isTrue,
        );
        expect(() => result.candidates.clear(), throwsUnsupportedError);
      },
    );

    test(
      'unclassified imported card credit is suggested but manual is excluded',
      () {
        final result = _pairs(
          [parsedRow()],
          candidates: [
            ledgerEntry(
              id: 'imported',
              accountId: 'card',
              direction: EntryDirection.credit,
              source: 'import',
            ),
            ledgerEntry(
              id: 'manual',
              accountId: 'card',
              direction: EntryDirection.credit,
              source: 'manual',
              batch: null,
            ),
          ],
        ).single;
        expect(result.candidates.map((c) => c.entryId), ['imported']);
      },
    );

    test('card credit suggests cash-like payment debits, never expenses', () {
      final result = _pairs(
        [parsedRow(direction: EntryDirection.credit)],
        accountId: 'card',
        accountType: AccountType.creditCard,
        candidates: [
          ledgerEntry(id: 'bank-import', source: 'import'),
          ledgerEntry(
            id: 'expense',
            kind: TransactionKind.expense,
            source: 'import',
          ),
          ledgerEntry(
            id: 'wallet-import',
            accountId: 'wallet',
            source: 'import',
          ),
        ],
      ).single;
      expect(result.candidates.map((c) => c.entryId), [
        'bank-import',
        'wallet-import',
      ]);
      expect(
        result.candidates.every((c) => c.kind == TransactionKind.cardPayment),
        isTrue,
      );
    });

    test('linked, classified, manual, and wrong direction/date/amount/account excluded', () {
      final result = _pairs(
        [parsedRow()],
        candidates: [
          ledgerEntry(
            id: 'linked',
            accountId: 'card',
            direction: EntryDirection.credit,
            kind: TransactionKind.cardPayment,
            link: 'linked',
            source: 'import',
          ),
          ledgerEntry(
            id: 'refund',
            accountId: 'card',
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            source: 'import',
          ),
          ledgerEntry(
            id: 'refund-link',
            accountId: 'card',
            direction: EntryDirection.credit,
            original: 'purchase',
            source: 'import',
          ),
          ledgerEntry(
            id: 'transfer',
            accountId: 'card',
            direction: EntryDirection.credit,
            kind: TransactionKind.transfer,
            link: 'link-tr',
            source: 'import',
          ),
          ledgerEntry(
            id: 'expense',
            accountId: 'card',
            kind: TransactionKind.expense,
            source: 'import',
          ),
          ledgerEntry(
            id: 'debit',
            accountId: 'card',
            direction: EntryDirection.debit,
            source: 'import',
          ),
          ledgerEntry(
            id: 'late',
            accountId: 'card',
            direction: EntryDirection.credit,
            date: '2026-09-16',
            source: 'import',
          ),
          ledgerEntry(
            id: 'amount',
            accountId: 'card',
            direction: EntryDirection.credit,
            amount: 101,
            source: 'import',
          ),
          ledgerEntry(
            id: 'same-account',
            direction: EntryDirection.credit,
            source: 'import',
          ),
          ledgerEntry(
            id: 'unknown-account',
            accountId: 'unknown',
            direction: EntryDirection.credit,
            source: 'import',
          ),
          ledgerEntry(
            id: 'manual',
            accountId: 'card',
            direction: EntryDirection.credit,
            source: 'manual',
            batch: null,
          ),
        ],
      );
      expect(result, isEmpty);
    });

    test(
      'cash credits and card purchases never suggest card payment pairs',
      () {
        expect(
          _pairs(
            [parsedRow(direction: EntryDirection.credit)],
            candidates: [
              ledgerEntry(
                accountId: 'card',
                direction: EntryDirection.debit,
                source: 'import',
              ),
            ],
          ),
          isEmpty,
        );
        expect(
          _pairs(
            [parsedRow(direction: EntryDirection.debit)],
            accountId: 'card',
            accountType: AccountType.creditCard,
            candidates: [
              ledgerEntry(
                accountId: 'bank',
                direction: EntryDirection.credit,
                source: 'import',
              ),
            ],
          ),
          isEmpty,
        );
      },
    );
  });

  group('pairing eligibility and boundaries', () {
    test('invalid rows get no pair suggestions', () {
      for (final row in [
        parsedRow(amount: 0),
        parsedRow(amount: -1),
        parsedRow(date: null),
        parsedRow(amount: null),
        parsedRow(direction: null),
        parsedRow(issues: [const ImportIssue('bad', 'Bad')]),
      ]) {
        final result = _pairs(
          [row],
          candidates: [
            ledgerEntry(
              id: 'card-credit',
              accountId: 'card',
              direction: EntryDirection.credit,
              source: 'import',
            ),
          ],
        );
        expect(result, isEmpty);
      }
    });

    test('bank debit day 1 suggests card credit day 4 as cardPayment', () {
      final result = _pairs(
        [parsedRow(date: '2026-09-01')],
        candidates: [
          ledgerEntry(
            id: 'card-credit',
            accountId: 'card',
            date: '2026-09-04',
            direction: EntryDirection.credit,
            source: 'import',
          ),
        ],
      ).single;
      expect(result.candidates, const [
        PairCandidate(
          entryId: 'card-credit',
          accountId: 'card',
          kind: TransactionKind.cardPayment,
          score: 2,
        ),
      ]);
    });

    test('day 7 (6 days apart) yields no pair suggestion', () {
      final result = _pairs(
        [parsedRow(date: '2026-09-01')],
        candidates: [
          ledgerEntry(
            id: 'day-7',
            accountId: 'card',
            date: '2026-09-07',
            direction: EntryDirection.credit,
            source: 'import',
          ),
        ],
      );
      expect(result, isEmpty);
    });

    test(
      'unequal amount, same account, card-to-card, and loan-to-card yield none',
      () {
        expect(
          _pairs(
            [parsedRow(amount: 500)],
            candidates: [
              ledgerEntry(
                id: 'diff-amt',
                accountId: 'card',
                amount: 501,
                direction: EntryDirection.credit,
                source: 'import',
              ),
            ],
          ),
          isEmpty,
        );
        expect(
          _pairs(
            [parsedRow()],
            candidates: [
              ledgerEntry(
                id: 'same-acc',
                accountId: 'bank',
                direction: EntryDirection.credit,
                source: 'import',
              ),
            ],
          ),
          isEmpty,
        );
        expect(
          _pairs(
            [parsedRow()],
            accountId: 'card',
            accountType: AccountType.creditCard,
            candidates: [
              ledgerEntry(
                id: 'other-card',
                accountId: 'card2',
                direction: EntryDirection.credit,
                source: 'import',
              ),
            ],
          ),
          isEmpty,
        );
        expect(
          _pairs(
            [parsedRow()],
            accountId: 'loan',
            accountType: AccountType.loan,
            candidates: [
              ledgerEntry(
                id: 'to-card',
                accountId: 'card',
                direction: EntryDirection.credit,
                source: 'import',
              ),
            ],
          ),
          isEmpty,
        );
      },
    );

    test('transfer between bank accounts and cash-like accounts', () {
      final result = _pairs(
        [parsedRow()],
        candidates: [
          ledgerEntry(
            id: 'bank2-credit',
            accountId: 'bank2',
            direction: EntryDirection.credit,
            source: 'import',
          ),
          ledgerEntry(
            id: 'loan-credit',
            accountId: 'loan',
            direction: EntryDirection.credit,
            source: 'import',
          ),
        ],
      ).single;
      expect(result.candidates.map((c) => c.entryId), [
        'bank2-credit',
        'loan-credit',
      ]);
      expect(
        result.candidates.every((c) => c.kind == TransactionKind.transfer),
        isTrue,
      );
    });

    test('classified (cardPayment, transfer, expense, refund) and manual candidates excluded', () {
      final result = _pairs(
        [parsedRow()],
        candidates: [
          ledgerEntry(
            id: 'cp',
            accountId: 'card',
            direction: EntryDirection.credit,
            kind: TransactionKind.cardPayment,
            link: 'l1',
            source: 'import',
          ),
          ledgerEntry(
            id: 'tr',
            accountId: 'bank2',
            direction: EntryDirection.credit,
            kind: TransactionKind.transfer,
            link: 'l2',
            source: 'import',
          ),
          ledgerEntry(
            id: 'exp',
            accountId: 'bank2',
            direction: EntryDirection.debit,
            kind: TransactionKind.expense,
            source: 'import',
          ),
          ledgerEntry(
            id: 'ref',
            accountId: 'card',
            direction: EntryDirection.credit,
            kind: TransactionKind.refund,
            source: 'import',
          ),
          ledgerEntry(
            id: 'man',
            accountId: 'card',
            direction: EntryDirection.credit,
            source: 'manual',
            batch: null,
          ),
        ],
      );
      expect(result, isEmpty);
    });

    test('ineligible draft rows (non-create, classified, or with movement) get none', () {
      final row = parsedRow();
      final candidate = ledgerEntry(
        id: 'card-credit',
        accountId: 'card',
        direction: EntryDirection.credit,
        source: 'import',
      );
      for (final decision in [
        RowDecision(action: RowAction.skipDuplicate, matchedEntryId: 'e1'),
        RowDecision(action: RowAction.adoptExisting, matchedEntryId: 'e1'),
        RowDecision(action: RowAction.skipUser),
        RowDecision(action: RowAction.create, kind: TransactionKind.expense),
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            kind: TransactionKind.cardPayment,
            counterAccountId: 'card',
          ),
        ),
      ]) {
        expect(
          _pairs([row], decisions: {0: decision}, candidates: [candidate]),
          isEmpty,
        );
      }
    });

    test('missing decision for a row throws ArgumentError', () {
      expect(
        () => suggestPairs(
          accountId: 'bank',
          accountType: AccountType.bank,
          rows: [parsedRow(ordinal: 0)],
          decisions: const {},
          candidates: const [],
          accounts: [account('bank', AccountType.bank)],
          accountLast4: const {},
        ),
        throwsArgumentError,
      );
    });
  });

  group('scoring, ranking, and multi-row behavior', () {
    test('last-4 and keyword ranking order', () {
      final row = parsedRow(narration: 'AUTOPAY BILLDESK CARD 4321');
      final result = _pairs(
        [row],
        accountLast4: const {'bank': '1111', 'card': '4321', 'card2': '9999'},
        candidates: [
          // +0 last4, +2 (row has keyword), +(5-4)=1 -> 3
          ledgerEntry(
            id: 'far-no-last4',
            accountId: 'card2',
            date: '2026-09-14',
            direction: EntryDirection.credit,
            narration: 'PAYMENT RECEIVED',
            source: 'import',
          ),
          // +0 last4, +2 (row has keyword), +(5-0)=5 -> 7
          ledgerEntry(
            id: 'same-day-no-last4',
            accountId: 'card2',
            date: '2026-09-10',
            direction: EntryDirection.credit,
            narration: 'ONLINE',
            source: 'import',
          ),
          // +3 (row has card last4), +2 (keyword), +(5-1)=4 -> 9
          ledgerEntry(
            id: 'last4-day1',
            accountId: 'card',
            date: '2026-09-11',
            direction: EntryDirection.credit,
            narration: 'THANK YOU',
            source: 'import',
          ),
          // +3 (candidate has bank last4) + +2 (keyword) + +(5-0)=5 -> 10
          ledgerEntry(
            id: 'last4-same-day',
            accountId: 'card',
            date: '2026-09-10',
            direction: EntryDirection.credit,
            narration: 'FROM 1111',
            source: 'import',
          ),
        ],
      ).single;
      expect(result.candidates.map((c) => (c.entryId, c.score)), [
        ('last4-same-day', 10),
        ('last4-day1', 9),
        ('same-day-no-last4', 7),
        ('far-no-last4', 3),
      ]);
    });

    test('candidate narration matching draft last4 and all keywords add at most +2', () {
      final row = parsedRow(narration: 'NEFT TRANSFER');
      final result = _pairs(
        [row],
        accountLast4: const {'bank': '1234', 'bank2': '5678'},
        candidates: [
          // candidate contains draft's last4 (+3), whitespace-collapsed keyword (+2), day diff 0 (+5) -> 10
          ledgerEntry(
            id: 'cand-a',
            accountId: 'bank2',
            date: '2026-09-10',
            direction: EntryDirection.credit,
            narration: 'CC   PAYMENT\nFROM 1234 THANK YOU',
            source: 'import',
          ),
          // candidate has no last4 (+0), keyword 'credit card' (+2), day diff 0 (+5) -> 7
          ledgerEntry(
            id: 'cand-b',
            accountId: 'bank2',
            date: '2026-09-10',
            direction: EntryDirection.credit,
            narration: 'Credit Card BillDesk',
            source: 'import',
          ),
          // candidate has neither (+0), day diff 0 (+5) -> 5
          ledgerEntry(
            id: 'cand-c',
            accountId: 'bank2',
            date: '2026-09-10',
            direction: EntryDirection.credit,
            narration: 'MISC CREDIT',
            source: 'import',
          ),
        ],
      ).single;
      expect(result.candidates.map((c) => (c.entryId, c.score)), [
        ('cand-a', 10),
        ('cand-b', 7),
        ('cand-c', 5),
      ]);
    });

    test('cred matches whole word only and does not match CREDITED', () {
      final row = parsedRow(narration: 'TRANSFER OUT');
      final result = _pairs(
        [row],
        candidates: [
          ledgerEntry(
            id: 'credited',
            accountId: 'bank2',
            direction: EntryDirection.credit,
            narration: 'AMOUNT CREDITED TO ACCOUNT',
            source: 'import',
          ),
          ledgerEntry(
            id: 'cred-app',
            accountId: 'bank2',
            direction: EntryDirection.credit,
            narration: 'UPI/CRED/BILL',
            source: 'import',
          ),
        ],
      ).single;
      expect(result.candidates.map((c) => (c.entryId, c.score)), [
        ('cred-app', 7),
        ('credited', 5),
      ]);
    });

    test('two equal candidates both listed in entryId order, and shared across rows', () {
      final result = _pairs(
        [
          parsedRow(ordinal: 0, narration: 'TXN A'),
          parsedRow(ordinal: 1, narration: 'TXN B'),
        ],
        candidates: [
          ledgerEntry(
            id: 'z-cand',
            accountId: 'card',
            direction: EntryDirection.credit,
            narration: 'PAYMENT',
            source: 'import',
          ),
          ledgerEntry(
            id: 'a-cand',
            accountId: 'card',
            direction: EntryDirection.credit,
            narration: 'PAYMENT',
            source: 'import',
          ),
        ],
      );
      expect(result.map((s) => s.ordinal), [0, 1]);
      expect(result[0].candidates.map((c) => c.entryId), ['a-cand', 'z-cand']);
      expect(result[1].candidates.map((c) => c.entryId), ['a-cand', 'z-cand']);
    });
  });
}

List<PairSuggestion> _pairs(
  List<ParsedRow> rows, {
  Map<int, RowDecision>? decisions,
  List<LedgerTransaction> candidates = const [],
  String accountId = 'bank',
  AccountType accountType = AccountType.bank,
  Map<String, String> accountLast4 = const {},
}) => suggestPairs(
  accountId: accountId,
  accountType: accountType,
  rows: rows,
  decisions:
      decisions ??
      {for (final row in rows) row.ordinal: RowDecision.defaultFor(row)},
  candidates: candidates,
  accounts: [
    account('bank', AccountType.bank),
    account('bank2', AccountType.bank),
    account('card', AccountType.creditCard),
    account('card2', AccountType.creditCard),
    account('wallet', AccountType.wallet),
    account('loan', AccountType.loan),
  ],
  accountLast4: accountLast4,
);
