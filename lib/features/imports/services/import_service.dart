import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';
import '../../../core/security/secret_store.dart';
import '../../ai/domain/ai_client.dart';
import '../../rules/data/rule_repository.dart';
import '../data/bank_profile_repository.dart';
import '../data/import_repository.dart';
import '../data/import_suggestions.dart';
import '../data/pdf_text_extractor.dart';
import '../data/sheet_readers.dart';
import '../data/source_sniffer.dart';
import '../domain/ai_extraction.dart';
import '../domain/ai_row_tagging.dart';
import '../domain/bank_profile.dart';
import '../domain/extracted_document.dart';
import '../domain/import_draft.dart';
import '../domain/import_gate.dart';
import '../domain/statement_models.dart';
import '../parsing/column_proposal.dart';
import '../parsing/layout_table_parser.dart';
import '../parsing/mapped_sheet_parser.dart';
import '../parsing/sheet_table.dart';
import '../parsing/statement_values.dart' show DateOrder;
import '../parsing/table_start.dart';
import 'coverage.dart';
import 'intake_result.dart';
import 'statement_ai_extractor.dart';

export 'intake_result.dart';

part 'import_service_pdf.dart';
part 'import_service_pdf_pages.dart';
part 'import_service_sheet.dart';
part 'import_service_ai.dart';

/// Adapter callback that extracts positioned text from PDF [bytes].
typedef PdfExtract = Future<ExtractedDocument> Function(
  Uint8List bytes, {
  required String sourceName,
  PdfPasswordPrompt? passwordPrompt,
  required int maxPasswordAttempts,
});

Future<ExtractedDocument> _defaultPdfExtract(
  Uint8List bytes, {
  required String sourceName,
  PdfPasswordPrompt? passwordPrompt,
  required int maxPasswordAttempts,
}) =>
    PdfTextExtractor(maxPasswordAttempts: maxPasswordAttempts)
        .extract(bytes, sourceName: sourceName, passwordPrompt: passwordPrompt);

/// Coordinates statement intake, mapping, staging, review, commit, and undo.
///
/// File bytes and statement passwords are held in memory only for the active
/// session and never written to disk or the database.
final class ImportService {
  /// Creates an [ImportService] backed by [db] with deterministic [clock] and [ids].
  ImportService(
    this.db, {
    required Clock clock,
    required IdGenerator ids,
    required SecretStore secrets,
    PdfExtract? pdfExtract,
  }) : _imports = ImportRepository(db, clock: clock, ids: ids),
       _rules = RuleRepository(db, clock: clock, ids: ids),
       _profiles = BankProfileRepository(db, clock: clock, ids: ids),
       _secrets = secrets,
       _pdfExtract = pdfExtract ?? _defaultPdfExtract;

  final AppDatabase db;
  final ImportRepository _imports;
  final RuleRepository _rules;
  final BankProfileRepository _profiles;
  final SecretStore _secrets;
  final PdfExtract _pdfExtract;

  _InMemoryImport? _current;

  /// Whether raw bytes for [batchId] are currently held in memory for restaging.
  bool hasInMemoryBytesFor(String batchId) => _current?.batchId == batchId;

  /// Drops the in-memory file, document, and password when not yet staged.
  void cancelIntake() {
    if (_current != null && _current!.batchId == null) _current = null;
  }

  /// Sniffs, decodes, and matches [bytes] against saved profiles for [accountId].
  Future<IntakeResult> intake({
    required String accountId,
    required Uint8List bytes,
    required String sourceName,
    PdfPasswordPrompt? passwordPrompt,
  }) async {
    _current = null;
    final fileHash = sha256.convert(bytes).toString();

    final SourceKind kind;
    try {
      kind = sniffSource(bytes);
    } on StatementExtractionException catch (e) {
      return IntakeResult.unsupported(e.message);
    }

    switch (kind) {
      case SourceKind.pdf:
        return _intakePdf(
          accountId: accountId,
          bytes: Uint8List.fromList(bytes),
          sourceName: sourceName,
          fileHash: fileHash,
          passwordPrompt: passwordPrompt,
        );
      case SourceKind.legacyXls:
      case SourceKind.html:
        return const IntakeResult.unsupported(
          'Save the file as XLSX or CSV and try again.',
        );
      case SourceKind.binary:
        return const IntakeResult.unsupported(
          'This file is not a statement. Choose a PDF, XLSX or CSV file.',
        );
      case SourceKind.text:
      case SourceKind.xlsx:
        break;
    }

    return _intakeSheet(
      accountId: accountId,
      kind: kind,
      bytes: bytes,
      sourceName: sourceName,
      fileHash: fileHash,
    );
  }

