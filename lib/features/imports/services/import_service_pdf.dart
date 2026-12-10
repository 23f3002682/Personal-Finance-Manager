part of 'import_service.dart';

extension _ImportServicePdf on ImportService {
  Future<IntakeResult> _intakePdf({
    required String accountId,
    required Uint8List bytes,
    required String sourceName,
    required String fileHash,
    PdfPasswordPrompt? passwordPrompt,
  }) async {
    final recentIds = await _imports.recentPdfProfileIds(accountId, limit: 3);
    final candidates = <String>[];
    final seenPasswords = <String>{};
    for (final profileId in recentIds) {
      String? stored;
      try {
        stored = await _secrets.read(SecretNames.pdfPassword(profileId));
      } on Object {
        // SecretStore read errors must not block PDF import.
        stored = null;
      }
      if (stored != null && seenPasswords.add(stored)) {
        candidates.add(stored);
      }
    }

    var candidateIndex = 0;
    var askedCount = 0;
    var returnedStoredCandidate = false;
    var lastCameFromPrompt = false;
    String? lastPassword;

    Future<String?> wrappedPrompt({required bool previousAttemptFailed}) async {
      if (candidateIndex < candidates.length) {
        final candidate = candidates[candidateIndex++];
        lastPassword = candidate;
        returnedStoredCandidate = true;
        lastCameFromPrompt = false;
        askedCount++;
        return candidate;
      }
      if (passwordPrompt == null) return null;
      final typed = await passwordPrompt(
        previousAttemptFailed: previousAttemptFailed,
      );
      if (typed == null) return null;
      lastPassword = typed;
      lastCameFromPrompt = true;
      askedCount++;
      return typed;
    }

    final ExtractedDocument doc;
    try {
      doc = await _pdfExtract(
        bytes,
        sourceName: sourceName,
        passwordPrompt: wrappedPrompt,
        maxPasswordAttempts: 3 + candidates.length,
      );
    } on StatementExtractionException catch (e) {
      return IntakeResult.unsupported(e.message);
    }

    final passwordWasNeeded = askedCount > 0;
    final workingPassword = passwordWasNeeded ? lastPassword : null;
    final rememberedPasswordFailed =
        returnedStoredCandidate && lastCameFromPrompt;

    if (!doc.hasTextLayer) {
      return const IntakeResult.unsupported(
        'This PDF has no text layer. Download a CSV/XLSX or a text PDF from the bank.',
      );
    }
    final index = _signatureIndex(doc);

    final accountRow = await (db.select(
      db.accounts,
    )..where((t) => t.id.equals(accountId))).getSingleOrNull();
    final expectedStatementType = accountRow == null
        ? null
        : switch (accountRow.type) {
            'creditCard' => StatementType.creditCard,
            'bank' || 'cash' || 'wallet' || 'loan' => StatementType.bank,
            _ => null,
          };

    final activeProfiles = await _profiles.listActive();
    final matched = <BankProfile>[];
    final matchedIds = <String>{};
    if (index.isNotEmpty && expectedStatementType != null) {
      for (final profile in activeProfiles) {
        final layout = profile.pdfLayout;
        if (profile.sourceFormat == SourceFormat.pdf &&
            layout != null &&
            layout.statementType == expectedStatementType &&
            profile.signature.isNotEmpty &&
            index.containsKey(profile.signature) &&
            matchedIds.add(profile.id)) {
          matched.add(profile);
        }
      }
    }

    if (matched.length == 1) {
      final profile = matched.single;
      final layout = profile.pdfLayout!;
      final tableStart = index[profile.signature];
      final parsed = parseWithLayout(
        doc,
        layout,
        parserId: _parserId(SourceFormat.pdf),
        tableStart: tableStart,
      );
      // One transaction: a failing suggestion step leaves no staged batch.
      final batchId = await db.transaction(() async {
        final id = await _imports.stage(
          accountId: accountId,
          fileHash: fileHash,
          sourceName: sourceName,
          statementType: layout.statementType,
          profileId: profile.id,
          statement: parsed,
        );
        await suggestForBatch(_imports, db, id, rules: _rules);
        return id;
      });
      _current = _InMemoryImport(
        accountId: accountId,
        bytes: bytes,
        sourceName: sourceName,
        fileHash: fileHash,
        sourceFormat: SourceFormat.pdf,
        batchId: batchId,
        pdfDoc: doc,
        pdfLayout: layout,
        pdfTableStart: tableStart,
        statementType: layout.statementType,
        workingPassword: workingPassword,
        passwordWasNeeded: passwordWasNeeded,
        rememberedPasswordFailed: rememberedPasswordFailed,
        stagedFromProfile: profile,
      );
      return IntakeResult.staged(
        batchId: batchId,
        profile: profile,
        passwordWasNeeded: passwordWasNeeded,
        rememberedPasswordFailed: rememberedPasswordFailed,
      );
    }

    _current = _InMemoryImport(
      accountId: accountId,
      bytes: bytes,
      sourceName: sourceName,
      fileHash: fileHash,
      sourceFormat: SourceFormat.pdf,
      pdfDoc: doc,
      workingPassword: workingPassword,
      passwordWasNeeded: passwordWasNeeded,
      rememberedPasswordFailed: rememberedPasswordFailed,
    );
    return IntakeResult.needsLayout(
      pages: _intakePages(doc),
      initialPageNumber: suggestTableStartPage(doc),
      candidates: matched,
      passwordWasNeeded: passwordWasNeeded,
      rememberedPasswordFailed: rememberedPasswordFailed,
    );
  }

