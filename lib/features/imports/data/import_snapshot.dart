part of 'import_repository.dart';

final class _OpeningPoint {
  const _OpeningPoint({required this.date, required this.paise});
  final LocalDate date;
  final int paise;
}

final class _CommitSummary {
  const _CommitSummary({
    required this.openingChange,
    this.openingChangeKind,
    this.previousOpening,
    this.appliedOpening,
  });
  final bool openingChange;
  final OpeningChangeKind? openingChangeKind;
  final _OpeningPoint? previousOpening;
  final _OpeningPoint? appliedOpening;
}

Future<ImportBatche> _requireBatch(
  AppDatabase db,
  String batchId, {
  String? expectedStatus,
}) async {
  final batch = await (db.select(
    db.importBatches,
  )..where((t) => t.id.equals(batchId))).getSingleOrNull();
  if (batch == null) throw StateError('Import batch not found.');
  if (expectedStatus != null && batch.status != expectedStatus) {
    throw StateError('Import batch must be $expectedStatus.');
  }
  return batch;
}

Future<void> _insertImportRows(
  AppDatabase db, {
  required IdGenerator ids,
  required String batchId,
  required ParsedStatement statement,
}) async {
  if (statement.rows.isEmpty) return;
  await db.batch((batch) {
    batch.insertAll(db.importRows, [
      for (final row in statement.rows)
        ImportRowsCompanion.insert(
          id: ids.newId(),
          batchId: batchId,
          ordinal: row.ordinal,
          evidenceJson: jsonEncode(row.toJson()),
          decisionJson: Value(jsonEncode(RowDecision.defaultFor(row).toJson())),
          issuesJson: Value(
            jsonEncode([for (final issue in row.issues) issue.toJson()]),
          ),
        ),
    ]);
  });
}

String _encodeBatchEvidence(
  ParsedStatement statement, {
  Map<String, Object?>? summary,
  AiEvidence? ai,
}) => jsonEncode({
  'parserId': statement.parserId,
  'metadata': statement.metadata.toJson(),
  'issues': [for (final issue in statement.issues) issue.toJson()],
  if (statement.cardDue != null) 'cardDue': statement.cardDue!.toJson(),
  'summary': ?summary,
  if (ai != null) 'ai': ai.toJson(),
});

({
  String parserId,
  StatementMetadata metadata,
  List<ImportIssue> issues,
  CardDueInfo? cardDue,
  _CommitSummary? summary,
  AiEvidence? ai,
})
_decodeBatchEvidence(String raw) {
  final decoded = jsonDecode(raw);
  final map = _asJsonMap(decoded, 'evidence_json');
  final parserId = map['parserId'];
  if (parserId is! String || parserId.trim().isEmpty) {
    throw const FormatException('evidence_json.parserId must be non-blank.');
  }
  final metadata = StatementMetadata.fromJson(
    _asJsonMap(map['metadata'], 'evidence_json.metadata'),
  );
  final rawIssues = map['issues'];
  if (rawIssues is! List) {
    throw const FormatException('evidence_json.issues must be a list.');
  }
  final issues = [
    for (final item in rawIssues)
      ImportIssue.fromJson(_asJsonMap(item, 'evidence_json.issues[]')),
  ];
  final CardDueInfo? cardDue;
  if (map.containsKey('cardDue') && map['cardDue'] != null) {
    cardDue = _parseCardDue(
      _asJsonMap(map['cardDue'], 'evidence_json.cardDue'),
    );
  } else {
    cardDue = null;
  }
  _CommitSummary? summary;
  if (map.containsKey('summary') && map['summary'] != null) {
    final s = _asJsonMap(map['summary'], 'evidence_json.summary');
    final openingChange = s['openingChange'];
    if (openingChange is! bool) {
      throw const FormatException('summary.openingChange must be a bool.');
    }
    final kindRaw = s['openingChangeKind'];
    OpeningChangeKind? openingChangeKind;
    if (kindRaw != null) {
      if (kindRaw is! String) {
        throw const FormatException(
          'summary.openingChangeKind must be a string.',
        );
      }
      try {
        openingChangeKind = OpeningChangeKind.values.byName(kindRaw);
      } on ArgumentError {
        throw const FormatException('Unknown summary.openingChangeKind.');
      }
    } else if (openingChange) {
      openingChangeKind = OpeningChangeKind.first;
    }
    final previousOpening = _parseOpeningPoint(
      s['previousOpening'],
      'summary.previousOpening',
    );
    final appliedOpening = kindRaw == null && openingChange
        ? null
        : _parseOpeningPoint(s['appliedOpening'], 'summary.appliedOpening');
    summary = _CommitSummary(
      openingChange: openingChange,
      openingChangeKind: openingChangeKind,
      previousOpening: previousOpening,
      appliedOpening: appliedOpening,
    );
  }
  final AiEvidence? ai;
  if (map.containsKey('ai') && map['ai'] != null) {
    ai = AiEvidence.fromJson(_asJsonMap(map['ai'], 'evidence_json.ai'));
  } else {
    ai = null;
  }
  return (
    parserId: parserId,
    metadata: metadata,
    issues: issues,
    cardDue: cardDue,
    summary: summary,
    ai: ai,
  );
}

