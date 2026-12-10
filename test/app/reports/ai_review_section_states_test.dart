import 'dart:async';

import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/reports/monthly_review_providers.dart';
import 'package:expense_manager/app/reports/review_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';
import '../phase_d/phase_d_harness.dart' show tapIt;
import 'reports_harness.dart';

const _write = 'Write a review with Gemini';

/// The review of 2026-10 is shown for November on the fixed 2026-11-17 clock.
final _reviewed = YearMonth(2026, 10);

Map<String, Object?> _good() => {
  'summary': 'A quiet month overall.',
  'lines': [
    {'factId': 'f2', 'text': 'Your net worth moved by {netWorthChange}.'},
  ],
};

/// A client that waits for [gate] before answering.
final class _GatedClient implements AiClient {
  final Completer<void> gate = Completer<void>();

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    await gate.future;
    return _good();
  }

  @override
  Future<List<String>> listModels() async => const [];
}

void main() {
  late ReportsHarness h;
  final visible = ValueNotifier<bool>(true);
  setUp(() async {
    h = await ReportsHarness.create();
    visible.value = true;
  });
  tearDown(() => h.dispose());

  Future<ProviderContainer> show(
    WidgetTester tester, {
    required Override clientOverride,
    List<Override> overrides = const [],
  }) async {
    await h.base.services.settings.setAiModel('gemini-test');
    await h.pump(
      tester,
      Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (_, on, _) => on
              ? ReviewTab(period: ReportPeriod.month(YearMonth(2026, 11)))
              : const SizedBox(),
        ),
      ),
      overrides: [clientOverride, ...overrides],
    );
    return ProviderScope.containerOf(tester.element(find.byType(Scaffold)));
  }

  testWidgets('an AI settings error is not shown as "AI review is off" '
      '(F17-2)', (tester) async {
    await show(
      tester,
      clientOverride: aiClientProvider.overrideWith(
        (ref) async => throw StateError('secret detail'),
      ),
    );
    expect(find.text('Could not check AI settings.'), findsOneWidget);
    expect(find.textContaining('AI review is off'), findsNothing);
    expect(find.textContaining('secret detail'), findsNothing);
  });

  testWidgets('a stored review that cannot be read still allows writing '
      '(F17-3)', (tester) async {
    final fake = FakeAiClient(jsonResults: [_good()]);
    await show(
      tester,
      clientOverride: aiClientProvider.overrideWith((ref) async => fake),
      overrides: [
        storedMonthlyReviewProvider.overrideWith(
          (ref, month) async => throw StateError('corrupt'),
        ),
      ],
    );
    expect(find.text('Could not read the saved AI review.'), findsOneWidget);
    expect(find.text(_write), findsOneWidget);
    await tapIt(tester, find.text(_write));
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(fake.calls, hasLength(1));
  });

  testWidgets('leaving the tab while Gemini answers does not throw and still '
      'reloads the reviewed month and the call count (F17-2, F17-6)', (
    tester,
  ) async {
    final client = _GatedClient();
    var builds = 0;
    final container = await show(
      tester,
      clientOverride: aiClientProvider.overrideWith((ref) async => client),
      overrides: [
        aiCallsThisMonthProvider.overrideWith((ref) async => ++builds),
      ],
    );
    final storedSub = container.listen(
      storedMonthlyReviewProvider(_reviewed),
      (_, _) {},
    );
    final callsSub = container.listen(aiCallsThisMonthProvider, (_, _) {});
    addTearDown(storedSub.close);
    addTearDown(callsSub.close);
    await tester.runAsync(
      () => container.read(aiCallsThisMonthProvider.future),
    );
    final buildsBefore = builds;
    expect(
      await container.read(storedMonthlyReviewProvider(_reviewed).future),
      isNull,
    );

    await tapIt(tester, find.text(_write));
    await tester.tap(find.text('Send'));
    await tester.pump(const Duration(seconds: 1));
    visible.value = false;
    await tester.pump();
    expect(find.byType(ReviewTab), findsNothing);

    client.gate.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final stored = await tester.runAsync(
      () => container.read(storedMonthlyReviewProvider(_reviewed).future),
    );
    expect(stored, isNotNull);
    await tester.runAsync(
      () => container.read(aiCallsThisMonthProvider.future),
    );
    expect(builds, greaterThan(buildsBefore));
  });
}
