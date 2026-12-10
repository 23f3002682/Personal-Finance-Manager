part of 'import_service.dart';

/// Outcome of one tier-2 round: exactly one of the two is non-null.
typedef AiRowsOutcome = ({String? batchId, RowsRejection? rejection});

extension _ImportServiceAi on ImportService {
  LayoutRequest _buildAiLayoutRequest({
    required String accountId,
    int? pageNumber,
  }) {
    final current = _current;
    final doc = current?.pdfDoc;
    if (current == null || doc == null || current.accountId != accountId) {
      throw StateError('Pick the file again.');
    }
    if (pageNumber != null) _requirePage(doc, pageNumber);
    return layoutRequestFor(doc, pageNumber: pageNumber);
  }

  Future<LayoutProposal> _inferAiLayout({
    required String accountId,
    required AiClient client,
    required LayoutRequest request,
    required String model,
  }) async {
    final current = _current;
    final doc = current?.pdfDoc;
    if (current == null || doc == null || current.accountId != accountId) {
      throw StateError('Pick the file again.');
    }
    // Evidence is replaced only on acceptance; a rejection or an exception
    // keeps whatever an earlier accepted proposal left. Only a new intake
    // clears it.
    final proposal = await StatementAiExtractor(client)
        .inferLayout(doc, request);
    // A new intake during the call replaced _current; leave it untouched.
    if (proposal is LayoutAccepted && identical(_current, current)) {
      _current = current.withAiEvidence(
        AiEvidence(
          route: 'layout',
          promptVersion: request.prompt.version,
          model: model,
          payloadSha256: request.payload.sha256Hex,
        ),
      );
    }
    return proposal;
  }

  RowsRequest? _buildAiRowsRequest({required String accountId}) {
    final current = _current;
    final doc = current?.pdfDoc;
    if (current == null || doc == null || current.accountId != accountId) {
      throw StateError('Pick the file again.');
    }
    return rowsRequestFor(doc);
  }

  Future<AiRowsOutcome> _stageWithAiRows({
    required String accountId,
    required AiClient client,
    required RowsRequest request,
    required String model,
    required StatementType statementType,
    required DateOrder dateOrder,
  }) async {
    final current = _current;
    final doc = current?.pdfDoc;
    if (current == null || doc == null || current.accountId != accountId) {
      throw StateError('Pick the file again.');
    }
    if (current.batchId != null) {
      throw StateError('This statement is already staged.');
    }
    await _imports.requireAccountFitsStatementType(
      accountId: accountId,
      statementType: statementType,
    );
    // A new intake or a cancel during the account check replaced _current.
    if (!identical(_current, current)) {
      throw StateError('Pick the file again.');
    }
    final proposal = await StatementAiExtractor(
      client,
    ).tagRows(doc, request, statementType: statementType, dateOrder: dateOrder);
    // A new intake or a cancel during the call replaced _current.
    if (!identical(_current, current)) {
      throw StateError('Pick the file again.');
    }
    final RowsAccepted accepted;
    switch (proposal) {
      case RowsRejected(:final reason):
        return (batchId: null, rejection: reason);
      case RowsAccepted():
        accepted = proposal;
    }
    final evidence = AiEvidence(
      route: 'rows',
      promptVersion: request.prompt.version,
      model: model,
      payloadSha256: request.payload.sha256Hex,
    );
    final batchId = await db.transaction(() async {
      final id = await _imports.stage(
        accountId: accountId,
        fileHash: current.fileHash,
        sourceName: current.sourceName,
        statementType: statementType,
        profileId: null,
        statement: accepted.statement,
        ai: evidence,
      );
      await suggestForBatch(_imports, db, id, rules: _rules);
      return id;
    });
    _current = current.withStagedAiRows(
      batchId: batchId,
      statementType: statementType,
      aiEvidence: evidence,
    );
    return (batchId: batchId, rejection: null);
  }
}

