import 'package:expense_manager/features/imports/domain/duplicate_detection.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'engine_fixtures.dart';

void main() {
  group('strong imported identities', () {
    test('account/ref/date/amount/direction ignores edited user narration', () {
      final row = parsedRow(reference: ' REF-42 ');
      final result = _detect(
        [row],
        imported: [_evidence(parsedRow(reference: 'ref-42'))],
        ledger: [ledgerEntry(narration: 'Corrected by user')],
      ).single;
      expect(result.duplicateEntryId, 'existing');
      expect(result.explanation, contains('strong'));
      expect(row.narration, 'Corner shop');
    });

    test('changed account, date, amount or direction never strong-match', () {
      final source = parsedRow(reference: 'r1');
      for (final entry in [
        ledgerEntry(accountId: 'other'),
        ledgerEntry(date: '2026-09-11'),
        ledgerEntry(amount: 101),
        ledgerEntry(direction: EntryDirection.credit),
      ]) {
        final result = _detect(
          [source],
          imported: [_evidence(source)],
          ledger: [entry],
        ).single;
        expect(result.duplicateEntryId, isNull);
        expect(result.explanation, contains('disagrees'));
      }
      expect(
        _detect(
          [source],
          imported: [_evidence(source, accountId: 'other')],
          ledger: [ledgerEntry()],
        ).single.duplicateEntryId,
        isNull,
      );
    });

    test(
      'missing ledger or evidence, invalid evidence, manual source fail safe',
      () {
        final row = parsedRow(reference: 'r1');
        expect(
          _detect([row], imported: [_evidence(row)]).single.duplicateEntryId,
          isNull,
        );
        expect(
          _detect([row], ledger: [ledgerEntry()]).single.duplicateEntryId,
          isNull,
        );
        expect(
          _detect(
            [row],
            imported: [
              _evidence(
                parsedRow(
                  reference: 'r1',
                  issues: [const ImportIssue('bad', 'Bad extraction')],
                ),
              ),
            ],
            ledger: [ledgerEntry()],
          ).single.duplicateEntryId,
          isNull,
        );
        final manual = ledgerEntry(source: 'manual', batch: null);
        final result = _detect(
          [row],
          imported: [_evidence(row)],
          ledger: [manual],
        ).single;
        expect(result.duplicateEntryId, isNull);
        expect(result.manualEntryIds, ['existing']);
        expect(
          _detect(
            [row],
            imported: [_evidence(row)],
            ledger: [ledgerEntry(source: 'manual')],
          ).single.duplicateEntryId,
          isNull,
        );
      },
    );

    test(
      'stale evidence cannot suppress a new row matching the edited ledger',
      () {
        final result = _detect(
          [parsedRow(amount: 200, reference: 'new')],
          imported: [_evidence(parsedRow(reference: 'old'))],
          ledger: [ledgerEntry(amount: 200)],
        ).single;
        expect(result.duplicateEntryId, isNull);
      },
    );

    test('valid import provenance does not require a retained batch ID', () {
      final row = parsedRow(reference: 'r1');
      expect(
        _detect(
          [row],
          imported: [_evidence(row)],
          ledger: [ledgerEntry(batch: null)],
        ).single.duplicateEntryId,
        'existing',
      );
    });

    test(
      'same ref shared by real identical payments consumes distinct IDs',
      () {
        final rows = [
          parsedRow(reference: 'r1'),
          parsedRow(ordinal: 1, reference: 'r1'),
        ];
        final noHistory = _detect(rows);
        expect(noHistory.map((match) => match.duplicateEntryId), [null, null]);
        final result = _detect(
          rows,
          imported: [
            _evidence(rows[0], id: 'first'),
            _evidence(rows[1], id: 'second'),
          ],
          ledger: [
            ledgerEntry(id: 'first'),
            ledgerEntry(id: 'second'),
          ],
        );
        expect(result.map((match) => match.duplicateEntryId), [
          'first',
          'second',
        ]);
      },
    );

    test(
      'one strongly identified occurrence never suppresses two incoming rows',
      () {
        final row = parsedRow(reference: 'r1');
        final result = _detect(
          [row, parsedRow(ordinal: 1, reference: 'r1')],
          imported: [_evidence(row)],
          ledger: [ledgerEntry()],
        );
        expect(result.map((match) => match.duplicateEntryId), [
          'existing',
          null,
        ]);
      },
    );

    test(
      'conflicting reference reuse across evidence is explicitly ambiguous',
      () {
        final row = parsedRow(reference: 'r1');
        final result = _detect(
          [row],
          imported: [
            _evidence(row),
            _evidence(parsedRow(reference: 'r1', amount: 200), id: 'conflict'),
          ],
          ledger: [
            ledgerEntry(),
            ledgerEntry(id: 'conflict', amount: 200),
          ],
        ).single;
        expect(result.duplicateEntryId, isNull);
        expect(result.explanation, contains('Ambiguous reused reference'));
      },
    );

    test(
      'conflicting current rows and stale source refs are also ambiguous',
      () {
        final row = parsedRow(reference: 'r1');
        final result = _detect(
          [row, parsedRow(ordinal: 1, reference: 'r1', amount: 200)],
          imported: [_evidence(row)],
          ledger: [ledgerEntry()],
        );
        expect(result.map((match) => match.duplicateEntryId), [null, null]);
        expect(
          result.every((match) => match.explanation.contains('Ambiguous')),
          isTrue,
        );
        final stale = _detect(
          [row],
          imported: [
            _evidence(row),
            _evidence(
              parsedRow(reference: 'r1', date: '2026-09-11'),
              id: 'gone',
            ),
          ],
          ledger: [ledgerEntry()],
        ).single;
        expect(stale.duplicateEntryId, isNull);
        expect(stale.explanation, contains('Ambiguous'));
      },
    );

    test(
      'reference-free row does not weak-match ambiguous imported references',
      () {
        final result = _detect(
          [parsedRow()],
          imported: [
            _evidence(parsedRow(reference: 'r1')),
            _evidence(parsedRow(reference: 'r1', amount: 200), id: 'conflict'),
          ],
          ledger: [
            ledgerEntry(),
            ledgerEntry(id: 'conflict', amount: 200),
          ],
        ).single;
        expect(result.duplicateEntryId, isNull);
      },
    );

    test('other accounts do not make a reference ambiguous', () {
      final row = parsedRow(reference: 'r1');
      final result = _detect(
        [row],
        imported: [
          _evidence(row),
          _evidence(
            parsedRow(reference: 'r1', amount: 200),
            id: 'other',
            accountId: 'other',
          ),
        ],
        ledger: [
          ledgerEntry(),
          ledgerEntry(id: 'other', accountId: 'other', amount: 200),
        ],
      ).single;
      expect(result.duplicateEntryId, 'existing');
    });
  });

  group('overlap occurrences', () {
    test('two genuine identical payments survive then overlap adds zero', () {
      final rows = [parsedRow(), parsedRow(ordinal: 1)];
      expect(_detect(rows).map((match) => match.duplicateEntryId), [
        null,
        null,
      ]);
      final result = _detect(
        rows,
        imported: [
          _evidence(rows[0], id: 'a'),
          _evidence(rows[1], id: 'b'),
        ],
        ledger: [
          ledgerEntry(id: 'a'),
          ledgerEntry(id: 'b'),
        ],
      );
      expect(result.map((match) => match.duplicateEntryId), ['a', 'b']);
    });

    test('overlapping historical batches count distinct ENTRY ids only', () {
      final row = parsedRow();
      final result = _detect(
        [row, parsedRow(ordinal: 1), parsedRow(ordinal: 2)],
        imported: [
          _evidence(row, id: 'a'),
          _evidence(parsedRow(ordinal: 12), id: 'a'),
          _evidence(parsedRow(ordinal: 20), id: 'a'),
          _evidence(row, id: 'b'),
        ],
        ledger: [
          ledgerEntry(id: 'a'),
          ledgerEntry(id: 'b'),
        ],
      );
      expect(result.map((match) => match.duplicateEntryId), ['a', 'b', null]);
    });

    test('strong and weak share one used set for the same distinct entry', () {
      final history = parsedRow(reference: 'r1');
      final result = _detect(
        [parsedRow(reference: 'r1'), parsedRow(ordinal: 1)],
        imported: [_evidence(history), _evidence(parsedRow())],
        ledger: [ledgerEntry()],
      );
      expect(result.map((match) => match.duplicateEntryId), ['existing', null]);
    });

    test(
      'strong reservations happen before weak matching regardless of order',
      () {
        final result = _detect(
          [parsedRow(), parsedRow(ordinal: 1, reference: 'r1')],
          imported: [_evidence(parsedRow(reference: 'r1'))],
          ledger: [ledgerEntry()],
        );
        expect(result.map((match) => match.duplicateEntryId), [
          null,
          'existing',
        ]);
      },
    );

    test(
      'mixed strong and weak evidence still covers every existing occurrence',
      () {
        final result = _detect(
          [
            parsedRow(reference: 'r1'),
            parsedRow(ordinal: 1),
            parsedRow(ordinal: 2),
          ],
          imported: [
            _evidence(parsedRow(reference: 'r1'), id: 'a'),
            _evidence(parsedRow(), id: 'a'),
            _evidence(parsedRow(), id: 'b'),
          ],
          ledger: [
            ledgerEntry(id: 'a'),
            ledgerEntry(id: 'b'),
          ],
        );
        expect(result.map((match) => match.duplicateEntryId), ['a', 'b', null]);
      },
    );

    test('weak matching folds whitespace/case but preserves digits and punctuation', () {
      final old = parsedRow(narration: '  CORNER\n SHOP 42 ');
      expect(
        _detect(
          [parsedRow(narration: 'corner shop 42')],
          imported: [_evidence(old)],
          ledger: [ledgerEntry()],
        ).single.duplicateEntryId,
        'existing',
      );
      for (final narration in [
        'corner shop 43',
        'corner-shop 42',
        'corner shop',
        '',
      ]) {
        expect(
          _detect(
            [parsedRow(narration: narration)],
            imported: [_evidence(old)],
            ledger: [ledgerEntry()],
          ).single.duplicateEntryId,
          isNull,
        );
      }
    });

    test(
      'different nonempty refs never weak-match even identical narration',
      () {
        final result = _detect(
          [parsedRow(reference: 'new')],
          imported: [_evidence(parsedRow(reference: 'old'))],
          ledger: [ledgerEntry()],
        ).single;
        expect(result.duplicateEntryId, isNull);
      },
    );

    test(
      'weak matching requires exact date, amount, direction, and account',
      () {
        final old = parsedRow();
        for (final row in [
          parsedRow(date: '2026-09-11'),
          parsedRow(amount: 101),
          parsedRow(direction: EntryDirection.credit),
        ]) {
          expect(
            _detect(
              [row],
              imported: [_evidence(old)],
              ledger: [ledgerEntry()],
            ).single.duplicateEntryId,
            isNull,
          );
        }
        expect(
          _detect(
            [old],
            imported: [_evidence(old, accountId: 'other')],
            ledger: [ledgerEntry()],
          ).single.duplicateEntryId,
          isNull,
        );
      },
    );

    test('empty narrations do not provide weak identity', () {
      expect(
        _detect(
          [parsedRow(narration: '')],
          imported: [_evidence(parsedRow(narration: ''))],
          ledger: [ledgerEntry()],
        ).single.duplicateEntryId,
        isNull,
      );
    });
  });

  group('manual suggestions only', () {
    test(
      'same account, exact positive amount/direction, dates within 2 days',
      () {
        final result = _detect(
          [parsedRow()],
          ledger: [
            ledgerEntry(
              id: 'before',
              source: 'manual',
              batch: null,
              date: '2026-09-08',
            ),
            ledgerEntry(
              id: 'after',
              source: 'manual',
              batch: null,
              date: '2026-09-12',
            ),
            ledgerEntry(id: 'same', source: 'manual', batch: null),
            ledgerEntry(
              id: 'outside',
              source: 'manual',
              batch: null,
              date: '2026-09-13',
            ),
            ledgerEntry(
              id: 'other',
              source: 'manual',
              batch: null,
              accountId: 'other',
            ),
            ledgerEntry(
              id: 'amount',
              source: 'manual',
              batch: null,
              amount: 101,
            ),
            ledgerEntry(
              id: 'direction',
              source: 'manual',
              batch: null,
              direction: EntryDirection.credit,
            ),
            ledgerEntry(id: 'import'),
            ledgerEntry(id: 'batch-manual', source: 'manual'),
          ],
        ).single;
        expect(result.duplicateEntryId, isNull);
        expect(result.manualEntryIds, ['after', 'before', 'same']);
        expect(result.explanation, contains('never auto-deleted'));
        expect(() => result.manualEntryIds.clear(), throwsUnsupportedError);
      },
    );

    test(
      'manual evidence for a prior match is not an imported auto-duplicate',
      () {
        final row = parsedRow();
        final result = _detect(
          [row],
          imported: [_evidence(row)],
          ledger: [ledgerEntry(source: 'manual', batch: null)],
        ).single;
        expect(result.duplicateEntryId, isNull);
        expect(result.manualEntryIds, ['existing']);
      },
    );

    test('includes derived entries within 2 days in manualEntryIds with updated explanation', () {
      final result = _detect(
        [parsedRow(direction: EntryDirection.credit)],
        ledger: [
          ledgerEntry(
            id: 'derived-same',
            source: 'derived',
            batch: 'batch-bank',
            direction: EntryDirection.credit,
          ),
          ledgerEntry(
            id: 'derived-2d',
            source: 'derived',
            batch: 'batch-bank',
            date: '2026-09-12',
            direction: EntryDirection.credit,
          ),
          ledgerEntry(
            id: 'derived-outside',
            source: 'derived',
            batch: 'batch-bank',
            date: '2026-09-13',
            direction: EntryDirection.credit,
          ),
          ledgerEntry(
            id: 'derived-other-acc',
            source: 'derived',
            batch: 'batch-bank',
            accountId: 'other',
            direction: EntryDirection.credit,
          ),
          ledgerEntry(
            id: 'derived-wrong-dir',
            source: 'derived',
            batch: 'batch-bank',
            direction: EntryDirection.debit,
          ),
          ledgerEntry(
            id: 'derived-wrong-amt',
            source: 'derived',
            batch: 'batch-bank',
            amount: 101,
            direction: EntryDirection.credit,
          ),
        ],
      ).single;
      expect(result.duplicateEntryId, isNull);
      expect(result.manualEntryIds, ['derived-2d', 'derived-same']);
      expect(
        result.explanation,
        contains(
          'Possible manual or derived entries within 2 days; user confirmation required, never auto-deleted.',
        ),
      );
    });

    test('invalid rows get neither matches nor suggestions', () {
      for (final row in [
        parsedRow(amount: 0),
        parsedRow(amount: -1),
        parsedRow(date: null),
        parsedRow(amount: null),
        parsedRow(direction: null),
        parsedRow(issues: [const ImportIssue('bad', 'Bad')]),
      ]) {
        final result = _detect(
          [row],
          imported: [_evidence(row)],
          ledger: [ledgerEntry(source: 'manual', batch: null)],
        ).single;
        expect(result.duplicateEntryId, isNull);
        expect(result.manualEntryIds, isEmpty);
        expect(result.explanation, contains('Invalid row'));
      }
    });
  });

  test(
    'output follows input order and never mutates caller-owned lists or legs',
    () {
      final rows = [parsedRow(ordinal: 8), parsedRow(ordinal: 3)];
      final evidence = [
        _evidence(parsedRow(), id: 'z'),
        _evidence(parsedRow(), id: 'a'),
      ];
      final ledger = [ledgerEntry(id: 'z'), ledgerEntry(id: 'a')];
      final result = _detect(rows, imported: evidence, ledger: ledger);
      expect(result.map((match) => match.ordinal), [8, 3]);
      expect(result.map((match) => match.duplicateEntryId), ['a', 'z']);
      expect(rows.map((row) => row.ordinal), [8, 3]);
      expect(evidence.map((item) => item.entryId), ['z', 'a']);
      expect(ledger.map((entry) => entry.id), ['z', 'a']);
      expect(ledger.every((entry) => entry.linkGroupId == null), isTrue);
      expect(() => result.clear(), throwsUnsupportedError);
    },
  );
}

ExistingImportedRow _evidence(
  ParsedRow row, {
  String id = 'existing',
  String accountId = 'bank',
}) => ExistingImportedRow(entryId: id, accountId: accountId, row: row);

List<RowMatch> _detect(
  List<ParsedRow> rows, {
  List<ExistingImportedRow> imported = const [],
  List<LedgerTransaction> ledger = const [],
  String accountId = 'bank',
  // ignore: unused_element_parameter, kept in _detect signature per TASK-025 Lead answer 2.
  AccountType accountType = AccountType.bank,
}) => detectRowMatches(
  accountId: accountId,
  rows: rows,
  imported: imported,
  ledger: ledger,
);
