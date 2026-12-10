import 'dart:async';

import 'package:expense_manager/app/ai_services.dart';
import 'package:expense_manager/app/reports/ai_review_section.dart';
import 'package:expense_manager/app/reports/reports_providers.dart';
import 'package:expense_manager/app/reports/review_tab.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/reports/domain/period.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';
import '../phase_d/phase_d_harness.dart' show tapIt;
import 'reports_harness.dart';

const _offText =
    'AI review is off. Turn on AI and add a key in Settings to have Gemini '
    'write a short review of these insights.';
const _write = 'Write a review with Gemini';
const _noticeText =
    'Only insight types, percentages, counts and yes/no flags are sent. No '
    'amounts, names, dates or transactions leave this device.';

/// The first insight is the pinned net-worth split, fact `f2`.
Map<String, Object?> _good() => {
  'summary': 'A quiet month overall.',
  'lines': [
    {'factId': 'f2', 'text': 'Your net worth moved by {netWorthChange}.'},
  ],
};

/// A client that waits for [gate] before answering.
final class _GatedClient implements AiClient {
  final Completer<void> gate = Completer<void>();
  int calls = 0;

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    calls++;
    await gate.future;
    return _good();
  }

  @override
  Future<List<String>> listModels() async => const [];
}

void main() {
  late ReportsHarness h;
  setUp(() async => h = await ReportsHarness.create());
  tearDown(() => h.dispose());

  Future<void> show(
    WidgetTester tester, {
    required AiClient? client,
    Size size = phoneSize,
    bool model = true,
  }) async {
    if (model) await h.base.services.settings.setAiModel('gemini-test');
    final Override clientOverride = aiClientProvider.overrideWith(
      (ref) async => client,
    );
    await h.pump(
      tester,
      Scaffold(
        body: ReviewTab(period: ReportPeriod.month(YearMonth(2026, 11))),
      ),
      size: size,
      overrides: [clientOverride],
    );
  }

  Future<void> sendReview(WidgetTester tester) async {
    await tapIt(tester, find.byType(FilledButton));
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
  }

  for (final (name, size) in [('phone', phoneSize), ('tablet', tabletSize)]) {
    group(name, () {
      testWidgets('AI off: no button, the off text, insights still shown', (
        tester,
      ) async {
        final fake = FakeAiClient();
        await show(tester, client: null, size: size);
        expect(find.text(_offText), findsOneWidget);
        expect(find.byType(FilledButton), findsNothing);
        expect(find.text(_write), findsNothing);
        expect(find.textContaining('Net worth'), findsOneWidget);
        expect(fake.calls, isEmpty);
      });

      testWidgets('layout: AI section beside on a tablet, below on a phone', (
        tester,
      ) async {
        await show(tester, client: null, size: size);
        final header = tester.getTopLeft(find.text('Review of 2026-10'));
        final ai = tester.getTopLeft(find.text(_offText));
        if (size.width >= 900) {
          expect(ai.dx, greaterThan(header.dx + 300));
        } else {
          expect(ai.dx, header.dx);
          expect(ai.dy, greaterThan(header.dy));
        }
      });

      testWidgets('Cancel in the preview makes zero calls', (tester) async {
        final fake = FakeAiClient(jsonResults: [_good()]);
        await show(tester, client: fake, size: size);
        await tapIt(tester, find.text(_write));
        expect(find.text('This will be sent to Gemini'), findsOneWidget);
        expect(find.text(_noticeText), findsOneWidget);
        expect(find.text('Payload'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(fake.calls, isEmpty);
        expect(find.text(_write), findsOneWidget);
        expect(find.text("Gemini's review"), findsNothing);
      });

      testWidgets('Send with a valid answer shows the review and caption', (
        tester,
      ) async {
        final fake = FakeAiClient(jsonResults: [_good()]);
        await show(tester, client: fake, size: size);
        await sendReview(tester);
        expect(fake.calls, hasLength(1));
        expect(find.text("Gemini's review"), findsOneWidget);
        expect(find.text('A quiet month overall.'), findsOneWidget);
        expect(find.textContaining('Your net worth moved by'), findsOneWidget);
        expect(
          find.textContaining(
            'Written by Gemini (gemini-test) on 2026-11-17 09:00 UTC. '
            'The figures are calculated by the app.',
          ),
          findsOneWidget,
        );
        expect(find.text('Write again'), findsOneWidget);
        expect(find.text(_write), findsNothing);
        expect(
          find.text('Your data changed after this review was written.'),
          findsNothing,
        );
      });

      testWidgets('a malformed answer shows a snack bar and stores nothing', (
        tester,
      ) async {
        final fake = FakeAiClient(
          jsonResults: [
            {'summary': 1, 'lines': <Object?>[]},
          ],
        );
        await show(tester, client: fake, size: size);
        await sendReview(tester);
        expect(
          find.text("Gemini's answer could not be used. Nothing was saved."),
          findsOneWidget,
        );
        expect(find.text("Gemini's review"), findsNothing);
        expect(find.text(_write), findsOneWidget);
      });

      testWidgets('offline keeps an earlier stored review', (tester) async {
        final fake = FakeAiClient(
          jsonResults: [_good(), const AiException(AiErrorCode.offline)],
        );
        await show(tester, client: fake, size: size);
        await sendReview(tester);
        await tapIt(tester, find.text('Write again'));
        await tester.tap(find.text('Send'));
        await tester.pumpAndSettle();
        expect(find.text('You are offline. Nothing was sent.'), findsOneWidget);
        expect(find.text("Gemini's review"), findsOneWidget);
        expect(find.text('A quiet month overall.'), findsOneWidget);
      });

      testWidgets('no model chosen shows the Settings hint, no call', (
        tester,
      ) async {
        final fake = FakeAiClient(jsonResults: [_good()]);
        await show(tester, client: fake, size: size, model: false);
        await sendReview(tester);
        expect(find.text('Choose a Gemini model in Settings.'), findsOneWidget);
        expect(fake.calls, isEmpty);
      });

      testWidgets('after a figure changes the review is marked as old', (
        tester,
      ) async {
        final fake = FakeAiClient(jsonResults: [_good()]);
        await show(tester, client: fake, size: size);
        await sendReview(tester);
        const changed = 'Your data changed after this review was written.';
        expect(find.text(changed), findsNothing);

        final bank = await h.base.services.personal.createAccount(
          name: 'Synthetic bank',
          type: AccountType.bank,
          openingDate: LocalDate(2026, 9, 1),
        );
        await h.entry(
          bank.id,
          kind: TransactionKind.income,
          paise: 250000,
          date: LocalDate(2026, 10, 12),
        );
        tester
            .element(find.byType(AiReviewSection))
            .let(ProviderScope.containerOf)
            .invalidate(reportServicesProvider);
        await tester.pumpAndSettle();
        expect(find.text("Gemini's review"), findsOneWidget);
        expect(find.text(changed), findsOneWidget);
      });
    });
  }

  testWidgets('while sending the button is disabled and a spinner shows', (
    tester,
  ) async {
    final client = _GatedClient();
    await show(tester, client: client);
    final button = find.ancestor(
      of: find.text(_write),
      matching: find.byType(FilledButton),
    );
    await tapIt(tester, button);
    await tester.tap(find.text('Send'));
    await tester.pump(const Duration(seconds: 1));
    expect(client.calls, 1);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(button, warnIfMissed: false);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('This will be sent to Gemini'), findsNothing);
    expect(client.calls, 1);
    client.gate.complete();
    await tester.pumpAndSettle();
    expect(client.calls, 1);
    expect(find.text("Gemini's review"), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
