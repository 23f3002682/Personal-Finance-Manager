import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/security/secret_store.dart';
import 'package:expense_manager/features/ai/domain/ai_client.dart';
import 'package:expense_manager/features/ai/domain/ai_prompts.dart';
import 'package:expense_manager/features/imports/domain/ai_row_tagging.dart';
import 'package:expense_manager/features/imports/domain/extracted_document.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:expense_manager/features/imports/services/import_service.dart';
import 'package:expense_manager/features/imports/services/statement_ai_extractor.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_ai_client.dart';
import '../../helpers/synthetic_row_tagging.dart';
import 'import_repository_test_helpers.dart';

// TASK-078 service order of operations. All statement content is invented;
// the PDF text layer is injected (the intake path is the real one).

const _model = 'gemini-test-model';

Uint8List _bytes(String tag) =>
    Uint8List.fromList(utf8.encode('%PDF-1.4\n$tag'));

/// Records the exact payload and prompt it receives, then answers [answer].
final class _CapturingAiClient implements AiClient {
  _CapturingAiClient(this.answer);
  final Map<String, Object?> answer;
  final payloads = <AiPayload>[];
  final prompts = <AiPrompt>[];

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    prompts.add(prompt);
    payloads.add(payload);
    return answer;
  }

  @override
  Future<List<String>> listModels() async => const [];
}

/// Completes only when [release] is called.
final class _GatedAiClient implements AiClient {
  _GatedAiClient(this.answer);
  final Map<String, Object?> answer;
  final release = Completer<void>();
  final started = Completer<void>();

  @override
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  }) async {
    started.complete();
    await release.future;
    return answer;
  }

  @override
  Future<List<String>> listModels() async => const [];
}

