import 'package:expense_manager/app/ai_preview_dialog.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/masking_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  AiPayload samplePayload() => AiPayload.text(
    MaskingService.structure('Date Narration Amount\n01-Apr-2025 Xxxx 999.99'),
  );

  Future<bool?> openAndAct(
    WidgetTester tester, {
    required Size size,
    required String systemInstruction,
    required AiPayload payload,
    required String notice,
    Future<void> Function()? act,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () async {
                  result = await showAiPreviewDialog(
                    context,
                    systemInstruction: systemInstruction,
                    payload: payload,
                    notice: notice,
                  );
                },
                child: const Text('Open preview'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open preview'));
    await tester.pumpAndSettle();

    expect(find.text('This will be sent to Gemini'), findsOneWidget);
    expect(find.text(notice), findsOneWidget);
    expect(find.text('${payload.body.length} characters'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && w.data == systemInstruction,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && w.data == payload.body,
      ),
      findsOneWidget,
    );

    if (act != null) {
      await act();
      await tester.pumpAndSettle();
    }
    return result;
  }

  for (final entry in <String, Size>{
    'tablet': const Size(1280, 800),
    'phone': const Size(390, 844),
  }.entries) {
    testWidgets('shows exact payload and returns true on Send (${entry.key})', (
      tester,
    ) async {
      final payload = samplePayload();
      final result = await openAndAct(
        tester,
        size: entry.value,
        systemInstruction: 'Infer column positions only.',
        payload: payload,
        notice: 'Only masked structure is sent.',
        act: () => tester.tap(find.text('Send')),
      );
      expect(result, isTrue);
    });

    testWidgets(
      'returns false on Cancel and on barrier dismiss (${entry.key})',
      (tester) async {
        final payload = samplePayload();
        final cancelResult = await openAndAct(
          tester,
          size: entry.value,
          systemInstruction: 'Infer column positions only.',
          payload: payload,
          notice: 'Only masked structure is sent.',
          act: () => tester.tap(find.text('Cancel')),
        );
        expect(cancelResult, isFalse);

        final dismissResult = await openAndAct(
          tester,
          size: entry.value,
          systemInstruction: 'Infer column positions only.',
          payload: payload,
          notice: 'Only masked structure is sent.',
          act: () => tester.tapAt(const Offset(5, 5)),
        );
        expect(dismissResult, isFalse);
      },
    );
  }

  testWidgets('long multi-line payload scrolls on phone without overflow', (
    tester,
  ) async {
    final longMasked = MaskingService.structure(
      List.generate(60, (i) => 'Date 01-Apr-2025 Amount 9,999.99').join('\n'),
    );
    final payload = AiPayload.text(longMasked);
    final result = await openAndAct(
      tester,
      size: const Size(390, 844),
      systemInstruction: 'Infer column positions only.',
      payload: payload,
      notice: 'Only masked structure is sent.',
      act: () => tester.tap(find.text('Send')),
    );
    expect(result, isTrue);
  });
}
