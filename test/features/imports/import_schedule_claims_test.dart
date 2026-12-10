import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/recurring/data/recurring_repository.dart';
import 'package:expense_manager/features/recurring/domain/schedule.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

const _claimMessage =
    'This expected item is already matched by another row in this batch.';

void main() {
  late ImportRepoHarness h;
  late RecurringRepository recurring;
  late String bankId;
  late String batchId;
  late RecurringSchedule sip;
  final april = YearMonth(2026, 4);
  final may = YearMonth(2026, 5);

  setUp(() async {
    h = await ImportRepoHarness.create();
    recurring = RecurringRepository(h.db, clock: h.clock, ids: h.ids);
    bankId = (await h.createBankAccount(openingBalance: m(1000000))).id;
    sip = await recurring.create(
      name: 'HDFC SIP',
      type: ScheduleType.sip,
      dayOfMonth: 28,
      accountId: bankId,
      startMonth: april,
      amount: m(500000),
    );
    batchId = await h.imports.stage(
      accountId: bankId,
      fileHash: hashOf('claims'),
      sourceName: 'claims.csv',
      statementType: StatementType.bank,
      statement: buildStatement(
        periodStart: d('2026-04-01'),
        periodEnd: d('2026-04-30'),
        openingBalance: m(1000000),
        closingBalance: m(0),
        rows: [
          bankRow(
            ordinal: 0,
            date: d('2026-04-27'),
            narration: 'SIP ONE',
            debit: m(500000),
          ),
          bankRow(
            ordinal: 1,
            date: d('2026-04-28'),
            narration: 'SIP TWO',
            debit: m(500000),
          ),
        ],
      ),
    );
  });

  tearDown(() async {
    await h.db.close();
  });

  RowDecision claim(YearMonth month) => RowDecision(
    action: RowAction.create,
    kind: TransactionKind.investment,
    scheduleId: sip.id,
    scheduleMonth: month,
  );

  Future<void> writeStoredDecision(int ordinal, RowDecision decision) =>
      (h.db.update(h.db.importRows)..where(
            (t) => t.batchId.equals(batchId) & t.ordinal.equals(ordinal),
          ))
          .write(
            ImportRowsCompanion(
              decisionJson: Value(jsonEncode(decision.toJson())),
            ),
          );

  group('setDecision (CD-2)', () {
    test('a second row on the same schedule month is refused and the row '
        'stays unchanged', () async {
      await h.imports.setDecision(batchId, 0, claim(april));
      final before = await dumpAllTables(h.db);
      await expectLater(
        h.imports.setDecision(batchId, 1, claim(april)),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', _claimMessage),
        ),
      );
      expect(await dumpAllTables(h.db), before);
      expect((await h.imports.draft(batchId)).decisions[1]!.scheduleId, isNull);
    });

    test('another month of the same schedule is fine', () async {
      await h.imports.setDecision(batchId, 0, claim(april));
      await h.imports.setDecision(batchId, 1, claim(may));
      final decisions = (await h.imports.draft(batchId)).decisions;
      expect(decisions[0]!.scheduleMonth, april);
      expect(decisions[1]!.scheduleMonth, may);
    });

    test("re-saving a row's own claim is fine", () async {
      await h.imports.setDecision(batchId, 0, claim(april));
      await h.imports.setDecision(batchId, 0, claim(april));
      expect(
        (await h.imports.draft(batchId)).decisions[0]!.scheduleMonth,
        april,
      );
    });

    test('a skipped row does not block the claim', () async {
      await h.imports.setDecision(
        batchId,
        0,
        RowDecision(action: RowAction.skipUser),
      );
      await h.imports.setDecision(batchId, 1, claim(april));
      expect((await h.imports.draft(batchId)).decisions[1]!.scheduleId, sip.id);
    });
  });

  group('commit (CD-2)', () {
    test('stored decisions holding a duplicate claim are refused and nothing '
        'is written', () async {
      await writeStoredDecision(0, claim(april));
      await writeStoredDecision(1, claim(april));
      final before = await dumpAllTables(h.db);
      await expectLater(h.imports.commit(batchId), throwsStateError);
      expect(await dumpAllTables(h.db), before);
      expect(await h.db.select(h.db.ledgerEntries).get(), isEmpty);
      expect((await h.imports.draft(batchId)).status, 'staged');
    });

    test('distinct months commit', () async {
      await h.imports.setDecision(batchId, 0, claim(april));
      await h.imports.setDecision(batchId, 1, claim(may));
      await h.imports.commit(batchId);
      expect(await h.db.select(h.db.expectedEntries).get(), hasLength(2));
    });
  });
}
