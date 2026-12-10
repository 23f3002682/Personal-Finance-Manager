import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/domain/monthly_review.dart';
import 'package:expense_manager/features/reports/domain/monthly_review_answer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'monthly_review_fixtures.dart';

void main() {
  final request = reviewRequest();

  group('renderMonthlyReview', () {
    RenderedMonthlyReview render(
      List<Map<String, Object?>> lines, [
      MonthlyReviewRequest? r,
    ]) => renderMonthlyReview(
      validateMonthlyReview(reviewAnswer(lines: lines), r ?? request),
      r ?? request,
    );

    test('fills placeholders; lines sort by insight index', () {
      final review = render([
        reviewLine(
          'f8',
          '{schedule}: {actual} not {expected}, {change} lower '
              '({changePercent}).',
        ),
        reviewLine('f2', '{netWorthChange}: saved {saved}, market {market}.'),
        reviewLine('f7', 'New: {merchant}, {amount} over {count} visits.'),
        reviewLine(
          'f6',
          '{amount} on {category}, {timesMedian} times {median}.',
        ),
      ]);
      expect(review.summary, 'A steady month.');
      expect([for (final l in review.lines) l.insightIndex], [0, 4, 5, 6]);
      expect(
        [for (final l in review.lines) l.code],
        [
          InsightCode.netWorthSplit,
          InsightCode.largeTransaction,
          InsightCode.newMerchant,
          InsightCode.recurringChanged,
        ],
      );
      expect(
        review.lines[0].text,
        '+₹1,23,456: saved -₹5,000, market +₹7,000.50.',
      );
      expect(review.lines[1].text, '₹50,000 on Food, 10 times ₹5,000.');
      // Inserted names are not scanned again for placeholders.
      expect(review.lines[2].text, 'New: Cafe {category}, ₹450 over 3 visits.');
      expect(
        review.lines[3].text,
        'Rent: ₹18,000 not ₹20,000, ₹2,000 lower (10.00%).',
      );
    });

    test('category change and budget: absolute money and percent', () {
      final review = render([
        reviewLine(
          'f5',
          '{category}: {current} vs {previousAverage}, '
              'down {change} ({changePercent}).',
        ),
        reviewLine('f4', '{category}: {actual} of {planned} ({used}).'),
      ]);
      // Sorted by insight index: the budget (2) before the category (3).
      expect(review.lines[0].text, 'Food: ₹12,500.50 of ₹10,000 (125.01%).');
      expect(
        review.lines[1].text,
        '(unknown category): ₹1,000 vs ₹3,000, down ₹2,000 (66.67%).',
      );
    });

    test('savings rate: signed rates and absolute change points', () {
      String text(int current, int previous) => render(
        [
          reviewLine(
            'f3',
            '{savingsRate} vs {previousSavingsRate}: {changePoints}.',
          ),
        ],
        reviewRequest(currentBp: current, previousAverageBp: previous),
      ).lines.single.text;
      expect(text(0, 5), '0.00% vs 0.05%: 0.05 percentage points.');
      expect(text(1234, 734), '12.34% vs 7.34%: 5.00 percentage points.');
      expect(text(-1234, 0), '-12.34% vs 0.00%: 12.34 percentage points.');
    });

    test('64-bit edge rates never wrap the sign (F15-3)', () {
      const maxInt64 = 0x7FFFFFFFFFFFFFFF;
      const minInt64 = -maxInt64 - 1;
      String text(int current, int previous) => render(
        [reviewLine('f3', '{savingsRate} vs {previousSavingsRate}.')],
        reviewRequest(currentBp: current, previousAverageBp: previous),
      ).lines.single.text;
      expect(text(minInt64, 0), '-92233720368547758.08% vs 0.00%.');
      expect(text(-1, maxInt64), '-0.01% vs 92233720368547758.07%.');
      expect(text(-100, 99), '-1.00% vs 0.99%.');
    });

    test('a zero saved amount has no sign', () {
      final review = render([
        reviewLine('f2', 'Saved {saved}.'),
      ], reviewRequest(saved: Money.zero));
      expect(review.lines.single.text, 'Saved ₹0.');
    });
  });

  group('stored review codec', () {
    final review = RenderedMonthlyReview(
      summary: 'A "steady" month.',
      lines: const [
        RenderedReviewLine(
          insightIndex: 0,
          code: InsightCode.netWorthSplit,
          text: 'Up +₹1,000.',
        ),
        RenderedReviewLine(
          insightIndex: 3,
          code: InsightCode.categoryDown,
          text: 'Travel fell.',
        ),
      ],
    );

    test('round-trips', () {
      final json = encodeStoredReview(review);
      expect(
        json,
        '{"v":1,"summary":"A \\"steady\\" month.","lines":['
        '{"index":0,"code":"netWorthSplit","text":"Up +₹1,000."},'
        '{"index":3,"code":"categoryDown","text":"Travel fell."}]}',
      );
      final back = decodeStoredReview(json);
      expect(back.summary, review.summary);
      expect(
        [for (final l in back.lines) (l.insightIndex, l.code, l.text)],
        [for (final l in review.lines) (l.insightIndex, l.code, l.text)],
      );
      expect(
        decodeStoredReview('{"v":1,"summary":"","lines":[]}').lines,
        isEmpty,
      );
    });

    void invalid(String json) => expect(
      () => decodeStoredReview(json),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Invalid stored review',
        ),
      ),
      reason: json,
    );

    const line = '{"index":0,"code":"netWorthSplit","text":"x"}';

    test('rejects v 2', () {
      invalid('{"v":2,"summary":"s","lines":[]}');
      invalid('{"v":1.5,"summary":"s","lines":[]}');
      invalid('{"summary":"s","lines":[]}');
    });

    test('rejects an unknown code', () {
      invalid(
        '{"v":1,"summary":"s","lines":'
        '[{"index":0,"code":"reviewContext","text":"x"}]}',
      );
    });

    test('rejects a repeated or unsorted index', () {
      invalid('{"v":1,"summary":"s","lines":[$line,$line]}');
      invalid(
        '{"v":1,"summary":"s","lines":'
        '[{"index":2,"code":"netWorthSplit","text":"x"},$line]}',
      );
      invalid(
        '{"v":1,"summary":"s","lines":'
        '[{"index":-1,"code":"netWorthSplit","text":"x"}]}',
      );
    });

    test('rejects bad types, extra keys and non-JSON', () {
      invalid('not json');
      invalid('[]');
      invalid('{"v":1,"summary":3,"lines":[]}');
      invalid('{"v":1,"summary":"s","lines":{}}');
      invalid('{"v":1,"summary":"s","lines":[],"x":1}');
      invalid(
        '{"v":1,"summary":"s","lines":'
        '[{"index":"0","code":"netWorthSplit","text":"x"}]}',
      );
      invalid(
        '{"v":1,"summary":"s","lines":'
        '[{"index":0,"code":"netWorthSplit","text":1}]}',
      );
      invalid(
        '{"v":1,"summary":"s","lines":'
        '[{"index":0,"code":"netWorthSplit","text":"x","y":1}]}',
      );
    });
  });
}
