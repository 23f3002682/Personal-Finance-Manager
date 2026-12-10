part of '../backup_service.dart';

// Restore rules of the import tables' JSON and per-batch claims (TASK-076,
// P2-7). They use the app's own decoders and mirror `_validateRowDecision`:
// a matched entry is on the batch's account and each entry is claimed at most
// once per batch.

/// The JSON of one `bank_profiles`, `import_batches` or `import_rows` row
/// decodes as the app would read it. No JSON text or id reaches an error.
void _validateImportJson(String table, _Row row) {
  switch (table) {
    case 'bank_profiles':
      PdfLayout? layout;
      _decodes(() {
        final format = SourceFormat.values.singleWhere(
          (f) => f.wire == row['source_format'],
        );
        layout = decodeProfileConfig(
          row['config_json']! as String,
          sourceFormat: format,
        ).pdfLayout;
      });
      if (layout != null) {
        _require(layout!.statementType.wire == row['statement_type']);
      }
    case 'import_batches':
      _decodes(() => checkBatchEvidenceJson(row['evidence_json']! as String));
    case 'import_rows':
      ParsedRow? parsed;
      _decodes(() {
        parsed = ParsedRow.fromJson(_jsonObject(row['evidence_json']));
        RowDecision.fromJson(_jsonObject(row['decision_json']));
        for (final item in _list(jsonDecode(row['issues_json']! as String))) {
          ImportIssue.fromJson(_object(item));
        }
      });
      _require(parsed!.ordinal == row['ordinal']);
  }
}

/// Runs one decode; any failure is reported only as invalid data.
void _decodes(void Function() decode) {
  try {
    decode();
  } on Object {
    _fail(BackupError.invalidData);
  }
}

Map<String, Object?> _jsonObject(Object? text) =>
    _object(jsonDecode(text! as String));

/// Per-batch claims, as the import review allows them (D-041).
Future<void> _importBusinessRules(AppDatabase db) async {
  for (final sql in const [
    // A matched entry is on the batch's own account.
    'SELECT 1 FROM import_rows r '
        'JOIN import_batches b ON b.id = r.batch_id '
        'JOIN ledger_entries e ON e.id = r.matched_entry_id '
        'WHERE e.account_id != b.account_id LIMIT 1',
    // One row per matched entry per batch.
    'SELECT 1 FROM import_rows WHERE matched_entry_id IS NOT NULL '
        'GROUP BY batch_id, matched_entry_id HAVING COUNT(*) > 1 LIMIT 1',
    // One row per created entry per batch.
    'SELECT 1 FROM import_rows WHERE ledger_entry_id IS NOT NULL '
        'GROUP BY batch_id, ledger_entry_id HAVING COUNT(*) > 1 LIMIT 1',
  ]) {
    _require((await db.customSelect(sql).get()).isEmpty);
  }
}
