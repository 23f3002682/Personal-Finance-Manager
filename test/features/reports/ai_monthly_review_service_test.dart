import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/ai/data/ai_insight_repository.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/reports/domain/flags.dart';
import 'package:expense_manager/features/reports/domain/insights.dart';
import 'package:expense_manager/features/reports/domain/monthly_review.dart';
import 'package:expense_manager/features/reports/domain/monthly_review_answer.dart';
import 'package:expense_manager/features/reports/services/ai_monthly_review_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';

final _march = YearMonth(2025, 3);

MonthlyInsights _insights({Money actual = const Money(1250050)}) =>
    MonthlyInsights(
      month: _march,
      shown: [
        SavingsRateInsight(currentBp: 2500, previousAverageBp: 2000),
        BudgetInsight(
          code: InsightCode.budgetOver,
          categoryId: 'cat-food',
          planned: const Money(1000000),
          actual: actual,
          usedBp: 12501,
        ),
      ],
      hiddenCount: 0,
      flags: ReportFlags.none,
    );

const _names = {'cat-food': 'Food'};

Map<String, Object?> _good() => {
  'summary': 'You saved more than usual.',
  'lines': [
    {'factId': 'f3', 'text': '{category} went over plan at {actual}.'},
  ],
};

void main() {
  late AppDatabase db;
  late AiMonthlyReviewService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    service = AiMonthlyReviewService(
      repository: AiInsightRepository(
        db,
        clock: FixedClock(DateTime.utc(2025, 4, 2)),
        ids: SequentialIdGenerator(),
      ),
    );
  });

  MonthlyReviewRequest request([MonthlyInsights? insights]) =>
      service.prepare(insights ?? _insights(), categoryNames: _names)!;

  Future<int> rowCount() async => (await db.select(db.aiInsights).get()).length;

  test('AI off: prepare and stored need no client', () async {
    // Neither method takes an AiClient; only send does.
    final MonthlyReviewRequest? Function(
      MonthlyInsights, {
      required Map<String, String> categoryNames,
    })
    prepare = service.prepare;
    final Future<MonthlyReview?> Function(YearMonth) stored = service.stored;
    expect(prepare(_insights(), categoryNames: _names), isNotNull);
    expect(
      prepare(
        MonthlyInsights(
          month: _march,
          shown: const [],
          hiddenCount: 0,
          flags: ReportFlags.none,
        ),
        categoryNames: _names,
      ),
      isNull,
    );
    expect(await stored(_march), isNull);
  });

  for (final model in [null, '', '   ']) {
    test('noModel ("$model") with zero client calls', () async {
      final client = FakeAiClient(jsonResults: [_good()]);
      await expectLater(
        service.send(request(), client, model: model),
        throwsA(
          isA<AiException>().having((e) => e.code, 'code', AiErrorCode.noModel),
        ),
      );
      expect(client.calls, isEmpty);
      expect(await rowCount(), 0);
    });
  }

  for (final code in [
    AiErrorCode.offline,
    AiErrorCode.timeout,
    AiErrorCode.quota,
  ]) {
    test(
      '${code.name} passes through; nothing stored; older review kept',
      () async {
        final first = await service.send(
          request(),
          FakeAiClient(jsonResults: [_good()]),
          model: 'gemini-a',
        );
        final client = FakeAiClient(jsonResults: [AiException(code)]);
        await expectLater(
          service.send(
            request(_insights(actual: const Money(1300000))),
            client,
            model: 'gemini-b',
          ),
          throwsA(isA<AiException>().having((e) => e.code, 'code', code)),
        );
        expect(client.calls, hasLength(1));
        expect(await rowCount(), 1);
        final kept = (await service.stored(_march))!;
        expect(kept.model, 'gemini-a');
        expect(kept.inputHash, first.inputHash);
        expect(kept.lines.single.text, first.lines.single.text);
      },
    );
  }

  test('a malformed answer throws malformed and stores nothing', () async {
    final client = FakeAiClient(
      jsonResults: [
        {'summary': 'You saved 3 times more.', 'lines': const <Object>[]},
      ],
    );
    await expectLater(
      service.send(request(), client, model: 'gemini-a'),
      throwsA(
        isA<AiException>().having((e) => e.code, 'code', AiErrorCode.malformed),
      ),
    );
    expect(await rowCount(), 0);
    expect(await service.stored(_march), isNull);
  });

  test('a rendered review over the stored limit → malformed (F16-1)', () async {
    final req = service.prepare(
      _insights(),
      categoryNames: {'cat-food': 'Food' * 250},
    )!;
    final answer = {
      'summary': 'A long month.',
      // 24 × 10 = 240 units: the longest line text allowed.
      'lines': [
        {'factId': 'f3', 'text': '{category}' * 24},
      ],
    };
    final rendered = renderMonthlyReview(
      validateMonthlyReview(answer, req),
      req,
    );
    expect(
      encodeStoredReview(rendered).length,
      greaterThan(maxAiInsightTextLength),
    );
    final client = FakeAiClient(jsonResults: [answer]);
    await expectLater(
      service.send(req, client, model: 'gemini-a'),
      throwsA(
        isA<AiException>().having((e) => e.code, 'code', AiErrorCode.malformed),
      ),
    );
    expect(client.calls, hasLength(1));
    expect(await rowCount(), 0);
  });

  test('success: one call, stored, and current for its request', () async {
    final client = FakeAiClient(jsonResults: [_good()]);
    final req = request();
    final review = await service.send(req, client, model: 'gemini-a');
    expect(client.calls, hasLength(1));
    expect(client.calls.single.prompt, AiPrompt.monthlyReviewV1);
    expect(client.calls.single.body, req.payload.body);
    expect(review.summary, 'You saved more than usual.');
    expect(review.lines.single.text, 'Food went over plan at ₹12,500.50.');
    expect(review.lines.single.insightIndex, 1);
    expect(review.isCurrentFor(req), isTrue);

    final stored = (await service.stored(_march))!;
    expect(stored.month, _march);
    expect(stored.summary, review.summary);
    expect(stored.lines.single.text, review.lines.single.text);
    expect(stored.lines.single.code, InsightCode.budgetOver);
    expect(stored.model, 'gemini-a');
    expect(stored.promptVersion, 'review-v1');
    expect(stored.createdAt, DateTime.utc(2025, 4, 2));
    expect(stored.inputHash, req.inputHash);
    expect(stored.isCurrentFor(request()), isTrue);

    // A changed figure gives a new hash, so the stored review is stale.
    final changed = request(_insights(actual: const Money(1250051)));
    expect(changed.inputHash, isNot(req.inputHash));
    expect(stored.isCurrentFor(changed), isFalse);
  });

  test('a corrupt stored review throws StateError', () async {
    await db.customStatement(
      'INSERT INTO ai_insights (id, month, kind, input_hash, prompt_version, '
      "model, text_or_json, created_at) VALUES ('x', '2025-03', "
      "'monthlyReview', '${'a' * 64}', 'review-v1', 'm', '{\"v\":2}', "
      "'2025-04-02T00:00:00.000Z')",
    );
    await expectLater(service.stored(_march), throwsStateError);
  });
}
