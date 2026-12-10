import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/imports/services/coverage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  LocalDate d(String iso) => LocalDate.parse(iso);

  test(
    'full month reconciled, half month, acceptedIncomplete, gap, multi-month',
    () {
      final grid = coverage(
        committedBatches: [
          // Jan: full month reconciled
          (
            accountId: 'a1',
            start: d('2026-01-01'),
            end: d('2026-01-31'),
            reconcileStatus: 'reconciled',
            openingPaise: null,
            closingPaise: null,
          ),
          // Feb: half month reconciled
          (
            accountId: 'a1',
            start: d('2026-02-01'),
            end: d('2026-02-14'),
            reconcileStatus: 'reconciled',
            openingPaise: null,
            closingPaise: null,
          ),
          // Mar: full month acceptedIncomplete
          (
            accountId: 'a1',
            start: d('2026-03-01'),
            end: d('2026-03-31'),
            reconcileStatus: 'acceptedIncomplete',
            openingPaise: null,
            closingPaise: null,
          ),
          // Apr: gap (no batch)
          // May-Jun: single reconciled batch spanning May 15 to Jun 30
          (
            accountId: 'a1',
            start: d('2026-05-15'),
            end: d('2026-06-30'),
            reconcileStatus: 'reconciled',
            openingPaise: null,
            closingPaise: null,
          ),
          // Batch for an unlisted account is ignored.
          (
            accountId: 'other',
            start: d('2026-04-01'),
            end: d('2026-04-30'),
            reconcileStatus: 'reconciled',
            openingPaise: null,
            closingPaise: null,
          ),
        ],
        accountIds: ['a1', 'a2'],
        firstMonth: d('2026-01-01'),
        lastMonth: d('2026-06-30'),
      );

      expect(grid.months, [
        YearMonth(2026, 1),
        YearMonth(2026, 2),
        YearMonth(2026, 3),
        YearMonth(2026, 4),
        YearMonth(2026, 5),
        YearMonth(2026, 6),
      ]);
      expect(
        grid.statusFor('a1', YearMonth(2026, 1)),
        CoverageStatus.reconciled,
      );
      expect(
        grid.statusFor('a1', YearMonth(2026, 2)),
        CoverageStatus.incomplete,
      );
      expect(
        grid.statusFor('a1', YearMonth(2026, 3)),
        CoverageStatus.incomplete,
      );
      expect(grid.statusFor('a1', YearMonth(2026, 4)), CoverageStatus.missing);
      expect(
        grid.statusFor('a1', YearMonth(2026, 5)),
        CoverageStatus.incomplete,
      );
      expect(
        grid.statusFor('a1', YearMonth(2026, 6)),
        CoverageStatus.reconciled,
      );

      for (final m in grid.months) {
        expect(grid.statusFor('a2', m), CoverageStatus.missing);
      }
    },
  );

  test('contiguous and overlapping reconciled batches cover a month', () {
    final grid = coverage(
      committedBatches: [
        (
          accountId: 'a1',
          start: d('2024-02-01'),
          end: d('2024-02-15'),
          reconcileStatus: 'reconciled',
          openingPaise: null,
          closingPaise: null,
        ),
        (
          accountId: 'a1',
          start: d('2024-02-16'),
          end: d('2024-02-29'),
          reconcileStatus: 'reconciled',
          openingPaise: null,
          closingPaise: null,
        ),
        // Gap of 1 day in March (Mar 15 missing)
        (
          accountId: 'a1',
          start: d('2024-03-01'),
          end: d('2024-03-14'),
          reconcileStatus: 'reconciled',
          openingPaise: null,
          closingPaise: null,
        ),
        (
          accountId: 'a1',
          start: d('2024-03-16'),
          end: d('2024-03-31'),
          reconcileStatus: 'reconciled',
          openingPaise: null,
          closingPaise: null,
        ),
        // April fully reconciled + acceptedIncomplete overlap -> incomplete
        (
          accountId: 'a1',
          start: d('2024-04-01'),
          end: d('2024-04-30'),
          reconcileStatus: 'reconciled',
          openingPaise: null,
          closingPaise: null,
        ),
        (
          accountId: 'a1',
          start: d('2024-04-10'),
          end: d('2024-04-12'),
          reconcileStatus: 'acceptedIncomplete',
          openingPaise: null,
          closingPaise: null,
        ),
      ],
      accountIds: ['a1'],
      firstMonth: d('2024-02-10'),
      lastMonth: d('2024-04-05'),
    );

    expect(grid.statusFor('a1', YearMonth(2024, 2)), CoverageStatus.reconciled);
    expect(grid.statusFor('a1', YearMonth(2024, 3)), CoverageStatus.incomplete);
    expect(grid.statusFor('a1', YearMonth(2024, 4)), CoverageStatus.incomplete);
  });

  group('bridge between reconciled statements', () {
    _Batch b(
      String start,
      String end, {
      int? opening,
      int? closing,
      String status = 'reconciled',
    }) => (
      accountId: 'a1',
      start: d(start),
      end: d(end),
      reconcileStatus: status,
      openingPaise: opening,
      closingPaise: closing,
    );
    CoverageStatus status(List<_Batch> batches, int month) => coverage(
      committedBatches: batches,
      accountIds: ['a1'],
      firstMonth: d('2025-09-01'),
      lastMonth: d('2025-11-30'),
    ).statusFor('a1', YearMonth(2025, month));

    // Sep 1-Oct 2 closes at 1000 = Oct's opening; Oct 3-29 closes at 2000.
    final september = b('2025-09-01', '2025-10-02', opening: 0, closing: 1000);

    test('equal balances bridge Oct 30-Nov 1; Nov 29-30 stay open', () {
      final batches = [
        september,
        b('2025-10-03', '2025-10-29', opening: 1000, closing: 2000),
        b('2025-11-02', '2025-11-28', opening: 2000, closing: 3000),
      ];
      expect(status(batches, 9), CoverageStatus.reconciled);
      expect(status(batches, 10), CoverageStatus.reconciled);
      expect(status(batches, 11), CoverageStatus.incomplete);
    });

    test('the bridge does not depend on the input order', () {
      final batches = [
        b('2025-11-02', '2025-11-30', opening: 2000, closing: 3000),
        b('2025-10-03', '2025-10-29', opening: 1000, closing: 2000),
        september,
      ];
      expect(status(batches, 10), CoverageStatus.reconciled);
      expect(status(batches, 11), CoverageStatus.reconciled);
    });

    test('unequal balances do not bridge', () {
      final batches = [
        september,
        b('2025-10-03', '2025-10-29', opening: 1000, closing: 2000),
        b('2025-11-02', '2025-11-30', opening: 2001, closing: 3000),
      ];
      expect(status(batches, 10), CoverageStatus.incomplete);
      expect(status(batches, 11), CoverageStatus.incomplete);
    });

    test('a null balance on either side does not bridge', () {
      final nullClosing = [
        september,
        b('2025-10-03', '2025-10-29', opening: 1000),
        b('2025-11-02', '2025-11-30', opening: 2000, closing: 3000),
      ];
      expect(status(nullClosing, 10), CoverageStatus.incomplete);
      final nullOpening = [
        september,
        b('2025-10-03', '2025-10-29', opening: 1000, closing: 2000),
        b('2025-11-02', '2025-11-30', closing: 3000),
      ];
      expect(status(nullOpening, 10), CoverageStatus.incomplete);
      expect(status(nullOpening, 11), CoverageStatus.incomplete);
    });

    test('an acceptedIncomplete batch in the pair does not bridge', () {
      final batches = [
        b('2025-10-01', '2025-10-29', opening: 1000, closing: 2000),
        b(
          '2025-11-02',
          '2025-11-30',
          opening: 2000,
          closing: 3000,
          status: 'acceptedIncomplete',
        ),
      ];
      expect(status(batches, 10), CoverageStatus.incomplete);
      final reversed = [
        b(
          '2025-10-01',
          '2025-10-29',
          opening: 1000,
          closing: 2000,
          status: 'acceptedIncomplete',
        ),
        b('2025-11-02', '2025-11-30', opening: 2000, closing: 3000),
      ];
      expect(status(reversed, 11), CoverageStatus.incomplete);
    });

    test('another batch overlapping the gap blocks the bridge', () {
      // The third batch starts before A and ends inside the gap (Oct 30), so
      // A and B stay a consecutive pair after sorting. Without the overlap
      // check, Oct 30-Nov 1 would bridge and November would be reconciled.
      final batches = [
        b('2025-09-25', '2025-10-30', opening: 0, closing: 5),
        b('2025-10-01', '2025-10-29', opening: 1000, closing: 2000),
        b('2025-11-02', '2025-11-30', opening: 2000, closing: 3000),
      ];
      expect(status(batches, 11), CoverageStatus.incomplete);
      // Control: without the third batch the same pair bridges.
      expect(status(batches.sublist(1), 11), CoverageStatus.reconciled);
    });

    test('a gap of maxCoverageBridgeDays (20) days bridges', () {
      expect(maxCoverageBridgeDays, 20);
      // Gap Oct 3-Oct 22 inclusive = 20 days.
      final batches = [
        september,
        b('2025-10-23', '2025-11-30', opening: 1000, closing: 2000),
      ];
      expect(status(batches, 10), CoverageStatus.reconciled);
    });

    test('a gap of 21 days does not bridge', () {
      // Gap Oct 3-Oct 23 inclusive = 21 days.
      final batches = [
        september,
        b('2025-10-24', '2025-11-30', opening: 1000, closing: 2000),
      ];
      expect(status(batches, 10), CoverageStatus.incomplete);
    });

    test('a whole missing month between chained statements is not covered', () {
      // September closes at 1000 and November opens at 1000 (October's
      // movement nets to zero), but no statement covers October.
      final batches = [
        b('2025-09-01', '2025-09-30', opening: 0, closing: 1000),
        b('2025-11-01', '2025-11-30', opening: 1000, closing: 2000),
      ];
      expect(status(batches, 9), CoverageStatus.reconciled);
      expect(status(batches, 10), CoverageStatus.missing);
      expect(status(batches, 11), CoverageStatus.reconciled);
    });
  });

  test('same month accepts arbitrary day order; later firstMonth throws', () {
    final single = coverage(
      committedBatches: const [],
      accountIds: ['a1'],
      firstMonth: d('2026-04-20'),
      lastMonth: d('2026-04-02'),
    );
    expect(single.months, [YearMonth(2026, 4)]);
    expect(single.statusFor('a1', YearMonth(2026, 4)), CoverageStatus.missing);

    expect(
      () => coverage(
        committedBatches: const [],
        accountIds: ['a1'],
        firstMonth: d('2026-05-01'),
        lastMonth: d('2026-04-30'),
      ),
      throwsArgumentError,
    );
  });
}

typedef _Batch = ({
  String accountId,
  LocalDate start,
  LocalDate end,
  String reconcileStatus,
  int? openingPaise,
  int? closingPaise,
});