final class _InMemoryImport {
  const _InMemoryImport({
    required this.accountId,
    required this.bytes,
    required this.sourceName,
    required this.fileHash,
    required this.sourceFormat,
    this.batchId,
    this.mapping,
    this.statementType,
    this.pdfDoc,
    this.pdfLayout,
    this.pdfTableStart,
    this.workingPassword,
    this.passwordWasNeeded = false,
    this.rememberedPasswordFailed = false,
    this.stagedFromProfile,
    this.aiEvidence,
  });

  final String accountId;
  final Uint8List bytes;
  final String sourceName;
  final String fileHash;
  final SourceFormat sourceFormat;
  final String? batchId;
  final CsvMapping? mapping;
  final StatementType? statementType;
  final ExtractedDocument? pdfDoc;
  final PdfLayout? pdfLayout;

  /// Where the staged PDF's table starts; null parses the whole document.
  final TableStart? pdfTableStart;
  final String? workingPassword;
  final bool passwordWasNeeded;
  final bool rememberedPasswordFailed;
  final BankProfile? stagedFromProfile;

  /// Set only after an accepted AI layout proposal for [pdfDoc].
  final AiEvidence? aiEvidence;

  _InMemoryImport withStaged({
    required String batchId,
    required CsvMapping mapping,
    required StatementType statementType,
  }) => _InMemoryImport(
    accountId: accountId,
    bytes: bytes,
    sourceName: sourceName,
    fileHash: fileHash,
    sourceFormat: sourceFormat,
    batchId: batchId,
    mapping: mapping,
    statementType: statementType,
  );

  _InMemoryImport withStagedPdf({
    required String batchId,
    required PdfLayout pdfLayout,
    required TableStart? pdfTableStart,
    BankProfile? stagedFromProfile,
  }) => _InMemoryImport(
    accountId: accountId,
    bytes: bytes,
    sourceName: sourceName,
    fileHash: fileHash,
    sourceFormat: sourceFormat,
    batchId: batchId,
    pdfDoc: pdfDoc,
    pdfLayout: pdfLayout,
    pdfTableStart: pdfTableStart,
    statementType: pdfLayout.statementType,
    workingPassword: workingPassword,
    passwordWasNeeded: passwordWasNeeded,
    rememberedPasswordFailed: rememberedPasswordFailed,
    stagedFromProfile: stagedFromProfile,
    aiEvidence: aiEvidence,
  );

  _InMemoryImport withStagedAiRows({
    required String batchId,
    required StatementType statementType,
    required AiEvidence aiEvidence,
  }) => _InMemoryImport(
    accountId: accountId,
    bytes: bytes,
    sourceName: sourceName,
    fileHash: fileHash,
    sourceFormat: sourceFormat,
    batchId: batchId,
    statementType: statementType,
    pdfDoc: pdfDoc,
    workingPassword: workingPassword,
    passwordWasNeeded: passwordWasNeeded,
    rememberedPasswordFailed: rememberedPasswordFailed,
    aiEvidence: aiEvidence,
  );

  _InMemoryImport withoutStagedPdf() => _InMemoryImport(
    accountId: accountId,
    bytes: bytes,
    sourceName: sourceName,
    fileHash: fileHash,
    sourceFormat: sourceFormat,
    pdfDoc: pdfDoc,
    workingPassword: workingPassword,
    passwordWasNeeded: passwordWasNeeded,
    rememberedPasswordFailed: rememberedPasswordFailed,
  );

  _InMemoryImport withAiEvidence(AiEvidence? evidence) => _InMemoryImport(
    accountId: accountId,
    bytes: bytes,
    sourceName: sourceName,
    fileHash: fileHash,
    sourceFormat: sourceFormat,
    batchId: batchId,
    mapping: mapping,
    statementType: statementType,
    pdfDoc: pdfDoc,
    pdfLayout: pdfLayout,
    pdfTableStart: pdfTableStart,
    workingPassword: workingPassword,
    passwordWasNeeded: passwordWasNeeded,
    rememberedPasswordFailed: rememberedPasswordFailed,
    stagedFromProfile: stagedFromProfile,
    aiEvidence: evidence,
  );
}
