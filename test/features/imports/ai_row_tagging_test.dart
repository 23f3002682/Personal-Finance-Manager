import 'dart:math';

import 'package:expense_manager/features/imports/domain/ai_row_tagging.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/services/statement_ai_extractor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_row_tagging.dart';

// TASK-037 rules 1–9. All statement content is invented.

RowsProposal _validate(
  RowTaggingFixture f,
  Map<String, Object?> answer, {
  ExtractedDocument? doc,
  DateOrder order = DateOrder.dayFirst,
}) => validateRowTagging(
  answer,
  doc: doc ?? f.doc,
  sent: rowsRequestFor(f.doc)!.sent,
  statementType: f.statementType,
  dateOrder: order,
);

RowsRejection? _reason(RowsProposal p) => p is RowsRejected ? p.reason : null;

ParsedStatement _statement(RowsProposal p) {
  expect(p, isA<RowsAccepted>());
  return (p as RowsAccepted).statement;
}

List<Object?> _rows(Map<String, Object?> answer) =>
    answer['rows']! as List<Object?>;

Map<String, Object?> _row(Map<String, Object?> answer, int i) =>
    _rows(answer)[i]! as Map<String, Object?>;

Map<String, Object?> _pointer(Map<String, Object?> json, String key) =>
    json[key]! as Map<String, Object?>;

