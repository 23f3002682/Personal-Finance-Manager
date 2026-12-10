import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart';

// Every audited write inserts its change_logs row and changes its data row.
// A test-only trigger makes one of the two fail, so these tests prove that
// audit and data share one transaction: the failed call must leave the whole
// database (data tables and change_logs) exactly as it was.
void main() {
  late RepoFixture f;

  setUp(() async {
    f = await RepoFixture.create();
  });

  Future<void> failOn(String table, String event) => f.db.customStatement(
    'CREATE TRIGGER t_fail BEFORE $event ON $table '
    "BEGIN SELECT RAISE(ABORT, 'test'); END",
  );

  Future<InvestmentTxn> buy(Holding h) => f.repo.addTransaction(
    holdingId: h.id,
    date: LocalDate(2026, 2, 1),
    type: InvestmentTxnType.buy,
    units: const Units(10000000),
    amount: const Money(100000),
  );

  Future<Valuation> value(Holding h) => f.repo.addValuation(
    holdingId: h.id,
    date: LocalDate(2026, 2, 1),
    value: const Money(100000),
  );

  // name, data table, event, and a setup that returns the write to attempt.
  final cases =
      <
        ({
          String name,
          String table,
          String event,
          Future<Future<Object?> Function()> Function() setup,
        })
      >[
        (
          name: 'updateHolding',
          table: 'holdings',
          event: 'UPDATE',
          setup: () async {
            final h = await f.holding(ValuationMethod.nav);
            return () => f.repo.updateHolding(
              Holding(
                id: h.id,
                instrumentId: h.instrumentId,
                accountRef: h.accountRef,
                openedOn: LocalDate(2026, 1, 5),
              ),
            );
          },
        ),
        (
          name: 'deleteHolding',
          table: 'holdings',
          event: 'DELETE',
          setup: () async {
            final h = await f.holding(ValuationMethod.nav);
            return () => f.repo.deleteHolding(h.id);
          },
        ),
        (
          name: 'updateTransaction',
          table: 'investment_txns',
          event: 'UPDATE',
          setup: () async {
            final h = await f.holding(ValuationMethod.nav);
            final t = await buy(h);
            return () => f.repo.updateTransaction(
              InvestmentTxn(
                id: t.id,
                holdingId: t.holdingId,
                date: t.date,
                type: t.type,
                units: t.units,
                amount: const Money(120000),
                source: TxnSource.manual,
              ),
            );
          },
        ),
        (
          name: 'deleteTransaction',
          table: 'investment_txns',
          event: 'DELETE',
          setup: () async {
            final t = await buy(await f.holding(ValuationMethod.nav));
            return () => f.repo.deleteTransaction(t.id);
          },
        ),
        (
          name: 'updateValuation',
          table: 'valuations',
          event: 'UPDATE',
          setup: () async {
            final h = await f.holding(ValuationMethod.manual);
            final v = await value(h);
            return () => f.repo.updateValuation(
              Valuation(
                id: v.id,
                holdingId: h.id,
                date: v.date,
                value: const Money(150000),
              ),
            );
          },
        ),
        (
          name: 'deleteValuation',
          table: 'valuations',
          event: 'DELETE',
          setup: () async {
            final v = await value(await f.holding(ValuationMethod.manual));
            return () => f.repo.deleteValuation(v.id);
          },
        ),
      ];

  Future<void> expectUnchanged(Future<Object?> Function() write) async {
    final before = await dumpInvestmentTables(f.db);
    await expectLater(write(), throwsA(anything));
    expect(await dumpInvestmentTables(f.db), before);
    expect(await f.logs(), isEmpty);
  }

  for (final c in cases) {
    test('${c.name}: a failing data write rolls back the audit row', () async {
      final write = await c.setup();
      await failOn(c.table, c.event);
      await expectUnchanged(write);
    });

    test(
      '${c.name}: a failing audit write rolls back the data write',
      () async {
        final write = await c.setup();
        await failOn('change_logs', 'INSERT');
        await expectUnchanged(write);
      },
    );
  }
}
