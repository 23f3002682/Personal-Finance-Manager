import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/reports/domain/monthly_review.dart';
import 'package:expense_manager/features/reports/domain/monthly_review_answer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'monthly_review_fixtures.dart';

void main() {
  final request = reviewRequest();

  void rejects(Map<String, Object?> answer, [MonthlyReviewRequest? r]) {
    expect(
      () => validateMonthlyReview(answer, r ?? request),
      throwsA(
        isA<AiException>().having((e) => e.code, 'code', AiErrorCode.malformed),
      ),
    );
  }

  void rejectsLine(String factId, String text) =>
      rejects(reviewAnswer(lines: [reviewLine(factId, text)]));

  void rejectsSummary(String summary) =>
      rejects(reviewAnswer(summary: summary));

  group('validateMonthlyReview shape', () {
    test('a valid answer with some insights unanswered is accepted', () {
      final answer = validateMonthlyReview(
        reviewAnswer(
          summary: '  A steady month.  ',
          lines: [
            reviewLine('f5', ' Travel fell by {changePercent} to {current}. '),
            reviewLine('f2', 'Net worth moved by {netWorthChange}.'),
          ],
        ),
        request,
      );
      expect(answer.summary, 'A steady month.');
      expect(answer.textByFactId, {
        'f5': 'Travel fell by {changePercent} to {current}.',
        'f2': 'Net worth moved by {netWorthChange}.',
      });
      expect(
        validateMonthlyReview(
          reviewAnswer(lines: const []),
          request,
        ).textByFactId,
        isEmpty,
      );
    });

    test('an extra top-level key', () {
      rejects({...reviewAnswer(), 'note': 'x'});
    });

    test('a missing summary', () {
      rejects({'lines': const <Object>[]});
    });

    test('a missing lines', () {
      rejects({'summary': 'A month.'});
    });

    test('summary a number', () => rejects(reviewAnswer(summary: 3)));

    test('lines not a list', () {
      rejects(reviewAnswer(lines: {'factId': 'f2', 'text': 'x'}));
      rejects(reviewAnswer(lines: 'f2'));
    });

    test('a line with an extra key', () {
      rejects(
        reviewAnswer(
          lines: [
            {'factId': 'f2', 'text': 'A line.', 'extra': true},
          ],
        ),
      );
    });

    test('a line that is not a map or misses a key or has wrong types', () {
      rejects(reviewAnswer(lines: ['f2']));
      rejects(
        reviewAnswer(
          lines: [
            {'factId': 'f2'},
          ],
        ),
      );
      rejects(
        reviewAnswer(
          lines: [
            {'factId': 2, 'text': 'A line.'},
          ],
        ),
      );
      rejects(
        reviewAnswer(
          lines: [
            {'factId': 'f2', 'text': null},
          ],
        ),
      );
    });

    test('an unknown factId', () => rejectsLine('f9', 'A line.'));

    test('the context fact f1', () => rejectsLine('f1', 'A line.'));

    test('a repeated factId', () {
      rejects(
        reviewAnswer(
          lines: [reviewLine('f2', 'One.'), reviewLine('f2', 'Two.')],
        ),
      );
    });

    test('more lines than insights', () {
      rejects(
        reviewAnswer(
          lines: [
            for (var i = 2; i <= 8; i++) reviewLine('f$i', 'A line.'),
            reviewLine('f2', 'Again.'),
          ],
        ),
      );
    });
  });

  group('validateMonthlyReview text', () {
    test('an empty or whitespace summary', () {
      rejectsSummary('');
      rejectsSummary('   ');
    });

    test('a summary of 401 units fails; 400 passes', () {
      rejectsSummary('a' * 401);
      expect(
        validateMonthlyReview(
          reviewAnswer(summary: 'a' * 400),
          request,
        ).summary,
        hasLength(400),
      );
      // Trimmed before measuring.
      expect(
        validateMonthlyReview(
          reviewAnswer(summary: ' ${'a' * 400} '),
          request,
        ).summary,
        hasLength(400),
      );
    });

    test('a line of 241 units fails; 240 passes; empty fails', () {
      rejectsLine('f2', 'a' * 241);
      rejectsLine('f2', '  ');
      expect(
        validateMonthlyReview(
          reviewAnswer(lines: [reviewLine('f2', 'a' * 240)]),
          request,
        ).textByFactId['f2'],
        hasLength(240),
      );
    });

    test('a digit', () {
      rejectsLine('f2', 'Up 3 times.');
      rejectsSummary('Up 3 times.');
    });

    test('an Arabic-Indic digit', () {
      rejectsLine('f2', 'Up ٣ times.');
      rejectsSummary('Up ٣ times.');
    });

    test('a rupee sign', () {
      rejectsLine('f2', 'Up by ₹ a lot.');
      rejectsSummary('Up by ₹ a lot.');
    });

    test('a newline, a tab, DEL, a C1 control, U+2028 and U+2029', () {
      for (final bad in ['\n', '\t', '\r', '\u0000', '\u007f', '\u0085']) {
        rejectsLine('f2', 'One.${bad}Two.');
        rejectsSummary('One.${bad}Two.');
      }
      rejectsLine('f2', 'One. Two.');
      rejectsSummary('One. Two.');
      // Even where trimming would remove it.
      rejectsLine('f2', 'One.\n');
    });

    test('a link', () {
      rejectsLine('f2', 'See HTTP://x for more.');
      rejectsLine('f2', 'See www.x for more.');
      rejectsSummary('See Http://x.');
      rejectsSummary('See WWW.x.');
    });

    test('an unknown placeholder', () {
      rejectsLine('f2', 'Moved by {unknown}.');
    });

    test('a placeholder the fact does not allow', () {
      rejectsLine('f4', 'You spent {amount}.');
      rejectsLine('f2', 'Changed by {other}.'); // other is unknown here
    });

    test('a placeholder in the summary', () {
      rejectsSummary('Net worth moved by {netWorthChange}.');
    });

    test('a lone brace and a doubled placeholder', () {
      rejectsLine('f4', 'Spent { on food.');
      rejectsLine('f4', 'Spent } on food.');
      rejectsLine('f4', 'Spent on {{category}}.');
      rejectsLine('f4', 'Spent on {category.');
      rejectsLine('f4', 'Spent on {cat_egory}.');
      rejectsSummary('A { month.');
    });
  });
}