void main() {
  late RowTaggingFixture bank;
  setUp(() => bank = bankFixture());

  test('the bank fixture answer is accepted with parser id', () {
    final statement = _statement(_validate(bank, bank.correctAnswer()));
    expect(statement.parserId, aiRowsParserId);
    expect(statement.rows, hasLength(5));
    expect(statement.issues, isEmpty);
    expect(statement.cardDue, isNull);
    expect(statement.metadata.totalDebits, isNull);
    expect(statement.metadata.totalCredits, isNull);
  });

  group('rule 1: schema', () {
    void expectSchema(Map<String, Object?> answer) =>
        expect(_reason(_validate(bank, answer)), RowsRejection.schema);

    test('an extra key in a row (amountValue: 999)', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['amountValue'] = 999;
      expectSchema(answer);
    });

    test('an extra key in a row (direction: debit)', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['direction'] = 'debit';
      expectSchema(answer);
    });

    test('an extra top-level key', () {
      expectSchema(bank.correctAnswer()..['statementType'] = 'bank');
    });

    test('an extra key in a pointer', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'amount')['value'] = '1,250.50';
      expectSchema(answer);
    });

    test('a double where an int is required (word: 3.0)', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'amount')['word'] = 3.0;
      expectSchema(answer);
    });

    test('a double count', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'date')['count'] = 1.0;
      expectSchema(answer);
    });

    test('a null optional pointer (top level and in a row)', () {
      expectSchema(bank.correctAnswer()..['openingBalance'] = null);
      final answer = bank.correctAnswer();
      _row(answer, 0)['balance'] = null;
      expectSchema(answer);
    });

    test('missing rows or otherLines', () {
      expectSchema(bank.correctAnswer()..remove('rows'));
      expectSchema(bank.correctAnswer()..remove('otherLines'));
    });

    test('a row missing lines, date or amount', () {
      for (final key in ['lines', 'date', 'amount']) {
        final answer = bank.correctAnswer();
        _row(answer, 0).remove(key);
        expectSchema(answer);
      }
    });

    test('2,001 rows', () {
      final answer = bank.correctAnswer();
      final row = _row(answer, 0);
      answer['rows'] = List<Object?>.filled(2001, row);
      expectSchema(answer);
    });

    test('2,001 otherLines', () {
      expectSchema(
        bank.correctAnswer()
          ..['otherLines'] = List<Object?>.filled(2001, 'p1l1'),
      );
    });

    test('7 lines in one row, and no lines', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['lines'] = [for (var i = 1; i <= 7; i++) 'p2l$i'];
      expectSchema(answer);
      final empty = bank.correctAnswer();
      _row(empty, 0)['lines'] = <Object?>[];
      expectSchema(empty);
    });

    test('pointer counts out of range', () {
      for (final (key, count) in [
        ('date', 4),
        ('date', 0),
        ('amount', 3),
        ('balance', 3),
      ]) {
        final answer = bank.correctAnswer();
        _pointer(_row(answer, 0), key)['count'] = count;
        expectSchema(answer);
      }
      final opening = bank.correctAnswer();
      _pointer(opening, 'openingBalance')['count'] = 3;
      expectSchema(opening);
      final period = bank.correctAnswer();
      _pointer(period, 'periodStart')['count'] = 4;
      expectSchema(period);
    });

    test('a non-String id or a non-String map key', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['lines'] = <Object?>[3];
      expectSchema(answer);
      final keyed = bank.correctAnswer();
      _rows(keyed)[0] = <Object?, Object?>{
        1: 'x',
        'lines': ['p2l3'],
        'date': {'line': 'p2l3', 'word': 0, 'count': 1},
        'amount': {'line': 'p2l3', 'word': 3, 'count': 1},
      };
      expectSchema(keyed);
    });
  });

  group('rule 2: unknownLine', () {
    test('a line id that was not sent (p9l1)', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['lines'] = ['p9l1'];
      expect(_reason(_validate(bank, answer)), RowsRejection.unknownLine);
    });

    test('a malformed id (page1line2)', () {
      final answer = bank.correctAnswer()..['otherLines'] = ['page1line2'];
      expect(_reason(_validate(bank, answer)), RowsRejection.unknownLine);
    });

    test('ids that only look close (p01l1, p1l0, P1L1)', () {
      for (final id in ['p01l1', 'p1l0', 'P1L1', ' p1l1']) {
        final answer = bank.correctAnswer()..['otherLines'] = [id];
        expect(_reason(_validate(bank, answer)), RowsRejection.unknownLine);
      }
    });

    test('a pointer on a line past the end of a page', () {
      final answer = bank.correctAnswer();
      _pointer(answer, 'closingBalance')['line'] = 'p1l99';
      expect(_reason(_validate(bank, answer)), RowsRejection.unknownLine);
    });
  });

  group('rule 3: lineReused', () {
    test('a line claimed by two rows', () {
      final answer = bank.correctAnswer();
      final second = _row(answer, 1);
      second['lines'] = [
        ...(second['lines']! as List<Object?>),
        ...(_row(answer, 2)['lines']! as List<Object?>),
      ];
      expect(_reason(_validate(bank, answer)), RowsRejection.lineReused);
    });

    test('a line twice in one row', () {
      final answer = bank.correctAnswer();
      final row = _row(answer, 0);
      row['lines'] = [
        ...(row['lines']! as List<Object?>),
        bank.rows[0].lines[0],
      ];
      expect(_reason(_validate(bank, answer)), RowsRejection.lineReused);
    });

    test('a line in a row and in otherLines', () {
      final answer = bank.correctAnswer();
      (answer['otherLines']! as List<Object?>).add(bank.rows[2].lines.first);
      expect(_reason(_validate(bank, answer)), RowsRejection.lineReused);
    });

    test('a line twice in otherLines', () {
      final answer = bank.correctAnswer();
      final others = answer['otherLines']! as List<Object?>;
      others.add(others.first);
      expect(_reason(_validate(bank, answer)), RowsRejection.lineReused);
    });

    test('a summary pointer on a row line', () {
      final answer = bank.correctAnswer()
        ..['closingBalance'] = pointerJson(bank.rows[4].balance!);
      expect(_reason(_validate(bank, answer)), RowsRejection.lineReused);
    });
  });

  group('rule 4: badRowShape', () {
    test('a row spanning two pages', () {
      final answer = bank.correctAnswer();
      // p3l1 is the repeated header on page 3; no row uses it.
      _row(answer, 2)['lines'] = [bank.rows[2].lines.first, 'p3l1'];
      expect(_reason(_validate(bank, answer)), RowsRejection.badRowShape);
    });

    test('decreasing lines', () {
      final answer = bank.correctAnswer();
      // p2l1 is the header above the row.
      _row(answer, 0)['lines'] = [bank.rows[0].lines.first, 'p2l1'];
      expect(_reason(_validate(bank, answer)), RowsRejection.badRowShape);
    });

    test('a gap of more than 8 lines; 8 is allowed', () {
      final doc = textDocument([
        [
          '02/04/2026 TEA STALL 100.00',
          for (var i = 0; i < 10; i++) 'NOTE LINE',
        ],
      ]);
      final fixture = RowTaggingFixture(
        doc: doc,
        statementType: StatementType.bank,
        rows: const [],
      );
      Map<String, Object?> answer(String last) => {
        'rows': [
          {
            'lines': ['p1l1', last],
            'date': {'line': 'p1l1', 'word': 0, 'count': 1},
            'amount': {'line': 'p1l1', 'word': 3, 'count': 1},
          },
        ],
        'otherLines': <Object?>[],
      };
      expect(
        _reason(_validate(fixture, answer('p1l11'))),
        RowsRejection.badRowShape,
      );
      expect(_validate(fixture, answer('p1l9')), isA<RowsAccepted>());
    });

    test('a date pointer on a continuation line', () {
      final answer = bank.correctAnswer();
      _row(answer, 1)['date'] = {
        'line': bank.rows[1].lines[1],
        'word': 0,
        'count': 1,
      };
      expect(_reason(_validate(bank, answer)), RowsRejection.badRowShape);
    });

    test('an amount pointer on another line', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 1), 'amount')['line'] = bank.rows[1].lines[1];
      expect(_reason(_validate(bank, answer)), RowsRejection.badRowShape);
    });

    test('a balance pointer outside the row', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['balance'] = pointerJson(bank.rows[2].balance!);
      expect(_reason(_validate(bank, answer)), RowsRejection.badRowShape);
    });

    test('overlapping date and amount ranges', () {
      final answer = bank.correctAnswer();
      _row(answer, 0)['amount'] = pointerJson(bank.rows[0].date);
      expect(_reason(_validate(bank, answer)), RowsRejection.badRowShape);
      final partly = bank.correctAnswer();
      // Date takes words 0–1, amount starts at word 1.
      _row(partly, 0)['date'] = {
        'line': bank.rows[0].lines[0],
        'word': 0,
        'count': 2,
      };
      _row(partly, 0)['amount'] = {
        'line': bank.rows[0].lines[0],
        'word': 1,
        'count': 1,
      };
      expect(_reason(_validate(bank, partly)), RowsRejection.badRowShape);
    });
  });

  group('rule 5: badPointer', () {
    test('word: -1', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'date')['word'] = -1;
      expect(_reason(_validate(bank, answer)), RowsRejection.badPointer);
    });

    test('word past the end, and count past the end', () {
      final words = bank.doc.pages[1].lines[2].words.length;
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'balance')['word'] = words;
      expect(_reason(_validate(bank, answer)), RowsRejection.badPointer);
      final counted = bank.correctAnswer();
      _pointer(_row(counted, 0), 'balance')
        ..['word'] = words - 1
        ..['count'] = 2;
      expect(_reason(_validate(bank, counted)), RowsRejection.badPointer);
    });

    test('word: 9223372036854775807 does not overflow', () {
      for (final key in ['date', 'amount', 'balance']) {
        final answer = bank.correctAnswer();
        _pointer(_row(answer, 0), key)
          ..['word'] = 9223372036854775807
          ..['count'] = key == 'date' ? 3 : 2;
        late RowsProposal result;
        expect(() => result = _validate(bank, answer), returnsNormally);
        expect(_reason(result), RowsRejection.badPointer);
      }
      final summary = bank.correctAnswer();
      _pointer(summary, 'periodEnd')['word'] = 9223372036854775807;
      expect(_reason(_validate(bank, summary)), RowsRejection.badPointer);
    });

    test('two summary pointers that overlap', () {
      final answer = bank.correctAnswer()
        ..['periodEnd'] = pointerJson(bank.periodStart!);
      expect(_reason(_validate(bank, answer)), RowsRejection.badPointer);
    });
  });

  group('rule 6: pointerToMasked', () {
    test("a pointer at the cover line's account number", () {
      final answer = bank.correctAnswer()
        ..['openingBalance'] = {'line': 'p1l2', 'word': 2, 'count': 1};
      expect(_reason(_validate(bank, answer)), RowsRejection.pointerToMasked);
    });

    test('a pointer at an ungrouped 12345.00', () {
      final doc = textDocument([
        ['03/05/2026 FURNITURE STORE 12345.00'],
      ]);
      final fixture = RowTaggingFixture(
        doc: doc,
        statementType: StatementType.bank,
        rows: const [],
      );
      final answer = {
        'rows': [
          {
            'lines': ['p1l1'],
            'date': {'line': 'p1l1', 'word': 0, 'count': 1},
            'amount': {'line': 'p1l1', 'word': 3, 'count': 1},
          },
        ],
        'otherLines': <Object?>[],
      };
      expect(
        _reason(_validate(fixture, answer)),
        RowsRejection.pointerToMasked,
      );
    });

    test('values never come from the answer: a doc whose pointed amount '
        'has other digits is refused, never accepted with either value', () {
      final row = bank.rows[0];
      final changed = withWordText(
        bank.doc,
        pageNumber: 2,
        lineIndex: 2,
        word: row.amount.word,
        text: '1,350.50',
      );
      expect(
        _reason(_validate(bank, bank.correctAnswer(), doc: changed)),
        RowsRejection.pointerToMasked,
      );
    });
  });

  group('rule 7: unparseable', () {
    test('a date pointer at a narration word', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'date')['word'] = 1;
      expect(_reason(_validate(bank, answer)), RowsRejection.unparseable);
    });

    test('an amount pointer at 0.00', () {
      final fixture = tableFixture(
        type: StatementType.bank,
        rows: [
          (
            date: '04/05/2026',
            narration: 'REVERSAL',
            amount: '0.00',
            balance: null,
          ),
        ],
      );
      expect(
        _reason(_validate(fixture, fixture.correctAnswer())),
        RowsRejection.unparseable,
      );
    });

    test('a balance pointer at a narration word', () {
      final answer = bank.correctAnswer();
      _pointer(_row(answer, 0), 'balance')['word'] = 2;
      expect(_reason(_validate(bank, answer)), RowsRejection.unparseable);
    });

    test('a period pointer at "to"', () {
      final answer = bank.correctAnswer();
      _pointer(answer, 'periodEnd')['word'] = 3;
      expect(_reason(_validate(bank, answer)), RowsRejection.unparseable);
    });

    test('dates follow the user date order', () {
      // 02/04/2026 day-first is 2 April; month-first it is 4 February, so
      // 28/04/2026 is not a month-first date.
      expect(
        _reason(
          _validate(bank, bank.correctAnswer(), order: DateOrder.monthFirst),
        ),
        RowsRejection.unparseable,
      );
    });

    test('swapped periodStart > periodEnd pointers are rejected', () {
      final answer = bank.correctAnswer()
        ..['periodStart'] = pointerJson(bank.periodEnd!)
        ..['periodEnd'] = pointerJson(bank.periodStart!);
      expect(_reason(_validate(bank, answer)), RowsRejection.unparseable);
    });

    test('same-day periodStart == periodEnd pointers are accepted', () {
      final doc = textDocument([
        [
          'Statement period 04/05/2026 to 04/05/2026',
          '04/05/2026 GROCERY STORE 500.00 Dr',
        ],
      ]);
      final fixture = RowTaggingFixture(
        doc: doc,
        statementType: StatementType.bank,
        rows: const [],
      );
      final answer = <String, Object?>{
        'rows': [
          {
            'lines': ['p1l2'],
            'date': {'line': 'p1l2', 'word': 0, 'count': 1},
            'amount': {'line': 'p1l2', 'word': 3, 'count': 2},
          },
        ],
        'otherLines': <Object?>[],
        'periodStart': {'line': 'p1l1', 'word': 2, 'count': 1},
        'periodEnd': {'line': 'p1l1', 'word': 4, 'count': 1},
      };
      final statement = _statement(_validate(fixture, answer));
      expect(statement.metadata.periodStart, statement.metadata.periodEnd);
    });
  });

  group('rule 8: uncoveredLine', () {
    test('a transaction line missing from rows and otherLines', () {
      final answer = bank.correctAnswer();
      _rows(answer).removeAt(2);
      expect(_reason(_validate(bank, answer)), RowsRejection.uncoveredLine);
    });

    test('a transaction line inside the table listed in otherLines', () {
      final answer = bank.correctAnswer();
      _rows(answer).removeAt(1);
      (answer['otherLines']! as List<Object?>).add(bank.rows[1].lines.first);
      expect(_reason(_validate(bank, answer)), RowsRejection.uncoveredLine);
    });

    test('a transaction line inside the table used as the closing pointer', () {
      final answer = bank.correctAnswer();
      _rows(answer).removeAt(1);
      answer['closingBalance'] = pointerJson(bank.rows[1].balance!);
      expect(_reason(_validate(bank, answer)), RowsRejection.uncoveredLine);
    });

    test('outside the row span, otherLines and summary pointers cover', () {
      // Fixture: the brought-forward line (before the span) is the opening
      // pointer and the totals line (after it) is in otherLines.
      expect(bank.otherLines, isNotEmpty);
      expect(_validate(bank, bank.correctAnswer()), isA<RowsAccepted>());
      final newest = bankFixture(newestFirst: true);
      expect(_validate(newest, newest.correctAnswer()), isA<RowsAccepted>());
    });
  });

  group('rule 9: noRows', () {
    test('rows: [] with every dated line in otherLines', () {
      final answer = bank.correctAnswer()
        ..['rows'] = <Object?>[]
        ..['otherLines'] = [
          ...bank.otherLines,
          for (final row in bank.rows) row.lines.first,
        ];
      expect(_reason(_validate(bank, answer)), RowsRejection.noRows);
    });
  });

  test('a wrong amount pointer (its balance word) is accepted by the rules '
      'but does not reconcile', () {
    final fixture = bankFixture(markers: true);
    final good = _statement(_validate(fixture, fixture.correctAnswer()));
    expect(reconcileStatement(good).status, ReconciliationStatus.reconciled);

    final answer = fixture.correctAnswer();
    final row = _row(answer, 0);
    row['amount'] = row.remove('balance');
    final statement = _statement(_validate(fixture, answer));
    final result = reconcileStatement(statement);
    expect(result.status, isNot(ReconciliationStatus.reconciled));
    expect(
      result.issues.map((i) => i.code),
      anyOf(contains('running_balance_mismatch'), contains('closing_mismatch')),
    );
  });

  test('hostile answers are refused and never throw', () {
    final hostile = <Map<String, Object?>>[
      {},
      {'rows': null, 'otherLines': null},
      {'rows': 'p2l3', 'otherLines': 'p2l3'},
      {
        'rows': <Object?>[null],
        'otherLines': <Object?>[],
      },
      {
        'rows': <Object?>[
          <Object?, Object?>{1: 'x'},
        ],
        'otherLines': <Object?>[],
      },
      {
        'rows': <Object?>[
          <Object?>[<Object?>[]],
        ],
        'otherLines': <Object?>[],
      },
      {
        'rows': List<Object?>.filled(2000, <String, Object?>{}),
        'otherLines': <Object?>[],
      },
      {
        'rows': <Object?>[],
        'otherLines': <Object?>[null],
      },
      {
        'rows': <Object?>[],
        'otherLines': <Object?>[],
        'openingBalance': 'p1l1',
      },
      {
        'rows': <Object?>[
          {'lines': 'p2l3', 'date': <Object?>[], 'amount': 1},
        ],
        'otherLines': <Object?>[],
      },
      {
        'rows': <Object?>[
          {
            'lines': <Object?>[null],
            'date': null,
            'amount': null,
            'balance': null,
          },
        ],
        'otherLines': <Object?>[],
        'openingBalance': null,
        'closingBalance': null,
        'periodStart': null,
        'periodEnd': null,
      },
      {
        'rows': <Object?>[
          {
            'lines': ['p2l3'],
            'date': <Object?, Object?>{1: 2, 'line': 'p2l3', 'word': 0},
            'amount': {'line': 'p2l3', 'word': 3, 'count': 1},
          },
        ],
        'otherLines': <Object?>[],
      },
      {
        'rows': <Object?>[
          {
            'lines': ['p2l3'],
            'date': {
              'line': 'p2l3',
              'word': -9223372036854775807 - 1,
              'count': 3,
            },
            'amount': {'line': 'p2l3', 'word': 9223372036854775807, 'count': 2},
          },
        ],
        'otherLines': <Object?>[],
      },
    ];
    for (final answer in hostile) {
      late RowsProposal result;
      expect(() => result = _validate(bank, answer), returnsNormally);
      expect(result, isA<RowsRejected>());
    }
  });

  test('random corruptions of a correct answer never throw', () {
    final random = Random(37);
    final junk = <Object?>[
      null,
      -1,
      0,
      3.0,
      9223372036854775807,
      '',
      'p2l3',
      'p9l9',
      <Object?>[],
      <String, Object?>{},
      <Object?>['p2l3', 'p2l3'],
      true,
    ];
    for (var i = 0; i < 500; i++) {
      final answer = bank.correctAnswer();
      Object? node = answer;
      // Walk down a random path, then replace one value with junk.
      while (true) {
        if (node is Map<String, Object?> && node.isNotEmpty) {
          final keys = node.keys.toList()..sort();
          final key = keys[random.nextInt(keys.length)];
          final child = node[key];
          if ((child is Map || child is List) && random.nextBool()) {
            node = child;
            continue;
          }
          node[key] = junk[random.nextInt(junk.length)];
        } else if (node is List<Object?> && node.isNotEmpty) {
          final index = random.nextInt(node.length);
          final child = node[index];
          if ((child is Map || child is List) && random.nextBool()) {
            node = child;
            continue;
          }
          node[index] = junk[random.nextInt(junk.length)];
        }
        break;
      }
      expect(() => _validate(bank, answer), returnsNormally);
    }
  });

  test('a shuffled answer gives the identical statement', () {
    final expected = _statement(_validate(bank, bank.correctAnswer()));
    for (final seed in [1, 2, 3]) {
      final answer = bank.correctAnswer();
      _rows(answer).shuffle(Random(seed));
      final statement = _statement(_validate(bank, answer));
      expect(
        [for (final r in statement.rows) r.toJson()],
        [for (final r in expected.rows) r.toJson()],
      );
      expect(statement.metadata.toJson(), expected.metadata.toJson());
    }
    // The shuffle must actually change the order for at least one seed.
    final original = [for (final r in bank.rows) r.lines.first];
    final changed = [1, 2, 3].any((seed) {
      final answer = bank.correctAnswer();
      _rows(answer).shuffle(Random(seed));
      final firsts = [
        for (final r in _rows(answer))
          ((r! as Map)['lines']! as List<Object?>).first,
      ];
      return firsts.join(',') != original.join(',');
    });
    expect(changed, isTrue);
  });

  group('built rows', () {
    test('narration words plus pointed words are the real words', () {
      for (final fixture in [bank, cardFixture(), bankFixture(markers: true)]) {
        final statement = _statement(
          _validate(fixture, fixture.correctAnswer()),
        );
        for (final row in statement.rows) {
          final source = fixture.rows.firstWhere(
            (r) => _sourceLine(fixture, r) == (row.sourcePage, row.sourceLine),
          );
          final real = <String>[
            for (final id in source.lines) ..._lineWords(fixture.doc, id),
          ]..sort();
          final pointed = <String>[
            for (final p in [
              source.date,
              source.amount,
              if (source.balance != null) source.balance!,
            ])
              ...pointedText(fixture.doc, p).split(' '),
          ];
          final rebuilt = <String>[
            if (row.narration.isNotEmpty) ...row.narration.split(' '),
            ...pointed,
          ]..sort();
          expect(rebuilt, real);
        }
      }
    });

    test('narration, raw text and source position of the 2-line row', () {
      final statement = _statement(_validate(bank, bank.correctAnswer()));
      final row = statement.rows[1];
      expect(row.narration, 'NEFT SALARY ACME INFOTECH PVT LTD');
      expect(row.raw, {
        'text':
            '05/04/2026 NEFT SALARY ACME 50,000.00 73,749.50\n'
            'INFOTECH PVT LTD',
      });
      expect(row.reference, isNull);
      expect(row.sourcePage, 2);
      expect(row.sourceLine, 4);
    });

    test('a row with no narration words gets invalid_narration', () {
      final doc = textDocument([
        ['04/05/2026 500.00 Dr'],
      ]);
      final bare = RowTaggingFixture(
        doc: doc,
        statementType: StatementType.bank,
        rows: const [],
      );
      final statement = _statement(
        _validate(bare, {
          'rows': [
            {
              'lines': ['p1l1'],
              'date': {'line': 'p1l1', 'word': 0, 'count': 1},
              'amount': {'line': 'p1l1', 'word': 1, 'count': 2},
            },
          ],
          'otherLines': <Object?>[],
        }),
      );
      final row = statement.rows.single;
      expect(row.narration, isEmpty);
      expect(
        row.issues.map((i) => (i.code, i.message, i.rowOrdinal, i.blocking)),
        [('invalid_narration', 'Narration is missing.', 0, true)],
      );
    });

    test('every value equals the value parsed from the real words', () {
      for (final fixture in [
        bank,
        bankFixture(newestFirst: true),
        cardFixture(),
        cardFixture(minusCredits: true),
      ]) {
        final card = fixture.statementType == StatementType.creditCard;
        final statement = _statement(
          _validate(fixture, fixture.correctAnswer()),
        );
        for (final row in statement.rows) {
          final source = fixture.rows.firstWhere(
            (r) => _sourceLine(fixture, r) == (row.sourcePage, row.sourceLine),
          );
          expect(
            row.date,
            parseStatementDate(pointedText(fixture.doc, source.date)),
          );
          expect(
            row.amount,
            parseStatementAmount(
              pointedText(fixture.doc, source.amount),
              creditCardRow: card,
            )!.value.abs(),
          );
          final balance = source.balance;
          expect(
            row.runningBalance,
            balance == null
                ? null
                : parseStatementAmount(pointedText(fixture.doc, balance))!
                      .value,
          );
        }
        final metadata = statement.metadata;
        expect(
          metadata.openingBalance,
          (card ? parseCardSummaryAmount : parseStatementAmount)(
            pointedText(fixture.doc, fixture.openingBalance!),
          )!.value,
        );
        expect(
          metadata.periodEnd,
          parseStatementDate(pointedText(fixture.doc, fixture.periodEnd!)),
        );
      }
    });
  });
}

(int, int) _sourceLine(RowTaggingFixture fixture, FixtureRow row) {
  final match = RegExp(r'^p(\d+)l(\d+)$').firstMatch(row.lines.first)!;
  return (int.parse(match[1]!), int.parse(match[2]!));
}

List<String> _lineWords(ExtractedDocument doc, String id) {
  final match = RegExp(r'^p(\d+)l(\d+)$').firstMatch(id)!;
  final page = doc.pages.firstWhere(
    (p) => p.pageNumber == int.parse(match[1]!),
  );
  return [for (final w in page.lines[int.parse(match[2]!) - 1].words) w.text];
}
