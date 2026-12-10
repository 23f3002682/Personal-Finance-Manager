import 'package:expense_manager/app/reports/insight_wording.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:flutter_test/flutter_test.dart';

const _names = {'cat-food': 'Food'};

({String title, String detail}) _text(Insight i) =>
    insightText(i, categoryNames: _names);

BudgetInsight _budget(InsightCode code, {int? usedBp = 12500}) => BudgetInsight(
  code: code,
  categoryId: 'cat-food',
  planned: const Money(1000000),
  actual: const Money(1250050),
  usedBp: usedBp,
);

CategoryChangeInsight _category(
  InsightCode code, {
  required Money change,
  required int changeBp,
  String id = 'cat-food',
}) => CategoryChangeInsight(
  code: code,
  categoryId: id,
  current: const Money(300000),
  previousAverage: const Money(200000),
  change: change,
  changeBp: changeBp,
);

LargeTransactionInsight _large({String? merchant, String id = 'cat-food'}) =>
    LargeTransactionInsight(
      entryId: 'e-1',
      date: LocalDate(2026, 10, 9),
      categoryId: id,
      merchant: merchant,
      amount: const Money(900000),
      median: const Money(150000),
      timesMedian: 6,
    );

void main() {
  group('NetWorthSplit', () {
    test('all parts known, positive', () {
      final t = _text(
        const NetWorthSplitInsight(
          change: Money(5000000),
          saved: Money(3000000),
          market: Money(1500050),
          other: Money(499950),
        ),
      );
      expect(t.title, 'Net worth +₹50,000');
      expect(
        t.detail,
        'Saved +₹30,000 · Market +₹15,000.50 · Other +₹4,999.50',
      );
    });

    test('market and other unknown say not available, never zero', () {
      final t = _text(
        const NetWorthSplitInsight(
          change: Money(100000),
          saved: Money(100000),
          market: null,
          other: null,
        ),
      );
      expect(
        t.detail,
        'Saved +₹1,000 · Market not available · Other not available',
      );
    });

    test('negative saved and change keep their minus sign', () {
      final t = _text(
        const NetWorthSplitInsight(
          change: Money(-250000),
          saved: Money(-400000),
          market: Money.zero,
          other: Money(150000),
        ),
      );
      expect(t.title, 'Net worth -₹2,500');
      expect(t.detail, 'Saved -₹4,000 · Market ₹0 · Other +₹1,500');
    });
  });

  group('SavingsRate', () {
    test('up from the average', () {
      final t = _text(
        SavingsRateInsight(currentBp: 2500, previousAverageBp: 2000),
      );
      expect(t.title, 'Savings rate 25.00%');
      expect(
        t.detail,
        'Up 5.00 percentage points from the 3-month average of 20.00%',
      );
    });

    test('down from the average', () {
      final t = _text(
        SavingsRateInsight(currentBp: 1000, previousAverageBp: 2250),
      );
      expect(
        t.detail,
        'Down 12.50 percentage points from the 3-month average of 22.50%',
      );
    });

    test('negative current rate', () {
      final t = _text(
        SavingsRateInsight(currentBp: -500, previousAverageBp: 1000),
      );
      expect(t.title, 'Savings rate -5.00%');
      expect(
        t.detail,
        'Down 15.00 percentage points from the 3-month average of 10.00%',
      );
    });
  });

  group('Budget', () {
    test('over', () {
      final t = _text(_budget(InsightCode.budgetOver));
      expect(t.title, 'Food is over budget');
      expect(t.detail, 'Spent ₹12,500.50 of ₹10,000');
    });

    test('near with a used percentage', () {
      final t = _text(_budget(InsightCode.budgetNear, usedBp: 8500));
      expect(t.title, 'Food is close to its budget');
      expect(t.detail, 'Spent ₹12,500.50 of ₹10,000 (85.00%)');
    });

    test('near without a plan drops the bracket', () {
      final t = _text(_budget(InsightCode.budgetNear, usedBp: null));
      expect(t.detail, 'Spent ₹12,500.50 of ₹10,000');
    });

    test('unknown category id never shows the raw id', () {
      final t = insightText(
        _budget(InsightCode.budgetOver),
        categoryNames: const {},
      );
      expect(t.title, '(unknown category) is over budget');
      expect(t.title, isNot(contains('cat-food')));
    });
  });

  group('CategoryChange', () {
    test('up with a positive percentage', () {
      final t = _text(
        _category(
          InsightCode.categoryUp,
          change: const Money(100000),
          changeBp: 5000,
        ),
      );
      expect(t.title, 'Food spending up ₹1,000');
      expect(
        t.detail,
        '₹3,000 this month against a 3-month average of ₹2,000 (+50.00%)',
      );
    });

    test('down shows the amount without a minus and a negative percentage', () {
      final t = _text(
        _category(
          InsightCode.categoryDown,
          change: const Money(-100000),
          changeBp: -3333,
        ),
      );
      expect(t.title, 'Food spending down ₹1,000');
      expect(
        t.detail,
        '₹3,000 this month against a 3-month average of ₹2,000 (-33.33%)',
      );
    });

    test('unknown category id', () {
      final t = _text(
        _category(
          InsightCode.categoryUp,
          change: const Money(100000),
          changeBp: 5000,
          id: 'gone',
        ),
      );
      expect(t.title, '(unknown category) spending up ₹1,000');
    });
  });

  group('LargeTransaction', () {
    test('with a merchant', () {
      final t = _text(_large(merchant: 'Shop A'));
      expect(t.title, 'Large expense of ₹9,000');
      expect(
        t.detail,
        'Shop A on 2026-10-09 · 6× the usual Food expense of ₹1,500',
      );
    });

    test('without a merchant the category name stands in', () {
      final t = _text(_large());
      expect(
        t.detail,
        'Food on 2026-10-09 · 6× the usual Food expense of ₹1,500',
      );
    });

    test('unknown category id', () {
      final t = _text(_large(id: 'gone'));
      expect(
        t.detail,
        '(unknown category) on 2026-10-09 · 6× the usual '
        '(unknown category) expense of ₹1,500',
      );
    });
  });

  group('NewMerchant', () {
    test('one purchase', () {
      final t = _text(
        NewMerchantInsight(
          merchant: 'Shop B',
          amount: const Money(45000),
          count: 1,
        ),
      );
      expect(t.title, 'New merchant: Shop B');
      expect(t.detail, '₹450 in 1 purchase');
    });

    test('two purchases', () {
      final t = _text(
        NewMerchantInsight(
          merchant: 'Shop B',
          amount: const Money(45050),
          count: 2,
        ),
      );
      expect(t.detail, '₹450.50 in 2 purchases');
    });
  });

  test('RecurringChanged', () {
    final t = _text(
      RecurringChangedInsight(
        scheduleId: 'sch-1',
        scheduleName: 'Rent',
        expected: const Money(2000000),
        actual: const Money(1800000),
      ),
    );
    expect(t.title, 'Rent changed');
    expect(t.detail, '₹18,000 instead of ₹20,000');
  });

  group('aiReviewErrorText', () {
    const expected = {
      AiErrorCode.noKey: 'Add your Gemini key in Settings.',
      AiErrorCode.noModel: 'Choose a Gemini model in Settings.',
      AiErrorCode.offline: 'You are offline. Nothing was sent.',
      AiErrorCode.timeout: 'Gemini took too long. Try again.',
      AiErrorCode.quota: 'Gemini quota reached. Try again later.',
      AiErrorCode.unauthorized: 'Gemini did not accept the key.',
      AiErrorCode.refused: 'Gemini declined to write this review.',
      AiErrorCode.malformed:
          "Gemini's answer could not be used. Nothing was saved.",
      AiErrorCode.server: 'Gemini had a problem. Try again later.',
    };

    test('covers every code', () {
      expect(expected.keys.toSet(), AiErrorCode.values.toSet());
    });

    for (final entry in expected.entries) {
      test(entry.key.name, () {
        expect(aiReviewErrorText(entry.key), entry.value);
      });
    }
  });
}