CardDueInfo _parseCardDue(Map<String, Object?> map) {
  final totalDue = map['totalDue'];
  if (totalDue != null && totalDue is! int) {
    throw const FormatException('cardDue.totalDue must be an integer or null.');
  }
  final minimumDue = map['minimumDue'];
  if (minimumDue != null && minimumDue is! int) {
    throw const FormatException(
      'cardDue.minimumDue must be an integer or null.',
    );
  }
  final dueDate = map['dueDate'];
  if (dueDate != null && dueDate is! String) {
    throw const FormatException('cardDue.dueDate must be a string or null.');
  }
  return CardDueInfo.fromJson(map);
}

_OpeningPoint? _parseOpeningPoint(Object? raw, String label) {
  if (raw == null) return null;
  final p = _asJsonMap(raw, label);
  final dateRaw = p['date'];
  final paiseRaw = p['paise'];
  if (dateRaw is! String || paiseRaw is! int) {
    throw FormatException('Invalid $label.');
  }
  return _OpeningPoint(date: LocalDate.parse(dateRaw), paise: paiseRaw);
}

RowDecision _decodeRowDecision(String raw) =>
    RowDecision.fromJson(_asJsonMap(jsonDecode(raw), 'decision_json'));

ParsedRow _decodeRowEvidence(String raw) =>
    ParsedRow.fromJson(_asJsonMap(jsonDecode(raw), 'evidence_json'));

Map<String, Object?> _asJsonMap(Object? value, String label) {
  if (value is! Map) throw FormatException('Expected object for $label.');
  return {
    for (final entry in value.entries)
      entry.key is String
              ? entry.key as String
              : throw FormatException('Expected string keys in $label.'):
          entry.value,
  };
}

