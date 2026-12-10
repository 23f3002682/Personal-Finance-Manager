import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RowCorrection', () {
    test('requires a strictly positive amount in paise', () {
      // 1 paisa (> 0) is valid; 0 paise and -100 paise (-₹1.00) must fail.
      final valid = RowCorrection(
        date: LocalDate(2026, 9, 10),
        amount: const Money(1),
        direction: EntryDirection.debit,
      );
      expect(valid.amount, const Money(1));

      for (final bad in [Money.zero, const Money(-1), const Money(-100)]) {
        expect(
          () => RowCorrection(
            date: LocalDate(2026, 9, 10),
            amount: bad,
            direction: EntryDirection.debit,
          ),
          throwsArgumentError,
        );
      }
    });

    test('round-trips JSON using date, amountPaise, and direction keys', () {
      // 12,345 paise = ₹123.45.
      final correction = RowCorrection(
        date: LocalDate(2026, 9, 10),
        amount: const Money(12345),
        direction: EntryDirection.credit,
      );
      final json = correction.toJson();
      expect(json, {
        'date': '2026-09-10',
        'amountPaise': 12345,
        'direction': 'credit',
      });
      expect(RowCorrection.fromJson(json), correction);
    });

    test('fromJson rejects unknown keys and invalid fields', () {
      final badPayloads = <Map<String, Object?>>[
        {
          'date': '2026-09-10',
          'amountPaise': 100,
          'direction': 'debit',
          'extra': true,
        },
        {'amountPaise': 100, 'direction': 'debit'},
        {'date': '2026-02-30', 'amountPaise': 100, 'direction': 'debit'},
        {'date': '2026-09-10', 'amountPaise': 0, 'direction': 'debit'},
        {'date': '2026-09-10', 'amountPaise': -50, 'direction': 'debit'},
        {'date': '2026-09-10', 'amountPaise': 10.5, 'direction': 'debit'},
        {'date': '2026-09-10', 'amountPaise': '100', 'direction': 'debit'},
        {'date': '2026-09-10', 'amountPaise': 100, 'direction': 'outflow'},
      ];
      for (final json in badPayloads) {
        expect(
          () => RowCorrection.fromJson(json),
          throwsFormatException,
          reason: '$json',
        );
      }
    });
  });

  group('RowMovement', () {
    test('allows only transfer and cardPayment with non-blank IDs', () {
      final transfer = RowMovement(
        kind: TransactionKind.transfer,
        counterAccountId: 'acc-cash',
      );
      expect(transfer.kind, TransactionKind.transfer);

      final cardPayment = RowMovement(
        kind: TransactionKind.cardPayment,
        counterAccountId: 'acc-card',
        pairEntryId: 'entry-9',
      );
      expect(cardPayment.pairEntryId, 'entry-9');

      for (final badKind in [
        TransactionKind.expense,
        TransactionKind.income,
        TransactionKind.refund,
        TransactionKind.reimbursement,
        TransactionKind.adjustment,
        TransactionKind.investment,
        TransactionKind.unclassified,
      ]) {
        expect(
          () => RowMovement(kind: badKind, counterAccountId: 'acc-1'),
          throwsArgumentError,
        );
      }

      expect(
        () => RowMovement(
          kind: TransactionKind.transfer,
          counterAccountId: '   ',
        ),
        throwsArgumentError,
      );
      expect(
        () => RowMovement(
          kind: TransactionKind.transfer,
          counterAccountId: 'acc-1',
          pairEntryId: '  ',
        ),
        throwsArgumentError,
      );
    });

    test('round-trips JSON and rejects malformed payloads', () {
      final movement = RowMovement(
        kind: TransactionKind.cardPayment,
        counterAccountId: 'acc-card',
        pairEntryId: 'entry-1',
      );
      expect(RowMovement.fromJson(movement.toJson()), movement);

      final noPair = RowMovement(
        kind: TransactionKind.transfer,
        counterAccountId: 'acc-cash',
      );
      expect(RowMovement.fromJson(noPair.toJson()), noPair);

      for (final bad in <Map<String, Object?>>[
        {'kind': 'transfer', 'counterAccountId': 'acc-1', 'extra': 1},
        {'kind': 'expense', 'counterAccountId': 'acc-1'},
        {'kind': 'transfer', 'counterAccountId': ''},
        {'kind': 'transfer', 'counterAccountId': 123},
        {'kind': 'transfer', 'counterAccountId': 'acc-1', 'pairEntryId': ''},
      ]) {
        expect(() => RowMovement.fromJson(bad), throwsFormatException);
      }
    });
  });

  group('RowDecision', () {
    test('round-trips JSON across all actions and optional fields', () {
      // 25,000 paise = ₹250.00.
      final decisions = [
        RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          categoryId: 'cat-food',
          merchant: 'Corner Cafe',
          note: 'Lunch',
          correction: RowCorrection(
            date: LocalDate(2026, 9, 12),
            amount: const Money(25000),
            direction: EntryDirection.debit,
          ),
        ),
        RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            kind: TransactionKind.cardPayment,
            counterAccountId: 'acc-card',
            pairEntryId: 'entry-card-1',
          ),
        ),
        RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: 'entry-dup-1',
        ),
        RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: 'entry-manual-1',
          note: 'Matched manual entry',
        ),
        RowDecision(
          action: RowAction.skipUser,
          correction: RowCorrection(
            date: LocalDate(2026, 9, 15),
            amount: const Money(500),
            direction: EntryDirection.credit,
          ),
        ),
      ];

      for (final decision in decisions) {
        final decoded = RowDecision.fromJson(decision.toJson());
        expect(decoded, decision);
      }
    });

    test('stores the correction under the unchanged JSON key "override"', () {
      final decision = RowDecision(
        action: RowAction.create,
        correction: RowCorrection(
          date: LocalDate(2026, 9, 12),
          amount: const Money(25000),
          direction: EntryDirection.debit,
        ),
      );

      final json = decision.toJson();
      expect(json.containsKey('correction'), isFalse);
      expect(json['override'], {
        'date': '2026-09-12',
        'amountPaise': 25000,
        'direction': 'debit',
      });

      // A draft stored before the rename still loads.
      final decoded = RowDecision.fromJson({
        'action': 'create',
        'override': {
          'date': '2026-09-12',
          'amountPaise': 25000,
          'direction': 'debit',
        },
      });
      expect(decoded, decision);
      expect(
        () => RowDecision.fromJson({'action': 'create', 'correction': {}}),
        throwsFormatException,
      );
    });

    test(
      'fromJson defaults omitted kind to unclassified and note to empty',
      () {
        final decoded = RowDecision.fromJson({'action': 'create'});
        expect(decoded.action, RowAction.create);
        expect(decoded.kind, TransactionKind.unclassified);
        expect(decoded.note, '');
        expect(decoded.categoryId, isNull);
        expect(decoded.merchant, isNull);
        expect(decoded.correction, isNull);
        expect(decoded.movement, isNull);
        expect(decoded.matchedEntryId, isNull);
      },
    );

    test('enforces action, matchedEntryId, movement, and correction rules', () {
      // skipDuplicate / adoptExisting require non-blank matchedEntryId.
      for (final action in [RowAction.skipDuplicate, RowAction.adoptExisting]) {
        expect(() => RowDecision(action: action), throwsArgumentError);
        expect(
          () => RowDecision(action: action, matchedEntryId: '   '),
          throwsArgumentError,
        );
        expect(
          () => RowDecision.fromJson({'action': action.name}),
          throwsFormatException,
        );
      }

      // create / skipUser forbid matchedEntryId.
      for (final action in [RowAction.create, RowAction.skipUser]) {
        expect(
          () => RowDecision(action: action, matchedEntryId: 'entry-1'),
          throwsArgumentError,
        );
        expect(
          () => RowDecision.fromJson({
            'action': action.name,
            'matchedEntryId': 'entry-1',
          }),
          throwsFormatException,
        );
      }

      // movement allowed only with action == create and kind == unclassified.
      final movement = RowMovement(
        kind: TransactionKind.transfer,
        counterAccountId: 'acc-cash',
      );
      expect(
        () => RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          movement: movement,
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.create,
          kind: TransactionKind.transfer,
          movement: movement,
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(action: RowAction.skipUser, movement: movement),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: 'entry-1',
          movement: movement,
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: 'entry-1',
          movement: movement,
        ),
        throwsArgumentError,
      );

      // correction allowed with any action.
      final correction = RowCorrection(
        date: LocalDate(2026, 9, 10),
        amount: const Money(100),
        direction: EntryDirection.debit,
      );
      for (final action in RowAction.values) {
        final matched =
            action == RowAction.skipDuplicate ||
                action == RowAction.adoptExisting
            ? 'entry-1'
            : null;
        final decision = RowDecision(
          action: action,
          correction: correction,
          matchedEntryId: matched,
        );
        expect(decision.correction, correction);
      }
    });

    test('fromJson rejects unknown keys and malformed field types', () {
      final badPayloads = <Map<String, Object?>>[
        {},
        {'action': 'create', 'unknownKey': 42},
        {'action': 'delete'},
        {'action': 'create', 'kind': null},
        {'action': 'create', 'kind': 'bogus'},
        {'action': 'create', 'note': null},
        {'action': 'create', 'note': 123},
        {'action': 'create', 'categoryId': 7},
        {'action': 'create', 'merchant': true},
        {'action': 'create', 'override': 'not-a-map'},
        {'action': 'create', 'movement': <Object?>[]},
        {
          'action': 'create',
          'kind': 'expense',
          'movement': {'kind': 'transfer', 'counterAccountId': 'acc-cash'},
        },
      ];
      for (final json in badPayloads) {
        expect(
          () => RowDecision.fromJson(json),
          throwsFormatException,
          reason: '$json',
        );
      }
    });

    test(
      'defaultFor selects skipUser only for non-blocking zero_amount rows',
      () {
        final zeroRow = ParsedRow(
          ordinal: 0,
          narration: 'Balance memo',
          date: LocalDate(2026, 9, 10),
          issues: const [
            ImportIssue(
              'zero_amount',
              'Zero-amount information row.',
              rowOrdinal: 0,
              blocking: false,
            ),
          ],
        );
        final blockingZeroRow = ParsedRow(
          ordinal: 1,
          narration: 'Blocking zero',
          date: LocalDate(2026, 9, 10),
          issues: const [
            ImportIssue('zero_amount', 'Invalid zero', rowOrdinal: 1),
          ],
        );
        final normalRow = ParsedRow(
          ordinal: 2,
          narration: 'Coffee',
          date: LocalDate(2026, 9, 10),
          amount: const Money(15000),
          direction: EntryDirection.debit,
        );

        final zeroDecision = RowDecision.defaultFor(zeroRow);
        expect(zeroDecision.action, RowAction.skipUser);
        expect(zeroDecision.kind, TransactionKind.unclassified);

        final blockingZeroDecision = RowDecision.defaultFor(blockingZeroRow);
        expect(blockingZeroDecision.action, RowAction.create);
        expect(blockingZeroDecision.kind, TransactionKind.unclassified);

        final normalDecision = RowDecision.defaultFor(normalRow);
        expect(normalDecision.action, RowAction.create);
        expect(normalDecision.kind, TransactionKind.unclassified);
      },
    );

    test('round-trips ruleId and incomeSourceId under their JSON keys', () {
      final decision = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.income,
        categoryId: 'salary',
        merchant: 'Acme Payroll',
        ruleId: 'rule-1',
        incomeSourceId: 'src-1',
      );
      final json = decision.toJson();
      expect(json['ruleId'], 'rule-1');
      expect(json['incomeSourceId'], 'src-1');
      final decoded = RowDecision.fromJson(json);
      expect(decoded, decision);
      expect(decoded.hashCode, decision.hashCode);

      // Both fields take part in equality.
      expect(
        decoded == RowDecision.fromJson({...json, 'ruleId': 'rule-2'}),
        isFalse,
      );
      expect(
        decoded == RowDecision.fromJson({...json, 'incomeSourceId': null}),
        isFalse,
      );
    });

    test(
      'an old JSON without ruleId and incomeSourceId reads them as null',
      () {
        final decoded = RowDecision.fromJson({
          'action': 'create',
          'kind': 'expense',
          'categoryId': 'food',
          'merchant': null,
          'note': '',
          'override': null,
          'movement': null,
          'matchedEntryId': null,
        });
        expect(decoded.ruleId, isNull);
        expect(decoded.incomeSourceId, isNull);
        expect(
          RowDecision.fromJson({
            'action': 'create',
            'ruleId': null,
            'incomeSourceId': null,
          }),
          RowDecision(action: RowAction.create),
        );
      },
    );

    test('refuses blank ids, ruleId off create or with a movement, and '
        'incomeSourceId off income', () {
      expect(
        () => RowDecision(action: RowAction.create, ruleId: '  '),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.create,
          kind: TransactionKind.income,
          incomeSourceId: '',
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(action: RowAction.skipUser, ruleId: 'rule-1'),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.skipDuplicate,
          matchedEntryId: 'entry-1',
          ruleId: 'rule-1',
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.adoptExisting,
          matchedEntryId: 'entry-1',
          ruleId: 'rule-1',
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.create,
          ruleId: 'rule-1',
          movement: RowMovement(
            kind: TransactionKind.transfer,
            counterAccountId: 'acc-cash',
          ),
        ),
        throwsArgumentError,
      );
      for (final kind in TransactionKind.values) {
        if (kind == TransactionKind.income) continue;
        expect(
          () => RowDecision(
            action: RowAction.create,
            kind: kind,
            incomeSourceId: 'src-1',
          ),
          throwsArgumentError,
          reason: kind.name,
        );
      }
      // The same refusals surface as FormatException from JSON.
      for (final json in <Map<String, Object?>>[
        {'action': 'create', 'ruleId': ''},
        {'action': 'skipUser', 'ruleId': 'rule-1'},
        {'action': 'create', 'ruleId': 7},
        {'action': 'create', 'kind': 'expense', 'incomeSourceId': 'src-1'},
        {
          'action': 'create',
          'ruleId': 'rule-1',
          'movement': {'kind': 'transfer', 'counterAccountId': 'acc-cash'},
        },
      ]) {
        expect(
          () => RowDecision.fromJson(json),
          throwsFormatException,
          reason: '$json',
        );
      }
      // Allowed combinations.
      expect(
        RowDecision(
          action: RowAction.create,
          kind: TransactionKind.expense,
          ruleId: 'rule-1',
        ).ruleId,
        'rule-1',
      );
      expect(
        RowDecision(
          action: RowAction.skipUser,
          kind: TransactionKind.income,
          incomeSourceId: 'src-1',
        ).incomeSourceId,
        'src-1',
      );
    });
  });

  group('RowDecision schedule match (TASK-053)', () {
    RowDecision sipMatch() => RowDecision(
      action: RowAction.create,
      kind: TransactionKind.investment,
      scheduleId: 'sch-sip',
      scheduleMonth: YearMonth(2026, 11),
    );

    test('round-trips scheduleId and scheduleMonth (YYYY-MM) under their '
        'JSON keys; both take part in equality', () {
      final decision = sipMatch();
      final json = decision.toJson();
      expect(json['scheduleId'], 'sch-sip');
      expect(json['scheduleMonth'], '2026-11');
      final decoded = RowDecision.fromJson(json);
      expect(decoded, decision);
      expect(decoded.hashCode, decision.hashCode);
      expect(decoded.scheduleMonth, YearMonth(2026, 11));

      expect(
        decoded == RowDecision.fromJson({...json, 'scheduleMonth': '2026-12'}),
        isFalse,
      );
      expect(
        decoded == RowDecision.fromJson({...json, 'scheduleId': 'sch-other'}),
        isFalse,
      );
      // Without a match the keys are written as null.
      final plain = RowDecision(action: RowAction.create).toJson();
      expect(plain.containsKey('scheduleId'), isTrue);
      expect(plain['scheduleId'], isNull);
      expect(plain['scheduleMonth'], isNull);
    });

    test('an old JSON without the schedule keys reads them as null', () {
      final decoded = RowDecision.fromJson({
        'action': 'create',
        'kind': 'expense',
        'categoryId': 'food',
        'merchant': null,
        'note': '',
        'override': null,
        'movement': null,
        'matchedEntryId': null,
        'ruleId': null,
        'incomeSourceId': null,
      });
      expect(decoded.scheduleId, isNull);
      expect(decoded.scheduleMonth, isNull);
      expect(
        RowDecision.fromJson({
          'action': 'create',
          'scheduleId': null,
          'scheduleMonth': null,
        }),
        RowDecision(action: RowAction.create),
      );
    });

    test('fromJson refuses a malformed month, a lone key, and non-string '
        'values', () {
      final json = sipMatch().toJson();
      for (final bad in <Map<String, Object?>>[
        {...json, 'scheduleMonth': '2026-13'},
        {...json, 'scheduleMonth': '2026-11-05'},
        {...json, 'scheduleMonth': null},
        {...json, 'scheduleId': null},
        {...json, 'scheduleId': 7},
        {...json, 'scheduleMonth': 202611},
      ]) {
        expect(() => RowDecision.fromJson(bad), throwsFormatException);
      }
    });

    test('the constructor refuses one key without the other, a blank id, '
        'any action but create, and a movement', () {
      expect(
        () => RowDecision(action: RowAction.create, scheduleId: 'sch-sip'),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.create,
          scheduleMonth: YearMonth(2026, 11),
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.create,
          scheduleId: '  ',
          scheduleMonth: YearMonth(2026, 11),
        ),
        throwsArgumentError,
      );
      expect(
        () => RowDecision(
          action: RowAction.skipUser,
          scheduleId: 'sch-sip',
          scheduleMonth: YearMonth(2026, 11),
        ),
        throwsArgumentError,
      );
      for (final action in [RowAction.skipDuplicate, RowAction.adoptExisting]) {
        expect(
          () => RowDecision(
            action: action,
            matchedEntryId: 'entry-1',
            scheduleId: 'sch-sip',
            scheduleMonth: YearMonth(2026, 11),
          ),
          throwsArgumentError,
        );
      }
      expect(
        () => RowDecision(
          action: RowAction.create,
          movement: RowMovement(
            kind: TransactionKind.transfer,
            counterAccountId: 'loan-1',
          ),
          scheduleId: 'sch-emi',
          scheduleMonth: YearMonth(2026, 11),
        ),
        throwsArgumentError,
      );
    });

    test('a decision with a schedule is neither the untouched default nor '
        'a rule default', () {
      expect(
        isUntouchedDefaultDecision(
          RowDecision(
            action: RowAction.create,
            scheduleId: 'sch-sip',
            scheduleMonth: YearMonth(2026, 11),
          ),
        ),
        isFalse,
      );
      final ruleDefault = RowDecision(
        action: RowAction.create,
        kind: TransactionKind.expense,
        categoryId: 'food',
        ruleId: 'rule-1',
      );
      expect(isRuleDefaultDecision(ruleDefault), isTrue);
      expect(
        isRuleDefaultDecision(
          RowDecision(
            action: RowAction.create,
            kind: TransactionKind.expense,
            categoryId: 'food',
            ruleId: 'rule-1',
            scheduleId: 'sch-rent',
            scheduleMonth: YearMonth(2026, 11),
          ),
        ),
        isFalse,
      );
    });
  });

  group('effectiveStatement', () {
    test('applies overrides, clears only listed parse issues, adds user_corrected, leaves evidence untouched', () {
      // Row 0 has all 5 overridable parse issues plus two issues that must stay.
      // Correction sets 10,000 paise (₹100.00) debit on 2026-09-05.
      final row0 = ParsedRow(
        ordinal: 0,
        narration: 'Garbled row',
        date: null,
        amount: null,
        direction: null,
        reference: 'REF-0',
        runningBalance: const Money(90000),
        sourcePage: 1,
        sourceLine: 4,
        raw: const {'text': 'raw-0'},
        issues: const [
          ImportIssue('invalid_date', 'Bad date', rowOrdinal: 0),
          ImportIssue('invalid_amount', 'Bad amount', rowOrdinal: 0),
          ImportIssue(
            'missing_amount_direction',
            'Missing amount/direction',
            rowOrdinal: 0,
          ),
          ImportIssue('ambiguous_direction', 'Ambiguous', rowOrdinal: 0),
          ImportIssue(
            'contradictory_direction',
            'Contradiction',
            rowOrdinal: 0,
          ),
          ImportIssue('invalid_balance', 'Keep balance issue', rowOrdinal: 0),
          ImportIssue(
            'zero_amount',
            'Keep non-blocking note',
            rowOrdinal: 0,
            blocking: false,
          ),
        ],
      );
      // Row 1 has no correction and stays unchanged: 20,000 paise (₹200.00) credit.
      final row1 = ParsedRow(
        ordinal: 1,
        narration: 'Salary',
        date: LocalDate(2026, 9, 10),
        amount: const Money(20000),
        direction: EntryDirection.credit,
        issues: const [
          ImportIssue('invalid_narration', 'Narration check', rowOrdinal: 1),
        ],
      );

      final evidence = ParsedStatement(
        parserId: 'csv/v1',
        metadata: StatementMetadata(
          openingBalance: const Money(100000),
          closingBalance: const Money(110000),
          periodStart: LocalDate(2026, 9, 1),
          periodEnd: LocalDate(2026, 9, 30),
        ),
        rows: [row0, row1],
        issues: const [
          ImportIssue('header_note', 'Statement note', blocking: false),
        ],
        cardDue: CardDueInfo(
          totalDue: const Money(50000),
          minimumDue: const Money(5000),
          dueDate: LocalDate(2026, 10, 15),
        ),
      );

      final decisions = <int, RowDecision>{
        0: RowDecision(
          action: RowAction.create,
          correction: RowCorrection(
            date: LocalDate(2026, 9, 5),
            amount: const Money(10000),
            direction: EntryDirection.debit,
          ),
        ),
        1: RowDecision(action: RowAction.create),
      };

      final effective = effectiveStatement(evidence, decisions);

      // Metadata, cardDue, and statement-level issues preserved.
      expect(effective.parserId, evidence.parserId);
      expect(
        effective.metadata.openingBalance,
        evidence.metadata.openingBalance,
      );
      expect(
        effective.metadata.closingBalance,
        evidence.metadata.closingBalance,
      );
      expect(effective.issues.single.code, 'header_note');
      expect(effective.cardDue?.totalDue, const Money(50000));
      expect(effective.cardDue?.minimumDue, const Money(5000));
      expect(effective.cardDue?.dueDate, LocalDate(2026, 10, 15));

      // Overridden row updated; only the 5 date/amount/direction issues removed.
      final effectiveRow0 = effective.rows[0];
      expect(effectiveRow0.date, LocalDate(2026, 9, 5));
      expect(effectiveRow0.amount, const Money(10000));
      expect(effectiveRow0.direction, EntryDirection.debit);
      expect(effectiveRow0.narration, 'Garbled row');
      expect(effectiveRow0.reference, 'REF-0');
      expect(effectiveRow0.runningBalance, const Money(90000));
      expect(effectiveRow0.issues.map((i) => i.code).toList(), [
        'invalid_balance',
        'zero_amount',
        'user_corrected',
      ]);
      final corrected = effectiveRow0.issues.singleWhere(
        (i) => i.code == 'user_corrected',
      );
      expect(corrected.blocking, isFalse);
      expect(corrected.rowOrdinal, 0);

      // Un-overridden row untouched.
      expect(effective.rows[1].date, LocalDate(2026, 9, 10));
      expect(effective.rows[1].amount, const Money(20000));
      expect(effective.rows[1].issues.single.code, 'invalid_narration');

      // Original evidence never mutated.
      expect(evidence.rows[0].date, isNull);
      expect(evidence.rows[0].amount, isNull);
      expect(evidence.rows[0].direction, isNull);
      expect(evidence.rows[0].issues, hasLength(7));
      expect(
        evidence.rows[0].issues.any((i) => i.code == 'user_corrected'),
        isFalse,
      );
    });
  });
}
