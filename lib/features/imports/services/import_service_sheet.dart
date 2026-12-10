part of 'import_service.dart';

extension _ImportServiceSheet on ImportService {
  Future<IntakeResult> _intakeSheet({
    required String accountId,
    required SourceKind kind,
    required Uint8List bytes,
    required String sourceName,
    required String fileHash,
  }) async {
    final SourceFormat sourceFormat;
    final SheetTable table;
    try {
      if (kind == SourceKind.xlsx) {
        sourceFormat = SourceFormat.xlsx;
        table = readXlsx(bytes);
      } else {
        sourceFormat = SourceFormat.csv;
        table = readDelimitedText(bytes);
      }
    } on StatementExtractionException catch (e) {
      return IntakeResult.unsupported(e.message);
    }

    final copy = Uint8List.fromList(bytes);
    final activeProfiles = await _profiles.listActive();
    final formatProfiles = [
      for (final profile in activeProfiles)
        if (profile.sourceFormat == sourceFormat) profile,
    ];

    final matched = <BankProfile>[];
    final matchedIds = <String>{};
    for (final profile in formatProfiles) {
      final mapping = profile.csvMapping;
      if (mapping == null) continue;
      final headerRowIndex = findHeaderRow(table, _requiredHeaders(mapping));
      if (headerRowIndex == null) continue;
      final signature = normalizeSignature(table.rows[headerRowIndex]);
      final result = matchProfiles(signature, formatProfiles);
      switch (result) {
        case ProfileMatchSingle(:final profile):
          if (matchedIds.add(profile.id)) matched.add(profile);
        case ProfileMatchAmbiguous(:final profiles):
          for (final candidate in profiles) {
            if (matchedIds.add(candidate.id)) matched.add(candidate);
          }
        case ProfileMatchNone():
          break;
      }
    }

    if (matched.length == 1) {
      final profile = matched.single;
      final mapping = profile.csvMapping!;
      final parsed = parseMappedSheet(
        table,
        mapping,
        statementType: profile.statementType,
        parserId: _parserId(sourceFormat),
      );
      // One transaction: a failing suggestion step leaves no staged batch.
      final batchId = await db.transaction(() async {
        final id = await _imports.stage(
          accountId: accountId,
          fileHash: fileHash,
          sourceName: sourceName,
          statementType: profile.statementType,
          profileId: profile.id,
          statement: parsed,
        );
        await suggestForBatch(_imports, db, id, rules: _rules);
        return id;
      });
      _current = _InMemoryImport(
        accountId: accountId,
        bytes: copy,
        sourceName: sourceName,
        fileHash: fileHash,
        sourceFormat: sourceFormat,
        batchId: batchId,
        mapping: mapping,
        statementType: profile.statementType,
      );
      return IntakeResult.staged(batchId: batchId, profile: profile);
    }

    _current = _InMemoryImport(
      accountId: accountId,
      bytes: copy,
      sourceName: sourceName,
      fileHash: fileHash,
      sourceFormat: sourceFormat,
    );
    return IntakeResult.needsMapping(
      preview: SheetTable(table.rows.take(60).toList()),
      suggested: suggestMapping(table),
      candidates: matched,
    );
  }

  Future<String> _stageWithMapping({
    required String accountId,
    required CsvMapping mapping,
    required StatementType statementType,
    String? profileId,
    String? saveAsProfileName,
    String institution = '',
    StatementMetadata explicit = const StatementMetadata(),
  }) async {
    final current = _current;
    if (current == null ||
        current.accountId != accountId ||
        current.sourceFormat == SourceFormat.pdf) {
      throw StateError('Pick a file before staging.');
    }

    final table = _readTable(current.bytes, current.sourceFormat);
    // One transaction: a failed parse or stage leaves no new profile behind.
    final batchId = await db.transaction(() async {
      var resolvedProfileId = profileId;
      final profileName = saveAsProfileName?.trim();
      if (resolvedProfileId == null &&
          profileName != null &&
          profileName.isNotEmpty) {
        final headerRowIndex = findHeaderRow(table, _requiredHeaders(mapping));
        final signature = headerRowIndex == null
            ? ''
            : normalizeSignature(table.rows[headerRowIndex]);
        final created = await _profiles.create(
          name: profileName,
          institution: institution,
          statementType: statementType,
          sourceFormat: current.sourceFormat,
          csvMapping: mapping,
          signature: signature,
        );
        resolvedProfileId = created.id;
      }

      final parsed = parseMappedSheet(
        table,
        mapping,
        statementType: statementType,
        parserId: _parserId(current.sourceFormat),
        explicit: explicit,
      );
      final batchId = await _imports.stage(
        accountId: accountId,
        fileHash: current.fileHash,
        sourceName: current.sourceName,
        statementType: statementType,
        profileId: resolvedProfileId,
        statement: parsed,
      );
      await suggestForBatch(_imports, db, batchId, rules: _rules);
      return batchId;
    });
    _current = current.withStaged(
      batchId: batchId,
      mapping: mapping,
      statementType: statementType,
    );
    return batchId;
  }

  SheetTable _readTable(Uint8List bytes, SourceFormat format) =>
      format == SourceFormat.xlsx ? readXlsx(bytes) : readDelimitedText(bytes);

  String _parserId(SourceFormat format) => switch (format) {
    SourceFormat.csv => 'csv-mapped/v1',
    SourceFormat.xlsx => 'xlsx-mapped/v1',
    SourceFormat.pdf => 'pdf-layout/v1',
  };

  List<String> _requiredHeaders(CsvMapping mapping) => [
    mapping.dateColumn,
    mapping.narrationColumn,
    if (mapping.debitColumn != null) mapping.debitColumn!,
    if (mapping.creditColumn != null) mapping.creditColumn!,
    if (mapping.amountColumn != null) mapping.amountColumn!,
    if (mapping.directionColumn != null) mapping.directionColumn!,
    if (mapping.balanceColumn != null) mapping.balanceColumn!,
    if (mapping.referenceColumn != null) mapping.referenceColumn!,
  ];
}
