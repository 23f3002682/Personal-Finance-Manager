// P2-4: movement decisions are checked like the writer's linkPair /
// addDerivedCounterLeg when they are set, and a pair entry is claimed once.
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/import_gate.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

const _claimText =
    'Pair entry is already claimed by another row in this batch.';

void main() {
  late ImportRepoHarness h;
  late Account bank;
  late Account otherBank;
  late Account cash;
  late Account card;
  late String bankBatch;
  // Card statement entries, by role.
  late String monthEndCredit; // 2026-01-28, ₹250
  late String midJanCredit; // 2026-01-15, ₹300
  late String febCredit; // 2026-02-10, ₹400
  late String refundedCredit; // 2026-02-20, ₹500
  late String cardDebit; // 2026-02-15, ₹10

  // Bank batch rows (all debits unless noted).
  const rMonthEnd = 0; // 2026-02-04 ₹250: 7 days after 2026-01-28
  const rPlus7 = 1; // 2026-01-22 ₹300
  const rPlus8 = 2; // 2026-01-23 ₹300
  const rMinus8 = 3; // 2026-01-07 ₹300
  const rMinus7 = 4; // 2026-01-08 ₹300
  const rFebA = 5; // 2026-02-10 ₹400
  const rFebB = 6; // 2026-02-11 ₹400
  const rOnePaisa = 7; // 2026-02-10 ₹400.01
  const rSameDir = 8; // 2026-02-15 ₹10
  const rNoAmount = 9; // no amount (blocking invalid_amount)
  const rRefunded = 10; // 2026-02-20 ₹500
  const rDerived = 11; // 2026-02-25 ₹20

  RowDecision move(
    String counterId, {
    String? pair,
    TransactionKind kind = TransactionKind.cardPayment,
  }) => RowDecision(
    action: RowAction.create,
    movement: RowMovement(
      kind: kind,
      counterAccountId: counterId,
      pairEntryId: pair,
    ),
  );

  Future<String?> storedDecision(int ordinal) async {
    final rows = await h.db
        .customSelect(
          'SELECT decision_json FROM import_rows '
          'WHERE batch_id = ? AND ordinal = ?',
          variables: [Variable(bankBatch), Variable(ordinal)],
        )
        .get();
    return rows.single.read<String>('decision_json');
  }

  setUp(() async {
    h = await ImportRepoHarness.create();
    bank = await h.createBankAccount(
      openingBalance: m(10000000),
      openingDate: d('2026-01-01'),
    );
    otherBank = await h.createBankAccount(
      name: 'Other Bank',
      openingDate: d('2026-01-01'),
    );
    cash = await h.createCashAccount(openingDate: d('2026-01-01'));
    card = await h.createCardAccount(openingDate: d('2026-01-01'));

    final cardBatch = await h.imports.stage(
      accountId: card.id,
      fileHash: hashOf('p2-4-card'),
      sourceName: 'card.csv',
      statementType: StatementType.creditCard,
      statement: buildStatement(
        statementType: StatementType.creditCard,
        periodStart: d('2026-01-01'),
        periodEnd: d('2026-02-28'),
        openingBalance: m(200000),
        closingBalance: m(56000),
        rows: [
          bankRow(ordinal: 0, date: d('2026-01-28'), credit: m(25000)),
          bankRow(ordinal: 1, date: d('2026-01-15'), credit: m(30000)),
          bankRow(ordinal: 2, date: d('2026-02-10'), credit: m(40000)),
          bankRow(ordinal: 3, date: d('2026-02-20'), credit: m(50000)),
          bankRow(ordinal: 4, date: d('2026-02-15'), debit: m(1000)),
        ],
      ),
    );
    await h.imports.commit(cardBatch, setOpeningFromStatement: true);
    final cardEntries = await h.personal.transactions(accountId: card.id);
    String entryOn(String date) =>
        cardEntries.singleWhere((e) => e.date == d(date)).id;
    monthEndCredit = entryOn('2026-01-28');
    midJanCredit = entryOn('2026-01-15');
    febCredit = entryOn('2026-02-10');
    refundedCredit = entryOn('2026-02-20');
    cardDebit = entryOn('2026-02-15');

    bankBatch = await h.imports.stage(
      accountId: bank.id,
      fileHash: hashOf('p2-4-bank'),
      sourceName: 'bank.csv',
      statementType: StatementType.bank,
      statement: buildStatement(
        periodStart: d('2026-01-01'),
        periodEnd: d('2026-02-28'),
        openingBalance: m(10000000),
        closingBalance: m(9727999),
        rows: [
          bankRow(ordinal: 0, date: d('2026-02-04'), debit: m(25000)),
          bankRow(ordinal: 1, date: d('2026-01-22'), debit: m(30000)),
          bankRow(ordinal: 2, date: d('2026-01-23'), debit: m(30000)),
          bankRow(ordinal: 3, date: d('2026-01-07'), debit: m(30000)),
          bankRow(ordinal: 4, date: d('2026-01-08'), debit: m(30000)),
          bankRow(ordinal: 5, date: d('2026-02-10'), debit: m(40000)),
          bankRow(ordinal: 6, date: d('2026-02-11'), debit: m(40000)),
          bankRow(ordinal: 7, date: d('2026-02-10'), debit: m(40001)),
          bankRow(ordinal: 8, date: d('2026-02-15'), debit: m(1000)),
          bankRow(
            ordinal: 9,
            date: d('2026-02-16'),
            issues: const [
              ImportIssue(
                'invalid_amount',
                'Amount is invalid.',
                rowOrdinal: 9,
              ),
            ],
          ),
          bankRow(ordinal: 10, date: d('2026-02-20'), debit: m(50000)),
          bankRow(ordinal: 11, date: d('2026-02-25'), debit: m(2000)),
        ],
      ),
    );
  });

  tearDown(() async {
    await h.db.close();
  });

  group('setDecision claims a pair entry once', () {
    test('a second row claiming the same pair entry is refused and keeps its '
        'earlier decision', () async {
      await h.imports.setDecision(
        bankBatch,
        rFebA,
        move(card.id, pair: febCredit),
      );
      final before = await storedDecision(rFebB);

      await expectLater(
        h.imports.setDecision(bankBatch, rFebB, move(card.id, pair: febCredit)),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', _claimText),
        ),
      );
      expect(await storedDecision(rFebB), before);
      final first = RowDecision.fromJson(
        jsonDecode((await storedDecision(rFebA))!) as Map<String, Object?>,
      );
      expect(first.movement?.pairEntryId, febCredit);
    });

    test('re-setting the same row to the same pair entry is allowed', () async {
      await h.imports.setDecision(
        bankBatch,
        rFebA,
        move(card.id, pair: febCredit),
      );
      await h.imports.setDecision(
        bankBatch,
        rFebA,
        move(card.id, pair: febCredit),
      );
      final stored = RowDecision.fromJson(
        jsonDecode((await storedDecision(rFebA))!) as Map<String, Object?>,
      );
      expect(stored.movement?.pairEntryId, febCredit);
    });
  });

  group('setDecision applies the writer checks', () {
    test('an amount 1 paisa off is refused', () async {
      await expectLater(
        h.imports.setDecision(
          bankBatch,
          rOnePaisa,
          move(card.id, pair: febCredit),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Paired entries must have equal amounts.',
          ),
        ),
      );
    });

    test('a pair in the same direction is refused', () async {
      await expectLater(
        h.imports.setDecision(
          bankBatch,
          rSameDir,
          move(card.id, pair: cardDebit),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Pair requires one debit entry and one credit entry.',
          ),
        ),
      );
    });

    test(
      '7 days apart is allowed and 8 days refused, in both directions',
      () async {
        final eightDays = throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Paired entries must be at most 7 days apart.',
          ),
        );
        await h.imports.setDecision(
          bankBatch,
          rPlus7,
          move(card.id, pair: midJanCredit),
        );
        await expectLater(
          h.imports.setDecision(
            bankBatch,
            rPlus8,
            move(card.id, pair: midJanCredit),
          ),
          eightDays,
        );
        await expectLater(
          h.imports.setDecision(
            bankBatch,
            rMinus8,
            move(card.id, pair: midJanCredit),
          ),
          eightDays,
        );
        // Re-point rPlus7 elsewhere so the pair entry is free for rMinus7.
        await h.imports.setDecision(
          bankBatch,
          rPlus7,
          RowDecision(action: RowAction.create),
        );
        await h.imports.setDecision(
          bankBatch,
          rMinus7,
          move(card.id, pair: midJanCredit),
        );
      },
    );

    test(
      'a month-end pair 2026-01-28 to 2026-02-04 (7 days) is allowed',
      () async {
        await h.imports.setDecision(
          bankBatch,
          rMonthEnd,
          move(card.id, pair: monthEndCredit),
        );
        final stored = RowDecision.fromJson(
          jsonDecode((await storedDecision(rMonthEnd))!)
              as Map<String, Object?>,
        );
        expect(stored.movement?.pairEntryId, monthEndCredit);
      },
    );

    test('a derived leg on a statement-tracked counter is refused; on a '
        'manual counter it is accepted', () async {
      await expectLater(
        h.imports.setDecision(bankBatch, rDerived, move(card.id)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Derived legs are only for manually tracked accounts.',
          ),
        ),
      );
      await h.imports.setDecision(
        bankBatch,
        rDerived,
        move(cash.id, kind: TransactionKind.transfer),
      );
    });

    test(
      'a card payment to a bank account fails the movement matrix',
      () async {
        await expectLater(
          h.imports.setDecision(bankBatch, rDerived, move(otherBank.id)),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'A card payment must move cash-like funds to a credit card.',
            ),
          ),
        );
      },
    );

    test(
      'a transfer kind to a credit card fails the movement matrix',
      () async {
        await expectLater(
          h.imports.setDecision(
            bankBatch,
            rFebA,
            move(card.id, pair: febCredit, kind: TransactionKind.transfer),
          ),
          throwsArgumentError,
        );
      },
    );

    test('a pair entry with an inbound refund link is refused', () async {
      final refund = await h.personal.addManual(
        accountId: card.id,
        date: d('2026-02-25'),
        amount: m(100),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        categoryId: 'food',
        narration: 'Synthetic refund',
      );
      // Built directly: the validator only links returns to expenses.
      await h.db.customUpdate(
        'UPDATE ledger_entries SET original_transaction_id = ? WHERE id = ?',
        variables: [Variable(refundedCredit), Variable(refund.id)],
        updates: {h.db.ledgerEntries},
      );
      await expectLater(
        h.imports.setDecision(
          bankBatch,
          rRefunded,
          move(card.id, pair: refundedCredit),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Entries with linked returns cannot be paired.',
          ),
        ),
      );
    });

    test('a row without amount or direction cannot take a movement', () async {
      await expectLater(
        h.imports.setDecision(
          bankBatch,
          rNoAmount,
          move(cash.id, kind: TransactionKind.transfer),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Row has no amount to link.',
          ),
        ),
      );
    });
  });

  group('evaluateImportGate', () {
    test('two decisions with the same pairEntryId throw ArgumentError', () {
      final evidence = buildStatement(
        periodStart: d('2026-02-01'),
        periodEnd: d('2026-02-28'),
        openingBalance: m(100000),
        closingBalance: m(20000),
        rows: [
          bankRow(ordinal: 0, date: d('2026-02-10'), debit: m(40000)),
          bankRow(ordinal: 1, date: d('2026-02-11'), debit: m(40000)),
        ],
      );
      expect(
        () => evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: {
              0: move('acc-card', pair: 'entry-1'),
              1: move('acc-card', pair: 'entry-1'),
            },
          ),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Duplicate pairEntryId claim: entry-1.',
          ),
        ),
      );
    });

    test('distinct pairEntryIds pass the claim loop', () {
      final evidence = buildStatement(
        periodStart: d('2026-02-01'),
        periodEnd: d('2026-02-28'),
        openingBalance: m(100000),
        closingBalance: m(20000),
        rows: [
          bankRow(ordinal: 0, date: d('2026-02-10'), debit: m(40000)),
          bankRow(ordinal: 1, date: d('2026-02-11'), debit: m(40000)),
        ],
      );
      expect(
        () => evaluateImportGate(
          GateInput(
            evidence: evidence,
            decisions: {
              0: move('acc-card', pair: 'entry-1'),
              1: move('acc-card', pair: 'entry-2'),
            },
          ),
        ),
        returnsNormally,
      );
    });
  });

  group('commit', () {
    test('two rows written directly with the same pair entry are refused and '
        'nothing changes', () async {
      final claimed = jsonEncode(move(card.id, pair: febCredit).toJson());
      for (final ordinal in [rFebA, rFebB]) {
        await h.db.customUpdate(
          'UPDATE import_rows SET decision_json = ? '
          'WHERE batch_id = ? AND ordinal = ?',
          variables: [
            Variable(claimed),
            Variable(bankBatch),
            Variable(ordinal),
          ],
          updates: {h.db.importRows},
        );
      }
      // Every other row skipped so only the claim can fail the commit.
      for (final ordinal in [
        rMonthEnd,
        rPlus7,
        rPlus8,
        rMinus8,
        rMinus7,
        rOnePaisa,
        rSameDir,
        rNoAmount,
        rRefunded,
        rDerived,
      ]) {
        await h.db.customUpdate(
          'UPDATE import_rows SET decision_json = ? '
          'WHERE batch_id = ? AND ordinal = ?',
          variables: [
            Variable(
              jsonEncode(RowDecision(action: RowAction.skipUser).toJson()),
            ),
            Variable(bankBatch),
            Variable(ordinal),
          ],
          updates: {h.db.importRows},
        );
      }
      final before = await dumpAllTables(h.db);

      // The commit re-evaluates the gate first, whose claim loop refuses the
      // duplicate before the per-row validation loop is reached.
      await expectLater(
        h.imports.commit(bankBatch, acceptIncomplete: true),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'Duplicate pairEntryId claim: $febCredit.',
          ),
        ),
      );
      expect(await dumpAllTables(h.db), before);
      expect((await h.imports.draft(bankBatch)).status, 'staged');
      expect(await h.personal.transactions(accountId: bank.id), isEmpty);
    });

    test('a pair entry from an undone batch is refused (P2-4)', () async {
      await h.db.customUpdate(
        "UPDATE import_batches SET status = 'undone', "
        "undone_at = '2026-03-01T00:00:00.000Z' "
        'WHERE id = (SELECT import_batch_id FROM ledger_entries WHERE id = ?)',
        variables: [Variable(febCredit)],
        updates: {h.db.importBatches},
      );
      await expectLater(
        h.imports.setDecision(bankBatch, rFebA, move(card.id, pair: febCredit)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Entries from an undone batch cannot be paired.',
          ),
        ),
      );
    });
  });
}