  Future<String> _stageWithLayout({
    required String accountId,
    required PdfLayout layout,
    required TableStart? tableStart,
    String? useProfileId,
    String? saveAsProfileName,
    String institution = '',
    ProfileOrigin origin = ProfileOrigin.manual,
    bool rememberPassword = false,
    StatementMetadata explicit = const StatementMetadata(),
    BankProfile? stagedFromProfile,
  }) async {
    final current = _current;
    final doc = current?.pdfDoc;
    if (current == null || doc == null || current.accountId != accountId) {
      throw StateError('Pick the file again.');
    }

    final trimmedName = saveAsProfileName?.trim();
    final effectiveProfileName = (trimmedName == null || trimmedName.isEmpty)
        ? null
        : trimmedName;
    if (useProfileId != null && effectiveProfileName != null) {
      throw ArgumentError(
        'Pass at most one of useProfileId and saveAsProfileName.',
      );
    }

    // Only the public path saves profiles, and it always has a table start.
    String? newSignature;
    if (effectiveProfileName != null) {
      final headerPage = tableStart == null
          ? null
          : _findPage(doc, tableStart.pageNumber);
      if (tableStart == null ||
          headerPage == null ||
          tableStart.lineIndex < 0 ||
          tableStart.lineIndex >= headerPage.lines.length) {
        throw StateError('Pick the file again.');
      }
      newSignature = normalizeSignature(
        headerPage.lines[tableStart.lineIndex].words.map((w) => w.text),
      );
    }

    // One transaction: a failed parse or stage leaves no new or changed
    // profile behind.
    final (:batchId, :resolvedProfileId) = await db.transaction(() async {
      String? resolvedProfileId;
      if (useProfileId != null) {
        final profile = await _profiles.byId(useProfileId);
        if (profile == null ||
            profile.archived ||
            profile.sourceFormat != SourceFormat.pdf) {
          throw ArgumentError('Unknown PDF profile.');
        }
        if (layout.statementType != profile.statementType) {
          throw ArgumentError('The layout does not match this profile.');
        }
        if (jsonEncode(profile.pdfLayout!.toJson()) !=
            jsonEncode(layout.toJson())) {
          await _profiles.update(profile.id, pdfLayout: layout);
        }
        resolvedProfileId = profile.id;
      } else if (effectiveProfileName != null) {
        final created = await _profiles.create(
          name: effectiveProfileName,
          institution: institution,
          statementType: layout.statementType,
          sourceFormat: SourceFormat.pdf,
          pdfLayout: layout,
          signature: newSignature!,
          origin: current.aiEvidence != null ? ProfileOrigin.ai : origin,
        );
        resolvedProfileId = created.id;
      }

      final parsed = parseWithLayout(
        doc,
        layout,
        parserId: _parserId(SourceFormat.pdf),
        explicit: explicit,
        tableStart: tableStart,
      );
      final batchId = await _imports.stage(
        accountId: accountId,
        fileHash: current.fileHash,
        sourceName: current.sourceName,
        statementType: layout.statementType,
        profileId: resolvedProfileId,
        statement: parsed,
        // A saved profile's layout did not come from the proposal.
        ai: useProfileId == null ? current.aiEvidence : null,
      );
      await suggestForBatch(_imports, db, batchId, rules: _rules);
      return (batchId: batchId, resolvedProfileId: resolvedProfileId);
    });
    _current = current.withStagedPdf(
      batchId: batchId,
      pdfLayout: layout,
      pdfTableStart: tableStart,
      stagedFromProfile: stagedFromProfile,
    );

    if (rememberPassword &&
        resolvedProfileId != null &&
        current.passwordWasNeeded &&
        current.workingPassword != null) {
      try {
        await _secrets.write(
          SecretNames.pdfPassword(resolvedProfileId),
          current.workingPassword!,
        );
      } on Object {
        // SecretStore write failures must not abort a staged import.
      }
    }
    return batchId;
  }

