import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/data/import_repository.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/imported_ledger_writer.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Deterministic bundle owning an in-memory encrypted SQLite DB and repositories.
final class ImportRepoHarness {
  ImportRepoHarness._({
    required this.db,
    required this.clock,
    required this.ids,
    required this.personal,
    required this.categories,
    required this.writer,
    required this.imports,
  });

  final AppDatabase db;
  final FixedClock clock;
  final SequentialIdGenerator ids;
  final PersonalRepository personal;
  final CategoryRepository categories;
  final ImportedLedgerWriter writer;
  final ImportRepository imports;

  static Future<ImportRepoHarness> create({
    DateTime? initialUtc,
    bool seedCategories = true,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final clock = FixedClock(initialUtc ?? DateTime.utc(2026, 4, 30, 12));
    final ids = SequentialIdGenerator(prefix: 'id');
    final personal = PersonalRepository(database: db, clock: clock, ids: ids);
    final categories = CategoryRepository(database: db, clock: clock, ids: ids);
    if (seedCategories) {
      await categories.seedCategories();
    }
    final writer = ImportedLedgerWriter(db, clock: clock, ids: ids);
    final imports = ImportRepository(db, clock: clock, ids: ids);
    return ImportRepoHarness._(
      db: db,
      clock: clock,
      ids: ids,
      personal: personal,
      categories: categories,
      writer: writer,
      imports: imports,
    );
  }

  Future<Account> createBankAccount({
    String name = 'Main Bank',
    Money? openingBalance,
    LocalDate? openingDate,
    bool archived = false,
  }) async {
    final account = await personal.createAccount(
      name: name,
      type: AccountType.bank,
      openingBalance: openingBalance ?? Money.zero,
      openingDate: openingDate ?? LocalDate(2026, 4, 1),
    );
    if (archived) {
      await personal.editAccount(
        id: account.id,
        name: account.name,
        openingDate: account.openingDate,
        openingBalance: account.openingBalance,
        archived: true,
      );
    }
    return account;
  }

  Future<Account> createCardAccount({
    String name = 'Travel Card',
    Money? openingBalance,
    LocalDate? openingDate,
  }) => personal.createAccount(
    name: name,
    type: AccountType.creditCard,
    openingBalance: openingBalance ?? Money.zero,
    openingDate: openingDate ?? LocalDate(2026, 4, 1),
  );

  Future<Account> createCashAccount({
    String name = 'Cash Wallet',
    Money? openingBalance,
    LocalDate? openingDate,
  }) => personal.createAccount(
    name: name,
    type: AccountType.cash,
    openingBalance: openingBalance ?? Money.zero,
    openingDate: openingDate ?? LocalDate(2026, 4, 1),
  );
}

String hashOf(String seed) =>
    crypto.sha256.convert(utf8.encode(seed)).toString();

LocalDate d(String iso) => LocalDate.parse(iso);

Money m(int paise) => Money(paise);

ParsedRow bankRow({
  required int ordinal,
  LocalDate? date,
  String narration = 'SYNTH ROW',
  Money? debit,
  Money? credit,
  Money? balance,
  String? reference,
  List<ImportIssue> issues = const [],
}) {
  final EntryDirection? direction = debit != null
      ? EntryDirection.debit
      : credit != null
      ? EntryDirection.credit
      : null;
  return ParsedRow(
    ordinal: ordinal,
    date: date,
    narration: narration,
    amount: debit ?? credit,
    direction: direction,
    runningBalance: balance,
    reference: reference,
    raw: {'raw': '$ordinal|$narration'},
    issues: issues,
  );
}

ParsedStatement buildStatement({
  String parserId = 'test-csv/v1',
  StatementType statementType = StatementType.bank,
  LocalDate? periodStart,
  LocalDate? periodEnd,
  Money? openingBalance,
  Money? closingBalance,
  List<ParsedRow> rows = const [],
  List<ImportIssue> issues = const [],
}) => ParsedStatement(
  parserId: parserId,
  metadata: StatementMetadata(
    type: statementType,
    periodStart: periodStart,
    periodEnd: periodEnd,
    openingBalance: openingBalance,
    closingBalance: closingBalance,
  ),
  rows: rows,
  issues: issues,
);

/// Deterministic sorted JSON snapshot of every user table in [db].
Future<Map<String, List<String>>> dumpAllTables(AppDatabase db) async {
  final tableRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' ORDER BY name ASC",
      )
      .get();
  final dump = <String, List<String>>{};
  for (final row in tableRows) {
    final name = row.read<String>('name');
    final entries = await db.customSelect('SELECT * FROM "$name"').get();
    final encoded = [for (final r in entries) jsonEncode(_canonicalMap(r.data))]
      ..sort();
    dump[name] = encoded;
  }
  return dump;
}

Map<String, Object?> _canonicalMap(Map<String, Object?> input) {
  final keys = input.keys.toList()..sort();
  return {for (final k in keys) k: input[k]};
}

/// Inserts a valid minimal row in `bank_profiles` for profile-linked staging.
Future<void> seedBankProfile(AppDatabase db, {required String id}) async {
  await db.customInsert(
    'INSERT INTO bank_profiles '
    '(id, name, institution, statement_type, source_format, config_json, '
    'signature, origin, created_at, updated_at) '
    "VALUES (?, ?, 'Test Bank', 'bank', 'csv', '{}', 'sig', 'manual', "
    "'2026-04-01T00:00:00.000Z', '2026-04-01T00:00:00.000Z')",
    variables: [Variable(id), Variable('Profile $id')],
  );
}

void expectNoSensitiveLeak(Object error) {
  final text = error.toString();
  expect(text, isNot(contains('SECRET_NARRATION')));
  expect(text, isNot(contains('9988776655')));
  expect(text, isNot(contains('123456789012')));
}