  /// Proposes PDF columns for the heading at [headerLineIndex] on page
  /// [pageNumber] of the in-memory PDF.
  List<LayoutColumn> proposeColumnsFor(
    int headerLineIndex, {
    int pageNumber = 1,
  }) => _proposeColumnsFor(headerLineIndex, pageNumber: pageNumber);

  /// Previews up to 8 data lines below [headerLineIndex] on page
  /// [pageNumber], split by [columns].
  List<List<String>> previewCellsFor({
    required int headerLineIndex,
    required List<LayoutColumn> columns,
    int pageNumber = 1,
  }) => _previewCellsFor(
    headerLineIndex: headerLineIndex,
    columns: columns,
    pageNumber: pageNumber,
  );

  /// Builds the masked AI layout request for page [pageNumber] of the
  /// in-memory PDF of [accountId]; null asks for the suggested table page.
  LayoutRequest buildAiLayoutRequest({
    required String accountId,
    int? pageNumber,
  }) => _buildAiLayoutRequest(accountId: accountId, pageNumber: pageNumber);

  /// Asks [client] for a layout and validates it against the in-memory PDF.
  /// An accepted proposal replaces the [AiEvidence] remembered for the next
  /// staging; a rejection or an exception keeps it. Only a new intake clears it.
  Future<LayoutProposal> inferAiLayout({
    required String accountId,
    required AiClient client,
    required LayoutRequest request,
    required String model,
  }) => _inferAiLayout(
    accountId: accountId,
    client: client,
    request: request,
    model: model,
  );

  /// Builds the masked tier-2 request for the whole in-memory PDF of
  /// [accountId]; null when the document is too large to send whole.
  RowsRequest? buildAiRowsRequest({required String accountId}) =>
      _buildAiRowsRequest(accountId: accountId);

  /// Sends [request] to [client], validates the answer against the in-memory
  /// PDF, and stages an accepted statement as a new batch (no profile, no
  /// layout).
  Future<AiRowsOutcome> stageWithAiRows({
    required String accountId,
    required AiClient client,
    required RowsRequest request,
    required String model,
    required StatementType statementType,
    required DateOrder dateOrder,
  }) => _stageWithAiRows(
    accountId: accountId,
    client: client,
    request: request,
    model: model,
    statementType: statementType,
    dateOrder: dateOrder,
  );

  /// Stages the in-memory PDF using [profileId]'s saved layout.
  Future<String> stageWithProfile({
    required String accountId,
    required String profileId,
    bool rememberPassword = false,
  }) => _stageWithProfile(
    accountId: accountId,
    profileId: profileId,
    rememberPassword: rememberPassword,
  );

  /// Discards the profile-staged PDF [batchId] and returns an
  /// [IntakeNeedsLayout] for the same in-memory document.
  Future<IntakeNeedsLayout> useDifferentLayout(String batchId) =>
      _useDifferentLayout(batchId);

  /// Lists all non-archived bank profiles ordered by name.
  Future<List<BankProfile>> activeProfiles() => _profiles.listActive();

  /// Removes any remembered password and archives [profileId].
  Future<void> archiveProfile(String profileId) async {
    await forgetPassword(profileId);
    await _profiles.archive(profileId);
  }

