import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/investment_errors.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'investment_repo_test_helpers.dart';

LocalDate _d(int m, int d) => LocalDate(2026, m, d);

void main() {
  late RepoFixture f;

  setUp(() async {
    f = await RepoFixture.create();
  });

  group('valuations', () {
    test('add on a manual holding; ordered by date; read back', () async {
      final h = await f.holding(ValuationMethod.manual);
      final late = await f.repo.addValuation(
        holdingId: h.id,
        date: _d(5, 1),
        value: const Money(250000),
        note: 'q2',
      );
      final early = await f.repo.addValuation(
        holdingId: h.id,
        date: _d(2, 1),
        value: const Money(200000),
      );
      final read = await f.repo.valuations(h.id);
      expect(read.map((v) => v.id), [early.id, late.id]);
      expect(read.last.value.paise, 250000);
      expect(read.last.note, 'q2');
      expect(await f.logs(), isEmpty);
    });

    test('on a nav holding is valuationNotManual', () async {
      final h = await f.holding(ValuationMethod.nav);
      await expectLater(
        f.repo.addValuation(
          holdingId: h.id,
          date: _d(2, 1),
          value: const Money(100),
        ),
        refuses(InvestmentProblem.valuationNotManual),
      );
      expect(await f.repo.valuations(h.id), isEmpty);
    });

    test(
      'a second valuation on the same date is duplicateValuationDate',
      () async {
        final h = await f.holding(ValuationMethod.manual);
        await f.repo.addValuation(
          holdingId: h.id,
          date: _d(2, 1),
          value: const Money(100),
        );
        await expectLater(
          f.repo.addValuation(
            holdingId: h.id,
            date: _d(2, 1),
            value: const Money(200),
          ),
          refuses(InvestmentProblem.duplicateValuationDate),
        );
        expect(await f.repo.valuations(h.id), hasLength(1));
      },
    );

    test('before openedOn, negative value and unknown holding', () async {
      final h = await f.holding(ValuationMethod.manual, openedOn: _d(3, 1));
      await expectLater(
        f.repo.addValuation(
          holdingId: h.id,
          date: _d(2, 1),
          value: const Money(100),
        ),
        refuses(InvestmentProblem.dateBeforeOpened),
      );
      await expectLater(
        f.repo.addValuation(
          holdingId: h.id,
          date: _d(3, 2),
          value: const Money(-1),
        ),
        refuses(InvestmentProblem.negativeValue),
      );
      await expectLater(
        f.repo.addValuation(
          holdingId: 'nope',
          date: _d(3, 2),
          value: const Money(1),
        ),
        refuses(InvestmentProblem.notFound),
      );
      expect(await f.repo.valuations(h.id), isEmpty);
    });

    test('update is audited and keeps the holding', () async {
      final h = await f.holding(ValuationMethod.manual);
      final other = await f.holding(ValuationMethod.manual);
      final v = await f.repo.addValuation(
        holdingId: h.id,
        date: _d(2, 1),
        value: const Money(100000),
      );
      await f.repo.updateValuation(
        Valuation(
          id: v.id,
          holdingId: h.id,
          date: _d(2, 2),
          value: const Money(150000),
          note: 'revised',
        ),
      );
      final read = (await f.repo.valuations(h.id)).single;
      expect(read.date, _d(2, 2));
      expect(read.value.paise, 150000);
      final logs = await f.logs();
      expect(logs, hasLength(1));
      expect(logs.single.entityType, 'valuation');
      expect(logs.single.action, 'edit');
      final previous =
          jsonDecode(logs.single.previousJson) as Map<String, dynamic>;
      expect(previous['valuePaise'], 100000);

      await expectLater(
        f.repo.updateValuation(
          Valuation(
            id: v.id,
            holdingId: other.id,
            date: _d(2, 2),
            value: const Money(1),
          ),
        ),
        refuses(InvestmentProblem.immutableField),
      );
      await expectLater(
        f.repo.updateValuation(
          Valuation(
            id: 'nope',
            holdingId: h.id,
            date: _d(2, 2),
            value: const Money(1),
          ),
        ),
        refuses(InvestmentProblem.notFound),
      );
      expect(await f.logs(), hasLength(1));
    });

    test(
      'update onto another valuation\'s date is refused; own date is fine',
      () async {
        final h = await f.holding(ValuationMethod.manual);
        final a = await f.repo.addValuation(
          holdingId: h.id,
          date: _d(2, 1),
          value: const Money(1),
        );
        await f.repo.addValuation(
          holdingId: h.id,
          date: _d(3, 1),
          value: const Money(2),
        );
        Valuation on(LocalDate d) => Valuation(
          id: a.id,
          holdingId: h.id,
          date: d,
          value: const Money(5),
        );
        await expectLater(
          f.repo.updateValuation(on(_d(3, 1))),
          refuses(InvestmentProblem.duplicateValuationDate),
        );
        await f.repo.updateValuation(on(_d(2, 1)));
        expect(await f.logs(), hasLength(1));
      },
    );

    test('delete is audited', () async {
      final h = await f.holding(ValuationMethod.manual);
      final v = await f.repo.addValuation(
        holdingId: h.id,
        date: _d(2, 1),
        value: const Money(100),
      );
      await f.repo.deleteValuation(v.id);
      expect(await f.repo.valuations(h.id), isEmpty);
      final logs = await f.logs();
      expect(logs.single.entityType, 'valuation');
      expect(logs.single.action, 'delete');
      await expectLater(
        f.repo.deleteValuation(v.id),
        refuses(InvestmentProblem.notFound),
      );
    });

    test('other-profile holding valuations are refused on delete and update '
        '(E-04)', () async {
      await f.db.customStatement(
        "INSERT INTO profiles (id, name) VALUES ('other-p', 'Other')",
      );
      final inst = await f.instrument(ValuationMethod.manual);
      await f.db.customStatement(
        'INSERT INTO holdings (id, owner_id, instrument_id, account_ref, opened_on) '
        "VALUES ('h-other', 'other-p', ?, 'REF-OTHER', '2026-01-01')",
        [inst.id],
      );
      await f.db.customStatement(
        'INSERT INTO valuations (id, holding_id, date, value_paise, note) '
        "VALUES ('v-other', 'h-other', '2026-02-01', 10000, '')",
        [],
      );

      await expectLater(
        f.repo.deleteValuation('v-other'),
        refuses(InvestmentProblem.notFound),
      );
      await expectLater(
        f.repo.updateValuation(
          Valuation(
            id: 'v-other',
            holdingId: 'h-other',
            date: _d(2, 1),
            value: const Money(20000),
          ),
        ),
        refuses(InvestmentProblem.notFound),
      );
      final row = await f.db
          .customSelect(
            "SELECT value_paise FROM valuations WHERE id = 'v-other'",
          )
          .getSingle();
      expect(row.read<int>('value_paise'), 10000);
    });
  });

  group('privacy', () {
    test('refusals never carry the reference, name, note or amount', () async {
      const ref = 'SECRET-REF-77';
      const name = 'Secret Fund Name';
      const note = 'secret note text';
      final i = await f.instrument(ValuationMethod.nav, name: name);
      final h = await f.repo.createHolding(
        instrumentId: i.id,
        accountRef: ref,
        openedOn: _d(1, 1),
      );
      final manual = await f.holding(ValuationMethod.manual);
      await f.repo.addValuation(
        holdingId: manual.id,
        date: _d(2, 1),
        value: const Money(987654),
        note: note,
      );

      final refused = <Future<Object?> Function()>[
        () => f.repo.createHolding(
          instrumentId: i.id,
          accountRef: ref,
          openedOn: _d(1, 1),
        ),
        () => f.repo.addTransaction(
          holdingId: h.id,
          date: _d(2, 1),
          type: InvestmentTxnType.sell,
          units: const Units(5000000),
          amount: const Money(987654),
          note: note,
        ),
        () => f.repo.addValuation(
          holdingId: manual.id,
          date: _d(2, 1),
          value: const Money(987654),
          note: note,
        ),
        () => f.repo.createInstrument(
          categoryId: 'missing',
          name: name,
          valuationMethod: ValuationMethod.nav,
        ),
      ];
      for (final op in refused) {
        try {
          await op();
          fail('expected a refusal');
        } on InvestmentException catch (e) {
          final text = e.toString();
          for (final secret in [ref, name, note, '987654', '5000000']) {
            expect(text, isNot(contains(secret)));
          }
        }
      }
    });
  });
}