  ParsedStatement _parseInMemoryPdf(
    _InMemoryImport current,
    StatementMetadata explicit,
  ) {
    if (current.pdfDoc == null || current.pdfLayout == null) {
      throw StateError('Pick the file again to change the statement details.');
    }
    return parseWithLayout(
      current.pdfDoc!,
      current.pdfLayout!,
      parserId: _parserId(SourceFormat.pdf),
      explicit: explicit,
      tableStart: current.pdfTableStart,
    );
  }

  Future<String> _stageWithProfile({
    required String accountId,
    required String profileId,
    bool rememberPassword = false,
  }) async {
    final profile = await _profiles.byId(profileId);
    if (profile == null ||
        profile.archived ||
        profile.sourceFormat != SourceFormat.pdf ||
        profile.pdfLayout == null) {
      throw ArgumentError('Unknown PDF profile.');
    }
    return _stageWithLayout(
      accountId: accountId,
      layout: profile.pdfLayout!,
      // Not found (null) → the whole document, as before TASK-061.
      tableStart: _signatureIndex(_requirePdfDoc())[profile.signature],
      useProfileId: profileId,
      rememberPassword: rememberPassword,
      stagedFromProfile: profile,
    );
  }

  Future<void> _rememberCurrentPassword(String profileId) async {
    final password = _current?.workingPassword;
    if (password == null) {
      throw StateError('Pick the file again.');
    }
    try {
      await _secrets.write(SecretNames.pdfPassword(profileId), password);
    } on Object {
      // Explicit save errors surface fixed text without exposing the secret.
      throw StateError('The password could not be saved on this device.');
    }
  }

  Future<void> _forgetPassword(String profileId) async {
    try {
      await _secrets.delete(SecretNames.pdfPassword(profileId));
    } on Object {
      // Explicit delete errors surface fixed text without leaking store details.
      throw StateError('The password could not be removed.');
    }
  }

  Future<bool> _hasRememberedPassword(String profileId) async {
    try {
      return await _secrets.read(SecretNames.pdfPassword(profileId)) != null;
    } on Object {
      // Store read errors degrade safely to no remembered password.
      return false;
    }
  }
}
