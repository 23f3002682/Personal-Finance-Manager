import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/features/imports/data/bank_profile_repository.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late BankProfileRepository repo;

  const csvMapping = CsvMapping(
    dateColumn: 'Date',
    narrationColumn: 'Narration',
    debitColumn: 'Debit',
    creditColumn: 'Credit',
  );

  PdfLayout pdfLayout() => PdfLayout(
    statementType: StatementType.creditCard,
    columns: [
      LayoutColumn(field: LayoutField.date, left: 20, right: 80),
      LayoutColumn(field: LayoutField.narration, left: 80, right: 320),
      LayoutColumn(field: LayoutField.amount, left: 320, right: 420),
    ],
    unsignedAmountMeans: 'debit',
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2025, 4, 1, 10, 30));
    ids = SequentialIdGenerator(prefix: 'bp');
    repo = BankProfileRepository(db, clock: clock, ids: ids);
  });

  test(
    'create persists trimmed profile, validates blank and duplicate names',
    () async {
      final created = await repo.create(
        name: '  HDFC Savings  ',
        institution: 'Sample Bank',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: csvMapping,
        signature: 'date|narration|debit|credit',
        origin: ProfileOrigin.manual,
      );
      expect(created.id, 'bp-1');
      expect(created.name, 'HDFC Savings');
      expect(created.createdAt, DateTime.utc(2025, 4, 1, 10, 30));
      expect(created.updatedAt, DateTime.utc(2025, 4, 1, 10, 30));

      final fetched = await repo.byId('bp-1');
      expect(fetched, isNotNull);
      expect(fetched!.csvMapping?.dateColumn, 'Date');
      expect(fetched.signature, 'date|narration|debit|credit');

      await expectLater(
        repo.create(
          name: '   ',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.csv,
          csvMapping: csvMapping,
        ),
        throwsArgumentError,
      );

      await expectLater(
        repo.create(
          name: '  HDFC Savings ',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.xlsx,
          csvMapping: csvMapping,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'A profile with this name already exists.',
          ),
        ),
      );
    },
  );

  test('update modifies mutable fields, bumps updatedAt, rejects format mismatch and writes change_log', () async {
    final created = await repo.create(
      name: 'Beta Card',
      institution: 'Beta Bank',
      statementType: StatementType.creditCard,
      sourceFormat: SourceFormat.pdf,
      pdfLayout: pdfLayout(),
      signature: 'date|narration|amount',
      origin: ProfileOrigin.ai,
    );

    clock.advance(const Duration(hours: 2));
    final updatedLayout = PdfLayout(
      statementType: StatementType.creditCard,
      columns: [
        LayoutColumn(field: LayoutField.date, left: 25, right: 85),
        LayoutColumn(field: LayoutField.narration, left: 85, right: 330),
        LayoutColumn(field: LayoutField.amount, left: 330, right: 430),
      ],
      dateOrder: DateOrder.monthFirst,
      unsignedAmountMeans: 'debit',
    );
    final updated = await repo.update(
      created.id,
      name: '  Beta Card v2  ',
      institution: 'Beta Bank India',
      pdfLayout: updatedLayout,
      signature: 'txn date|narration|amount',
    );

    expect(updated.name, 'Beta Card v2');
    expect(updated.institution, 'Beta Bank India');
    expect(updated.pdfLayout?.dateOrder, DateOrder.monthFirst);
    expect(updated.signature, 'txn date|narration|amount');
    expect(updated.createdAt, created.createdAt);
    expect(updated.updatedAt, DateTime.utc(2025, 4, 1, 12, 30));
    expect(updated.origin, ProfileOrigin.ai);

    final logs = await db.select(db.changeLogs).get();
    expect(logs, hasLength(1));
    expect(logs.single.entityType, 'bank_profile');
    expect(logs.single.entityId, created.id);
    expect(logs.single.action, 'edit');
    expect(logs.single.createdAt, '2025-04-01T12:30:00.000Z');
    final previous =
        jsonDecode(logs.single.previousJson) as Map<String, Object?>;
    expect(previous['name'], 'Beta Card');
    expect(previous['signature'], 'date|narration|amount');

    await expectLater(
      repo.update(created.id, csvMapping: csvMapping),
      throwsArgumentError,
    );
    expect(await db.select(db.changeLogs).get(), hasLength(1));
  });

  test(
    'update rejects renaming to a duplicate name without partial audit write',
    () async {
      await repo.create(
        name: 'First',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: csvMapping,
      );
      final second = await repo.create(
        name: 'Second',
        statementType: StatementType.bank,
        sourceFormat: SourceFormat.csv,
        csvMapping: csvMapping,
      );

      await expectLater(
        repo.update(second.id, name: 'First'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'A profile with this name already exists.',
          ),
        ),
      );
      expect(await db.select(db.changeLogs).get(), isEmpty);
      expect((await repo.byId(second.id))?.name, 'Second');
    },
  );

  test('archive hides from listActive and bySignature, writes audit row, and is idempotent', () async {
    final p1 = await repo.create(
      name: 'Zeta',
      statementType: StatementType.bank,
      sourceFormat: SourceFormat.csv,
      csvMapping: csvMapping,
      signature: 'sig-shared',
    );
    final p2 = await repo.create(
      name: 'Alpha',
      statementType: StatementType.bank,
      sourceFormat: SourceFormat.xlsx,
      csvMapping: csvMapping,
      signature: 'sig-shared',
    );

    expect((await repo.listActive()).map((p) => p.name), ['Alpha', 'Zeta']);
    expect((await repo.bySignature('sig-shared')).map((p) => p.name), [
      'Alpha',
      'Zeta',
    ]);

    clock.advance(const Duration(minutes: 15));
    await repo.archive(p1.id);
    await repo.archive(p1.id);

    expect((await repo.listActive()).map((p) => p.id), [p2.id]);
    expect((await repo.bySignature('sig-shared')).map((p) => p.id), [p2.id]);
    expect((await repo.byId(p1.id))?.archived, isTrue);

    final logs = await db.select(db.changeLogs).get();
    expect(logs, hasLength(1));
    expect(logs.single.entityType, 'bank_profile');
    expect(logs.single.entityId, p1.id);
    expect(logs.single.action, 'archive');
  });

  test('bySignature uses the bank_profile_signature index', () async {
    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN SELECT * FROM bank_profiles '
          "WHERE owner_id = 'default' AND signature = 's' AND archived = 0",
        )
        .get();
    final details = plan.map((r) => r.read<String>('detail')).join(' ');
    expect(details, contains('bank_profile_signature'));
  });

  test('corrupted config_json throws FormatException in listActive, byId and bySignature', () async {
    final p = await repo.create(
      name: 'Corrupt Target',
      statementType: StatementType.bank,
      sourceFormat: SourceFormat.csv,
      csvMapping: csvMapping,
      signature: 'sig-corrupt',
    );
    await db.customStatement(
      "UPDATE bank_profiles SET config_json = '{not-json' WHERE id = ?",
      [p.id],
    );

    final expected = isA<FormatException>().having(
      (e) => e.message,
      'message',
      'Bank profile ${p.id} has an invalid configuration.',
    );
    await expectLater(repo.listActive(), throwsA(expected));
    await expectLater(repo.byId(p.id), throwsA(expected));
    await expectLater(repo.bySignature('sig-corrupt'), throwsA(expected));
  });
}
