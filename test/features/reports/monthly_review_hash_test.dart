import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/domain/monthly_review.dart';
import 'package:flutter_test/flutter_test.dart';

import 'monthly_review_fixtures.dart';

void main() {
  group('inputHash', () {
    String hash(
      List<Insight> shown, {
      Map<String, String> names = reviewCategoryNames,
      ReportFlags? flags,
      int hiddenCount = 2,
      YearMonth? month,
    }) => buildMonthlyReviewRequest(
      reviewMonth(shown, flags: flags, hiddenCount: hiddenCount, month: month),
      categoryNames: names,
    )!.inputHash;

    test('is equal for equal inputs', () {
      expect(hash(reviewInsights()), hash(reviewInsights()));
    });

    test('changes with one paisa, one name, one flag or the month', () {
      final base = hash(reviewInsights());
      final changes = {
        'one paisa': hash(reviewInsights(foodActual: const Money(1250051))),
        'one category name': hash(
          reviewInsights(),
          names: {'cat-food': 'Food!', 'cat-travel': 'Travel'},
        ),
        'a missing category name': hash(
          reviewInsights(),
          names: {'cat-travel': 'Travel'},
        ),
        'one flag': hash(reviewInsights(), flags: ReportFlags(inTransit: true)),
        'one flag count': hash(
          reviewInsights(),
          flags: ReportFlags(missingStatementMonths: 1),
        ),
        'hidden count': hash(reviewInsights(), hiddenCount: 3),
        'month': hash(reviewInsights(), month: YearMonth(2025, 4)),
        'market unknown': hash(reviewInsights(market: null)),
      };
      for (final entry in changes.entries) {
        expect(entry.value, isNot(base), reason: entry.key);
      }
      // A figure that never reaches the payload still changes the hash.
      final renamed = reviewInsights()
        ..[6] = RecurringChangedInsight(
          scheduleId: 'sch-1',
          scheduleName: 'Rent!',
          expected: const Money(2000000),
          actual: const Money(2200000),
        );
      expect(hash(renamed), isNot(base));
      final redated = reviewInsights()
        ..[4] = LargeTransactionInsight(
          entryId: 'entry-1',
          date: LocalDate(2025, 3, 15),
          categoryId: 'cat-food',
          merchant: 'Shop',
          amount: const Money(5000000),
          median: const Money(500000),
          timesMedian: 10,
        );
      expect(hash(redated), isNot(base));
    });
  });
}