void main() {
  late ImportRepoHarness h;
  late ImportService service;
  late ExtractedDocument doc;
  late RowTaggingFixture fixture;
  late Account bank;

  setUp(() async {
    h = await ImportRepoHarness.create();
    fixture = bankFixture();
    doc = fixture.doc;
    service = ImportService(
      h.db,
      clock: h.clock,
      ids: h.ids,
      secrets: InMemorySecretStore(),
      pdfExtract: (
        bytes, {
        required sourceName,
        passwordPrompt,
        required maxPasswordAttempts,
      }) async => doc,
    );
    bank = await h.createBankAccount(
      name: 'Main Bank',
      openingBalance: const Money(2500000),
      openingDate: LocalDate(2026, 4, 1),
    );
  });

  tearDown(() async {
    await h.db.close();
  });

  Future<void> intake([String tag = 'one']) async {
    final result = await service.intake(
      accountId: bank.id,
      bytes: _bytes(tag),
      sourceName: '$tag.pdf',
    );
    expect(result, isA<IntakeNeedsLayout>());
  }

  RowsRequest request() => service.buildAiRowsRequest(accountId: bank.id)!;

  Future<AiRowsOutcome> stage(
    AiClient client,
    RowsRequest request, {
    StatementType type = StatementType.bank,
    DateOrder order = DateOrder.dayFirst,
  }) => service.stageWithAiRows(
    accountId: bank.id,
    client: client,
    request: request,
    model: _model,
    statementType: type,
    dateOrder: order,
  );

  Future<Map<String, Object?>> rawEvidence(String batchId) async {
    final row = await (h.db.select(
      h.db.importBatches,
    )..where((t) => t.id.equals(batchId))).getSingle();
    return jsonDecode(row.evidenceJson) as Map<String, Object?>;
  }

  Future<void> expectNothingStaged() async {
    expect(await h.db.select(h.db.importBatches).get(), isEmpty);
    expect(await h.db.select(h.db.bankProfiles).get(), isEmpty);
  }

  final pick = throwsA(
    isA<StateError>().having(
      (e) => e.message,
      'message',
      'Pick the file again.',
    ),
  );

  group('buildAiRowsRequest', () {
    test('masks the whole document with the tier-2 prompt', () async {
      await intake();
      final r = request();
      expect(r.prompt, AiPrompt.statementRowsV1);
      expect(
        r.sent.lines,
        hasLength(doc.pages.fold<int>(0, (n, p) => n + p.lines.length)),
      );
    });

    test('no in-memory PDF or another account: Pick the file again', () async {
      expect(() => service.buildAiRowsRequest(accountId: bank.id), pick);
      await intake();
      final other = await h.createBankAccount(name: 'Other');
      expect(() => service.buildAiRowsRequest(accountId: other.id), pick);
    });

    test('41 pages: null (nothing can be sent)', () async {
      doc = textDocument([
        for (var p = 0; p < 41; p++) ['02/04/2026 SHOP 100.00'],
      ]);
      await intake();
      expect(service.buildAiRowsRequest(accountId: bank.id), isNull);
    });
  });

  group('stageWithAiRows', () {
    test(
      'accepted answer: one batch, no profile, evidence round-trips',
      () async {
        await intake();
        final r = request();
        final client = _CapturingAiClient(fixture.correctAnswer());

        final outcome = await stage(client, r);

        expect(outcome.rejection, isNull);
        final batchId = outcome.batchId!;
        final batches = await h.db.select(h.db.importBatches).get();
        expect(batches, hasLength(1));
        expect(batches.single.parserId, aiRowsParserId);
        expect(batches.single.parserId, 'pdf-ai-rows/v1');
        expect(batches.single.profileId, isNull);
        expect(await h.db.select(h.db.bankProfiles).get(), isEmpty);

        final expected = validateRowTagging(
          fixture.correctAnswer(),
          doc: doc,
          sent: r.sent,
          statementType: StatementType.bank,
          dateOrder: DateOrder.dayFirst,
        ) as RowsAccepted;
        final draft = await service.draft(batchId);
        expect(draft.profileId, isNull);
        expect(draft.evidence.parserId, aiRowsParserId);
        expect(draft.evidence.rows, hasLength(expected.statement.rows.length));
        for (var i = 0; i < expected.statement.rows.length; i++) {
          final got = draft.evidence.rows[i];
          final want = expected.statement.rows[i];
          expect(got.date, want.date);
          expect(got.amount, want.amount);
          expect(got.direction, want.direction);
          expect(got.narration, want.narration);
          expect(got.runningBalance, want.runningBalance);
        }

        expect(draft.ai!.toJson(), {
          'route': 'rows',
          'promptVersion': 'rows-v1',
          'model': _model,
          'payloadSha256': r.payload.sha256Hex,
        });
        final ai = (await rawEvidence(batchId))['ai']! as Map<String, Object?>;
        expect(ai, hasLength(4));
        final aiText = jsonEncode(ai);
        expect(aiText, isNot(contains(r.payload.body.substring(0, 30))));
        expect(aiText, isNot(contains('GROCERY')));
        expect(aiText, isNot(contains('02/04/2026')));
      },
    );

    test('the client receives exactly the previewed request, once', () async {
      await intake();
      final r = request();
      final client = _CapturingAiClient(fixture.correctAnswer());
      await stage(client, r);
      expect(client.payloads, hasLength(1));
      expect(client.payloads.single, same(r.payload));
      expect(client.prompts.single, same(AiPrompt.statementRowsV1));
    });

    test('rejected answer: nothing staged, state kept for a retry', () async {
      await intake();
      final r = request();

      final outcome = await stage(_CapturingAiClient(<String, Object?>{}), r);

      expect(outcome.batchId, isNull);
      expect(outcome.rejection, RowsRejection.schema);
      await expectNothingStaged();
      // _current is unchanged: the same file can still be tagged.
      final retry = await stage(_CapturingAiClient(fixture.correctAnswer()), r);
      expect(retry.batchId, isNotNull);
    });

    test('AiException passes through; nothing staged', () async {
      await intake();
      final r = request();
      final client = FakeAiClient(
        jsonResults: [const AiException(AiErrorCode.quota)],
      );
      await expectLater(
        stage(client, r),
        throwsA(
          isA<AiException>().having((e) => e.code, 'code', AiErrorCode.quota),
        ),
      );
      await expectNothingStaged();
      final retry = await stage(_CapturingAiClient(fixture.correctAnswer()), r);
      expect(retry.batchId, isNotNull);
    });

    test('a new intake during the call: StateError, nothing staged', () async {
      await intake('first');
      final r = request();
      final client = _GatedAiClient(fixture.correctAnswer());
      final expectation = expectLater(stage(client, r), pick);
      await client.started.future;
      await intake('second');
      client.release.complete();
      await expectation;
      await expectNothingStaged();
    });

    test(
      'statement type not fitting the account: StateError, no rows',
      () async {
        final card = cardFixture();
        doc = card.doc;
        await intake();
        final r = request();
        await expectLater(
          stage(
            _CapturingAiClient(card.correctAnswer()),
            r,
            type: StatementType.creditCard,
          ),
          throwsA(isA<StateError>()),
        );
        await expectNothingStaged();
        expect(await h.db.select(h.db.importRows).get(), isEmpty);
      },
    );

    test(
      'CDA-6: mismatched statementType fails before calling AI (0 calls)',
      () async {
        final card = cardFixture();
        doc = card.doc;
        await intake();
        final r = request();
        final client = _CapturingAiClient(card.correctAnswer());
        await expectLater(
          stage(client, r, type: StatementType.creditCard),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'This statement type does not fit the account.',
            ),
          ),
        );
        expect(client.payloads, isEmpty);
        await expectNothingStaged();
      },
    );

    test('CDA-6: archived account fails before calling AI (0 calls)', () async {
      final archived = await h.createBankAccount(
        name: 'Closed Bank',
        archived: true,
      );
      final res = await service.intake(
        accountId: archived.id,
        bytes: _bytes('archived'),
        sourceName: 'archived.pdf',
      );
      expect(res, isA<IntakeNeedsLayout>());
      final r = service.buildAiRowsRequest(accountId: archived.id)!;
      final client = _CapturingAiClient(fixture.correctAnswer());
      await expectLater(
        service.stageWithAiRows(
          accountId: archived.id,
          client: client,
          request: r,
          model: _model,
          statementType: StatementType.bank,
          dateOrder: DateOrder.dayFirst,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Account is archived.',
          ),
        ),
      );
      expect(client.payloads, isEmpty);
      await expectNothingStaged();
    });

    test(
      'restageWithMetadata after a tier-2 stage: StateError, rows kept',
      () async {
        await intake();
        final batchId = (await stage(
          _CapturingAiClient(fixture.correctAnswer()),
          request(),
        )).batchId!;
        final before = (await service.draft(batchId)).evidence.rows.length;
        await expectLater(
          service.restageWithMetadata(batchId, const StatementMetadata()),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Pick the file again to change the statement details.',
            ),
          ),
        );
        expect((await service.draft(batchId)).evidence.rows, hasLength(before));
        expect(await h.db.select(h.db.importBatches).get(), hasLength(1));
      },
    );

    test('a second call: already staged, the client is not called', () async {
      await intake();
      final r = request();
      await stage(_CapturingAiClient(fixture.correctAnswer()), r);
      final second = _CapturingAiClient(fixture.correctAnswer());
      await expectLater(
        stage(second, r),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'This statement is already staged.',
          ),
        ),
      );
      expect(second.payloads, isEmpty);
      expect(await h.db.select(h.db.importBatches).get(), hasLength(1));
    });

    test('another account: Pick the file again, client not called', () async {
      await intake();
      final r = request();
      final other = await h.createBankAccount(name: 'Other');
      final client = _CapturingAiClient(fixture.correctAnswer());
      await expectLater(
        service.stageWithAiRows(
          accountId: other.id,
          client: client,
          request: r,
          model: _model,
          statementType: StatementType.bank,
          dateOrder: DateOrder.dayFirst,
        ),
        pick,
      );
      expect(client.payloads, isEmpty);
    });
  });
}