  /// Parses and stages the in-memory PDF using [layout]; rows start below the
  /// heading at [headerLineIndex] on page [headerPageNumber].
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
  }) async => _stageWithLayout(
    accountId: accountId,
    layout: layout,
    tableStart: _tableStartFor(
      accountId: accountId,
      pageNumber: headerPageNumber,
      headerLineIndex: headerLineIndex,
    ),
    useProfileId: useProfileId,
    saveAsProfileName: saveAsProfileName,
    institution: institution,
    origin: origin,
    rememberPassword: rememberPassword,
    explicit: explicit,
  );

  /// Saves the in-memory working PDF password for [profileId].
  Future<void> rememberCurrentPassword(String profileId) =>
      _rememberCurrentPassword(profileId);

  /// Removes any remembered PDF password for [profileId].
  Future<void> forgetPassword(String profileId) => _forgetPassword(profileId);

  /// Returns whether a PDF password is remembered for [profileId].
  Future<bool> hasRememberedPassword(String profileId) =>
      _hasRememberedPassword(profileId);

  /// Parses and stages the last intake file using [mapping] and [statementType].
  Future<String> stageWithMapping({
    required String accountId,
    required CsvMapping mapping,
    required StatementType statementType,
    String? profileId,
    String? saveAsProfileName,
    String institution = '',
    StatementMetadata explicit = const StatementMetadata(),
  }) => _stageWithMapping(
    accountId: accountId,
    mapping: mapping,
    statementType: statementType,
    profileId: profileId,
    saveAsProfileName: saveAsProfileName,
    institution: institution,
    explicit: explicit,
  );

  /// Re-parses the in-memory file with [explicit] metadata and restages [batchId].
  Future<void> restageWithMetadata(
    String batchId,
    StatementMetadata explicit,
  ) async {
    final current = _current;
    if (current == null || current.batchId != batchId) {
      throw StateError('Pick the file again to change the statement details.');
    }

    final ParsedStatement parsed;
    if (current.sourceFormat == SourceFormat.pdf) {
      parsed = _parseInMemoryPdf(current, explicit);
    } else {
      if (current.mapping == null || current.statementType == null) {
        throw StateError(
          'Pick the file again to change the statement details.',
        );
      }
      final table = _readTable(current.bytes, current.sourceFormat);
      parsed = parseMappedSheet(
        table,
        current.mapping!,
        statementType: current.statementType!,
        parserId: _parserId(current.sourceFormat),
        explicit: explicit,
      );
    }
    // One transaction: a failing suggestion step keeps the previous rows.
    await db.transaction(() async {
      await _imports.restage(batchId, parsed);
      await suggestForBatch(
        _imports,
        db,
        batchId,
        rules: _rules,
        applyDefaults: true,
      );
    });
  }

  /// Loads the staged or historical draft for [batchId].
  Future<StagedDraft> draft(String batchId) => _imports.draft(batchId);

  /// Loads duplicate, manual-match, pair and rule suggestions without altering
  /// decisions.
  Future<ImportSuggestions> suggestions(String batchId) => suggestForBatch(
    _imports,
    db,
    batchId,
    rules: _rules,
    applyDefaults: false,
  );

  /// Validates and persists a per-row review [decision].
  Future<void> setDecision(String batchId, int ordinal, RowDecision decision) =>
      _imports.setDecision(batchId, ordinal, decision);

  /// Evaluates Gate 1 and Gate 2 against current ledger state for [batchId].
  Future<GateOutcome> evaluate(
    String batchId, {
    bool setOpeningFromStatement = false,
    bool acceptIncomplete = false,
  }) => _imports.evaluate(
    batchId,
    setOpeningFromStatement: setOpeningFromStatement,
    acceptIncomplete: acceptIncomplete,
  );

  /// Atomically commits [batchId] and releases any in-memory bytes for it.
  Future<void> commit(
    String batchId, {
    bool setOpeningFromStatement = false,
    bool acceptIncomplete = false,
  }) async {
    await _imports.commit(
      batchId,
      setOpeningFromStatement: setOpeningFromStatement,
      acceptIncomplete: acceptIncomplete,
    );
    if (_current?.batchId == batchId) _current = null;
  }

  /// Discards a staged [batchId] and releases any in-memory bytes for it.
  Future<void> discard(String batchId) async {
    await _imports.discard(batchId);
    if (_current?.batchId == batchId) _current = null;
  }

  /// Undoes a committed [batchId].
  Future<void> undo(String batchId, {bool confirmLoss = false}) =>
      _imports.undo(batchId, confirmLoss: confirmLoss);

  /// Permanently deletes an undone [batchId].
  Future<void> deletePermanently(String batchId) =>
      _imports.deletePermanently(batchId);

  /// Lists import batches for [accountId], newest first.
  Future<List<ImportBatchSummary>> batches(String accountId) =>
      _imports.batches(accountId);

  /// Statement coverage for the 12 months ending with the month of [today].
  Future<CoverageGrid> coverageGrid({required LocalDate today}) =>
      _imports.coverageGrid(
        firstMonth: today.yearMonth.addMonths(-11).firstDay,
        lastMonth: today.yearMonth.lastDay,
      );
}
