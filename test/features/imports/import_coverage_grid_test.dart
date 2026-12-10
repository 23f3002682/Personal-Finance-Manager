import 'package:drift/drift.dart' show Value;
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/imports/services/coverage.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'import_repository_test_helpers.dart';

void main() {
  late ImportRepoHarness h;

  setUp(() async {
    h = await ImportRepoHarness.create();
  });

  tearDown(() async {
    await h.db.close();
  });

  Future<Account> statementAccount(String name, {bool archived = false}) async {
    final account = await h.createBankAccount(name: name, archived: archived);
    await (h.db.update(h.db.accounts)..where((t) => t.id.equals(account.id)))
        .write(const AccountsCompanion(tracking: Value('statement')));
    return account;
  }

  var batchCounter = 0;
  Future<void> insertBatch(
    Account account, {
    required String? start,
    required String? end,
    String status = 'committed',
    String reconcile = 'reconciled',
    int? opening,
    int? closing,
  }) async {
    batchCounter++;
    final committed = status != 'staged';
    await h.db
        .into(h.db.importBatches)
        .insert(
          ImportBatchesCompanion.insert(
            id: 'batch-$batchCounter',
            accountId: account.id,
            fileHash: 'hash-$batchCounter',
            createdAt: '2026-01-01T00:00:00.000Z',
            status: Value(status),
            periodStart: Value(start),
            periodEnd: Value(end),
            reconcileStatus: Value(committed ? reconcile : 'pending'),
            openingPaise: Value(opening),
            closingPaise: Value(closing),
            committedAt: Value(committed ? '2026-01-02T00:00:00.000Z' : null),
            undoneAt: Value(
              status == 'undone' ? '2026-01-03T00:00:00.000Z' : null,
            ),
          ),
        );
  }

  final first = LocalDate(2025, 5, 1);
  final last = LocalDate(2026, 4, 30);

  test('lists only non-archived statement accounts and committed batches '
      'that overlap the window', () async {
    final bankB = await statementAccount('Bank B');
    final bankA = await statementAccount('Bank A');
    final archived = await statementAccount('Old Bank', archived: true);
    final manual = await h.createBankAccount(name: 'Manual Bank');

    // Inside the window.
    await insertBatch(bankA, start: '2026-03-01', end: '2026-03-31');
    // Starts before the window, overlaps its first month (partly).
    await insertBatch(bankA, start: '2025-04-15', end: '2025-05-20');
    // Entirely before and entirely after the window: not in the grid.
    await insertBatch(bankA, start: '2025-01-01', end: '2025-01-31');
    await insertBatch(bankA, start: '2026-06-01', end: '2026-06-30');
    // Staged, undone and period-less batches never count.
    await insertBatch(
      bankA,
      start: '2026-02-01',
      end: '2026-02-28',
      status: 'staged',
    );
    await insertBatch(
      bankA,
      start: '2026-01-01',
      end: '2026-01-31',
      status: 'undone',
    );
    await insertBatch(bankA, start: null, end: null);
    // A full month accepted as incomplete.
    await insertBatch(
      bankB,
      start: '2026-04-01',
      end: '2026-04-30',
      reconcile: 'acceptedIncomplete',
    );
    // Archived and manual accounts are not in the grid, whatever they hold.
    await insertBatch(archived, start: '2026-03-01', end: '2026-03-31');
    await insertBatch(manual, start: '2026-03-01', end: '2026-03-31');

    final grid = await h.imports.coverageGrid(
      firstMonth: first,
      lastMonth: last,
    );

    // Ordered by name, then id.
    expect(grid.accountIds, [bankA.id, bankB.id]);
    expect(grid.months.first, YearMonth(2025, 5));
    expect(grid.months.last, YearMonth(2026, 4));
    expect(grid.months, hasLength(12));

    CoverageStatus a(int y, int m) => grid.statusFor(bankA.id, YearMonth(y, m));
    expect(a(2026, 3), CoverageStatus.reconciled);
    expect(a(2025, 5), CoverageStatus.incomplete);
    expect(a(2026, 2), CoverageStatus.missing, reason: 'staged');
    expect(a(2026, 1), CoverageStatus.missing, reason: 'undone');
    expect(a(2026, 4), CoverageStatus.missing);
    expect(
      grid.statusFor(bankB.id, YearMonth(2026, 4)),
      CoverageStatus.incomplete,
    );
    expect(
      () => grid.statusFor(archived.id, YearMonth(2026, 3)),
      throwsArgumentError,
    );
    expect(
      () => grid.statusFor(manual.id, YearMonth(2026, 3)),
      throwsArgumentError,
    );
  });

  test('a batch ending before the grid bridges into its first month', () async {
    final bank = await statementAccount('Bridge Bank');
    // Ends 3 days before the grid; its closing equals May's opening, so
    // Apr 29-May 2 is bridged and May is reconciled.
    await insertBatch(
      bank,
      start: '2025-03-01',
      end: '2025-04-28',
      opening: 100000,
      closing: 250000,
    );
    await insertBatch(
      bank,
      start: '2025-05-03',
      end: '2025-05-31',
      opening: 250000,
      closing: 300000,
    );
    // Likewise from a batch starting after the grid into its last month.
    await insertBatch(
      bank,
      start: '2026-04-01',
      end: '2026-04-27',
      opening: 400000,
      closing: 500000,
    );
    await insertBatch(
      bank,
      start: '2026-05-02',
      end: '2026-05-31',
      opening: 500000,
      closing: 600000,
    );

    final grid = await h.imports.coverageGrid(
      firstMonth: first,
      lastMonth: last,
    );

    expect(grid.months.first, YearMonth(2025, 5));
    expect(grid.months.last, YearMonth(2026, 4));
    expect(
      grid.statusFor(bank.id, YearMonth(2025, 5)),
      CoverageStatus.reconciled,
    );
    expect(
      grid.statusFor(bank.id, YearMonth(2026, 4)),
      CoverageStatus.reconciled,
    );
  });

  test('no statement-tracked account gives an empty grid', () async {
    await h.createBankAccount(name: 'Manual Bank');
    await statementAccount('Archived Bank', archived: true);

    final grid = await h.imports.coverageGrid(
      firstMonth: first,
      lastMonth: last,
    );

    expect(grid.accountIds, isEmpty);
    expect(grid.cells, isEmpty);
    expect(grid.months, hasLength(12));
  });

  group('ImportService.coverageGrid', () {
    late ImportService service;
    late Account bank;

    setUp(() async {
      service = ImportService(
        h.db,
        clock: h.clock,
        ids: h.ids,
        secrets: InMemorySecretStore(),
      );
      bank = await statementAccount('Main Bank');
    });

    test('covers the 12 months ending with the month of today', () async {
      // Ends the day before the window starts: outside.
      await insertBatch(bank, start: '2025-04-01', end: '2025-04-30');
      // Ends on the first day of the window: inside.
      await insertBatch(bank, start: '2025-04-15', end: '2025-05-01');
      // Starts on the last day of the window: inside.
      await insertBatch(bank, start: '2026-04-30', end: '2026-05-31');

      final grid = await service.coverageGrid(today: LocalDate(2026, 4, 17));

      expect(grid.months.first, YearMonth(2025, 5));
      expect(grid.months.last, YearMonth(2026, 4));
      expect(grid.months, hasLength(12));
      expect(
        grid.statusFor(bank.id, YearMonth(2025, 5)),
        CoverageStatus.incomplete,
      );
      expect(
        grid.statusFor(bank.id, YearMonth(2026, 4)),
        CoverageStatus.incomplete,
      );
      expect(
        grid.statusFor(bank.id, YearMonth(2025, 6)),
        CoverageStatus.missing,
      );
    });

    test('a year-end today still gives 12 months', () async {
      final grid = await service.coverageGrid(today: LocalDate(2026, 1, 31));

      expect(grid.months.first, YearMonth(2025, 2));
      expect(grid.months.last, YearMonth(2026, 1));
    });
  });
}