Future<StagedDraft> _loadDraft(AppDatabase db, ImportBatche batch) async {
  final batchEvidence = _decodeBatchEvidence(batch.evidenceJson);
  final rows =
      await (db.select(db.importRows)
            ..where((t) => t.batchId.equals(batch.id))
            ..orderBy([
              (t) => OrderingTerm.asc(t.ordinal),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();

  final parsedRows = <ParsedRow>[];
  final decisions = <int, RowDecision>{};
  for (final row in rows) {
    final parsed = _decodeRowEvidence(row.evidenceJson);
    if (parsed.ordinal != row.ordinal) {
      throw const FormatException('Import row ordinal mismatch.');
    }
    parsedRows.add(parsed);
    decisions[row.ordinal] = _decodeRowDecision(row.decisionJson);
  }

  return StagedDraft(
    batchId: batch.id,
    accountId: batch.accountId,
    status: batch.status,
    reconcileStatus: batch.reconcileStatus,
    sourceName: batch.sourceName,
    statementType: StatementType.values.byName(batch.statementType),
    profileId: batch.profileId,
    evidence: ParsedStatement(
      parserId: batchEvidence.parserId,
      metadata: batchEvidence.metadata,
      rows: parsedRows,
      issues: batchEvidence.issues,
      cardDue: batchEvidence.cardDue,
    ),
    decisions: decisions,
    createdAt: DateTime.parse(batch.createdAt).toUtc(),
    ai: batchEvidence.ai,
  );
}

/// Balance as a statement ending on [date] sees it: a later statement's
/// late-posted early rows are not part of it (D-058 a).
Future<Money> _computeBalanceAt(
  AppDatabase db,
  AccountRow account,
  LocalDate date,
) async {
  final row = await db
      .customSelect(
        'SELECT COALESCE(SUM('
        "CASE WHEN e.direction = 'credit' THEN e.amount_paise "
        'ELSE -e.amount_paise END'
        '), 0) AS net '
        'FROM ledger_entries e '
        'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
        'WHERE e.account_id = ? AND e.date <= ? '
        'AND (e.import_batch_id IS NULL '
        "OR (b.status = 'committed' AND "
        '(b.period_start IS NULL OR b.period_start <= ?)))',
        variables: [
          Variable(account.id),
          Variable(date.toIso()),
          Variable(date.toIso()),
        ],
      )
      .getSingle();
  final net = row.read<int>('net');
  return Money(account.openingPaise) + Money(net);
}

Future<LedgerSnapshot?> _buildSnapshot(
  AppDatabase db,
  LedgerValidator validator,
  ImportBatche batch,
) async {
  final startRaw = batch.periodStart;
  final endRaw = batch.periodEnd;
  if (startRaw == null || endRaw == null) return null;
  final start = LocalDate.parse(startRaw);
  final end = LocalDate.parse(endRaw);

  final account = await validator.requireAccount(batch.accountId);
  final hasEntriesRows = await db
      .customSelect(
        'SELECT 1 FROM ledger_entries e '
        'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
        'WHERE e.account_id = ? '
        "AND (e.import_batch_id IS NULL OR b.status = 'committed') "
        'LIMIT 1',
        variables: [Variable(account.id)],
      )
      .get();

  final balanceBefore = await _computeBalanceAt(db, account, start.addDays(-1));
  final balanceEnd = await _computeBalanceAt(db, account, end);

  final entriesRows = await db
      .customSelect(
        'SELECT e.id, e.date FROM ledger_entries e '
        'LEFT JOIN import_batches b ON b.id = e.import_batch_id '
        'WHERE e.account_id = ? AND e.date >= ? AND e.date <= ? '
        // A later statement's early rows are not this statement's (D-058 a).
        'AND (e.import_batch_id IS NULL '
        "OR (b.status = 'committed' AND "
        '(b.period_start IS NULL OR b.period_start <= ?))) '
        'ORDER BY e.date ASC, e.id ASC',
        variables: [
          Variable(account.id),
          Variable(start.toIso()),
          Variable(end.toIso()),
          Variable(end.toIso()),
        ],
      )
      .get();

  final windowStart = start.addDays(-3).toIso();
  final windowEnd = end.addDays(3).toIso();
  final overlappingBatches =
      await (db.select(db.importBatches)
            ..where(
              (t) =>
                  t.accountId.equals(account.id) &
                  t.status.equals('committed') &
                  t.periodStart.isNotNull() &
                  t.periodEnd.isNotNull() &
                  t.periodStart.isSmallerOrEqualValue(windowEnd) &
                  t.periodEnd.isBiggerOrEqualValue(windowStart),
            )
            ..orderBy([
              (t) => OrderingTerm.asc(t.periodStart),
              (t) => OrderingTerm.asc(t.periodEnd),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();

  return LedgerSnapshot(
    accountType: AccountType.values.byName(account.type),
    openingDate: LocalDate.parse(account.openingDate),
    openingBalance: Money(account.openingPaise),
    hasEntries: hasEntriesRows.isNotEmpty,
    balanceBeforePeriod: balanceBefore,
    balanceAtPeriodEnd: balanceEnd,
    entriesInPeriod: [
      for (final r in entriesRows)
        (
          id: r.read<String>('id'),
          date: LocalDate.parse(r.read<String>('date')),
        ),
    ],
    committedBatches: [
      for (final b in overlappingBatches)
        (
          batchId: b.id,
          start: LocalDate.parse(b.periodStart!),
          end: LocalDate.parse(b.periodEnd!),
          opening: b.openingPaise == null ? null : Money(b.openingPaise!),
          closing: b.closingPaise == null ? null : Money(b.closingPaise!),
        ),
    ],
    backfillSeam: await _backfillSeam(db, account),
  );
}

Future<GateOutcome> _evaluateInDb(
  AppDatabase db,
  LedgerValidator validator,
  ImportBatche batch, {
  required bool setOpeningFromStatement,
  required bool acceptIncomplete,
}) async {
  final loaded = await _loadDraft(db, batch);
  final snap = await _buildSnapshot(db, validator, batch);
  return evaluateImportGate(
    GateInput(
      evidence: loaded.evidence,
      decisions: loaded.decisions,
      ledger: snap,
      setOpeningFromStatement: setOpeningFromStatement,
      acceptIncomplete: acceptIncomplete,
    ),
  );
}
