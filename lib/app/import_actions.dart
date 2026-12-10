import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/imports/data/pdf_text_extractor.dart'
    show PdfPasswordPrompt;
import '../features/imports/domain/ai_extraction.dart';
import '../features/imports/domain/bank_profile.dart';
import '../features/imports/domain/import_draft.dart';
import '../features/imports/domain/statement_models.dart';
import '../features/imports/parsing/statement_values.dart' show DateOrder;
import '../features/imports/services/import_service.dart';
import '../features/imports/services/statement_ai_extractor.dart';
import 'ai_services.dart';
import 'app_services.dart';
import 'device_files.dart';

final importActionsProvider = Provider<ImportActions>(ImportActions.new);

/// Provider-bound orchestrator so widgets never call [ImportService] directly.
final class ImportActions {
  ImportActions(this._ref);

  final Ref _ref;

  Future<PickedDocument?> pickStatement() async {
    final services = await _ref.read(servicesProvider.future);
    return services.platformFiles.pickStatement();
  }

  Future<IntakeResult> intake({
    required String accountId,
    required Uint8List bytes,
    required String sourceName,
    PdfPasswordPrompt? passwordPrompt,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    final result = await imports.intake(
      accountId: accountId,
      bytes: bytes,
      sourceName: sourceName,
      passwordPrompt: passwordPrompt,
    );
    if (result is IntakeStaged) {
      _ref.invalidate(importBatchesProvider(accountId));
    }
    return result;
  }

  Future<List<LayoutColumn>> proposeColumnsFor(
    int headerLineIndex, {
    int pageNumber = 1,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    return imports.proposeColumnsFor(headerLineIndex, pageNumber: pageNumber);
  }

  Future<List<List<String>>> previewCellsFor({
    required int headerLineIndex,
    required List<LayoutColumn> columns,
    int pageNumber = 1,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    return imports.previewCellsFor(
      headerLineIndex: headerLineIndex,
      columns: columns,
      pageNumber: pageNumber,
    );
  }

  /// Builds the masked layout request for the in-memory PDF (for the preview).
  Future<LayoutRequest> buildAiLayoutRequest(
    String accountId, {
    int? pageNumber,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    return imports.buildAiLayoutRequest(
      accountId: accountId,
      pageNumber: pageNumber,
    );
  }

  /// Sends [request] to Gemini and validates the proposed layout locally.
  Future<LayoutProposal> inferAiLayout(
    String accountId,
    LayoutRequest request,
  ) async {
    final client = await _ref.read(aiClientProvider.future);
    if (client == null) throw StateError('AI is off.');
    final services = await _ref.read(servicesProvider.future);
    final model = await services.settings.aiModel();
    if (model == null || model.trim().isEmpty) {
      throw StateError('Choose a Gemini model in Settings.');
    }
    final imports = await _ref.read(importServiceProvider.future);
    try {
      return await imports.inferAiLayout(
        accountId: accountId,
        client: client,
        request: request,
        model: model,
      );
    } finally {
      // The call may have been counted even when it then fails validation.
      _ref.invalidate(aiCallsThisMonthProvider);
    }
  }

  /// Builds the masked tier-2 request for the whole in-memory PDF (for the
  /// preview); null when the document is too large to send whole.
  Future<RowsRequest?> buildAiRowsRequest(String accountId) async {
    final imports = await _ref.read(importServiceProvider.future);
    return imports.buildAiRowsRequest(accountId: accountId);
  }

  /// Sends [request] to Gemini, validates the answer locally and stages an
  /// accepted statement as a batch.
  Future<AiRowsOutcome> stageWithAiRows(
    String accountId,
    RowsRequest request, {
    required StatementType statementType,
    required DateOrder dateOrder,
  }) async {
    final client = await _ref.read(aiClientProvider.future);
    if (client == null) throw StateError('AI is off.');
    final services = await _ref.read(servicesProvider.future);
    final model = await services.settings.aiModel();
    if (model == null || model.trim().isEmpty) {
      throw StateError('Choose a Gemini model in Settings.');
    }
    final imports = await _ref.read(importServiceProvider.future);
    try {
      final outcome = await imports.stageWithAiRows(
        accountId: accountId,
        client: client,
        request: request,
        model: model,
        statementType: statementType,
        dateOrder: dateOrder,
      );
      if (outcome.batchId != null) {
        _ref.invalidate(importBatchesProvider(accountId));
      }
      return outcome;
    } finally {
      // The call may have been counted even when it then fails validation.
      _ref.invalidate(aiCallsThisMonthProvider);
    }
  }

  Future<String> stageWithLayout({
    required String accountId,
    required PdfLayout layout,
    required int headerLineIndex,
    int headerPageNumber = 1,
    String? useProfileId,
    String? saveAsProfileName,
    String institution = '',
    ProfileOrigin origin = ProfileOrigin.manual,
    bool rememberPassword = false,
    StatementMetadata explicit = const StatementMetadata(),
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    final batchId = await imports.stageWithLayout(
      accountId: accountId,
      layout: layout,
      headerLineIndex: headerLineIndex,
      headerPageNumber: headerPageNumber,
      useProfileId: useProfileId,
      saveAsProfileName: saveAsProfileName,
      institution: institution,
      origin: origin,
      rememberPassword: rememberPassword,
      explicit: explicit,
    );
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(bankProfilesProvider);
    if (rememberPassword) _ref.invalidate(rememberedPasswordProvider);
    return batchId;
  }

  Future<String> stageWithProfile({
    required String accountId,
    required String profileId,
    bool rememberPassword = false,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    final batchId = await imports.stageWithProfile(
      accountId: accountId,
      profileId: profileId,
      rememberPassword: rememberPassword,
    );
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(bankProfilesProvider);
    if (rememberPassword) _ref.invalidate(rememberedPasswordProvider);
    return batchId;
  }

  /// Discards [batchId] and returns an [IntakeNeedsLayout] for the same PDF.
  Future<IntakeNeedsLayout> useDifferentLayout(
    String batchId, {
    required String accountId,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    final result = await imports.useDifferentLayout(batchId);
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(importDraftProvider(batchId));
    _ref.invalidate(importSuggestionsProvider(batchId));
    _ref.invalidate(importEvaluationProvider);
    return result;
  }

  Future<void> rememberCurrentPassword(String profileId) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.rememberCurrentPassword(profileId);
    _ref.invalidate(bankProfilesProvider);
    _ref.invalidate(rememberedPasswordProvider);
  }

  Future<void> forgetPassword(String profileId) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.forgetPassword(profileId);
    _ref.invalidate(bankProfilesProvider);
    _ref.invalidate(rememberedPasswordProvider);
  }

  Future<bool> hasRememberedPassword(String profileId) async {
    final imports = await _ref.read(importServiceProvider.future);
    return imports.hasRememberedPassword(profileId);
  }

  Future<void> cancelIntake() async {
    final imports = await _ref.read(importServiceProvider.future);
    imports.cancelIntake();
  }

  Future<void> archiveProfile(String profileId) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.archiveProfile(profileId);
    _ref.invalidate(bankProfilesProvider);
    _ref.invalidate(rememberedPasswordProvider);
  }

  Future<String> stageWithMapping({
    required String accountId,
    required CsvMapping mapping,
    required StatementType statementType,
    String? profileId,
    String? saveAsProfileName,
    String institution = '',
    StatementMetadata explicit = const StatementMetadata(),
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    final batchId = await imports.stageWithMapping(
      accountId: accountId,
      mapping: mapping,
      statementType: statementType,
      profileId: profileId,
      saveAsProfileName: saveAsProfileName,
      institution: institution,
      explicit: explicit,
    );
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(bankProfilesProvider);
    return batchId;
  }

  Future<void> restageWithMetadata(
    String batchId,
    StatementMetadata explicit,
  ) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.restageWithMetadata(batchId, explicit);
    _ref.invalidate(importDraftProvider(batchId));
    _ref.invalidate(importSuggestionsProvider(batchId));
    _ref.invalidate(importEvaluationProvider);
  }

  Future<void> setDecision(
    String batchId,
    int ordinal,
    RowDecision decision,
  ) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.setDecision(batchId, ordinal, decision);
    _ref.invalidate(importDraftProvider(batchId));
    _ref.invalidate(importSuggestionsProvider(batchId));
    _ref.invalidate(importEvaluationProvider);
  }

  Future<void> commit(
    String batchId, {
    required String accountId,
    bool setOpeningFromStatement = false,
    bool acceptIncomplete = false,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.commit(
      batchId,
      setOpeningFromStatement: setOpeningFromStatement,
      acceptIncomplete: acceptIncomplete,
    );
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(importCoverageProvider);
    _ref.invalidate(snapshotProvider);
    _ref.invalidate(importDraftProvider(batchId));
    _ref.invalidate(importEvaluationProvider);
  }

  Future<void> discard(String batchId, {required String accountId}) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.discard(batchId);
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(importDraftProvider(batchId));
    _ref.invalidate(importSuggestionsProvider(batchId));
    _ref.invalidate(importEvaluationProvider);
  }

  Future<void> undo(
    String batchId, {
    required String accountId,
    bool confirmLoss = false,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.undo(batchId, confirmLoss: confirmLoss);
    _ref.invalidate(importBatchesProvider(accountId));
    _ref.invalidate(importCoverageProvider);
    _ref.invalidate(snapshotProvider);
  }

  Future<void> deletePermanently(
    String batchId, {
    required String accountId,
  }) async {
    final imports = await _ref.read(importServiceProvider.future);
    await imports.deletePermanently(batchId);
    _ref.invalidate(importBatchesProvider(accountId));
  }
}
