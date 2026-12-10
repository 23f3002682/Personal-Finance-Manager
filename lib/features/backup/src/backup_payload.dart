part of '../backup_service.dart';

// Exact wire schema: unmarked = text, :i = signed int64, :b = JSON bool,
// trailing ? = nullable. SQL identifiers come ONLY from this fixed allowlist.
const _schemaSpec = <String, String>{
  'profiles': 'id name',
  'accounts': 'id name type opening_paise:i opening_date archived:b owner_id number_last4? tracking',
  'categories': 'id name archived:b owner_id type parent_id?',
  'bank_profiles': 'id owner_id name institution statement_type source_format config_json signature origin archived:b created_at updated_at',
  'movement_links': 'id kind',
  'import_batches': 'id account_id file_hash parser_id? status period_start? period_end? evidence_json created_at profile_id? source_name statement_type opening_paise:i? closing_paise:i? reconcile_status committed_at? undone_at?',
  'income_sources': 'id owner_id name type archived:b',
  'tags': 'id owner_id name archived:b',
  'rules': 'id owner_id name source priority:i enabled:b conditions_json actions_json condition_key created_at updated_at',
  'ledger_entries': 'id account_id date amount_paise:i direction kind category_id? link_group_id? original_transaction_id? import_batch_id? narration source created_at updated_at merchant? note reviewed:b owner_id rule_id? income_source_id?',
  'import_rows': 'id batch_id ordinal:i evidence_json decision_json issues_json ledger_entry_id? matched_entry_id?',
  'recurring_schedules': 'id owner_id type name day_of_month:i account_id counter_account_id? category_id? income_source_id? holding_id? match_key? amount_tolerance_bp:i start_month end_month? active:b created_at updated_at',
  'schedule_changes': 'schedule_id effective_month amount_paise:i',
  'expected_entries': 'id schedule_id month status ledger_entry_id? created_at',
  'entry_tags': 'entry_id tag_id',
  'budget_templates': 'category_id owner_id amount_paise:i',
  'budgets': 'owner_id month category_id planned_paise:i',
  'networth_snapshots': 'owner_id month totals_json closed_at',
  'instrument_categories': 'id name asset_class archived:b',
  'instruments': 'id category_id name isin? amfi_code? symbol? valuation_method archived:b',
  'holdings': 'id owner_id instrument_id account_ref opened_on closed_on? rate_bp:i? maturity_date? compounding? payout?',
  'cas_batches': 'id owner_id file_hash cas_type period_start period_end status evidence_json created_at undone_at?',
  'investment_txns': 'id holding_id date type units_micro:i? price_micro:i? amount_paise:i? source cas_batch_id? ledger_entry_id? evidence_json note created_at updated_at',
  'valuations': 'id holding_id date value_paise:i note',
  'attachments':
      'id file_id sha256 display_name media_type size_bytes:i created_at',
  'attachment_links': 'id attachment_id ledger_entry_id',
  'change_logs': 'id entity_type entity_id action previous_json created_at',
  'app_settings': 'key value_json',
};
// Re-downloadable or regenerable caches (prices; the AI text cache, D-067 d):
// never exported; emptied by a restore.
const _excludedTables = {'prices', 'ai_insights'};
final _schema = _schemaSpec.map(
  (name, spec) =>
      MapEntry(name, spec.split(' ').map(_Column.new).toList(growable: false)),
);

final class _Column {
  _Column(String spec)
    : nullable = spec.endsWith('?'),
      name = spec.replaceAll('?', '').split(':').first,
      type = spec.contains(':')
          ? spec.replaceAll('?', '').split(':').last
          : 's';
  final String name;
  final String type;
  final bool nullable;
}

typedef _Row = Map<String, Object?>;
typedef _Tables = Map<String, List<_Row>>;

final class _Payload {
  _Payload(this.tables, this.attachments);
  final _Tables tables;
  final Map<String, Uint8List> attachments;
}

Future<void> _checkSchema(AppDatabase db) async {
  if (db.schemaVersion != 1 ||
      !_sameKeys(db.allTables.map((t) => t.actualTableName), {
        ..._schema.keys,
        ..._excludedTables,
      })) {
    _fail(BackupError.unsupportedVersion);
  }
  for (final entry in _schema.entries) {
    final info = await db
        .customSelect('PRAGMA table_info("${entry.key}")')
        .get();
    if (!_sameKeys(
      info.map((r) => r.read<String>('name')),
      entry.value.map((c) => c.name),
    )) {
      _fail(BackupError.unsupportedVersion);
    }
    for (final column in entry.value) {
      final row = info.singleWhere(
        (r) => r.read<String>('name') == column.name,
      );
      final expectedType = column.type == 's' ? 'TEXT' : 'INTEGER';
      if (row.read<String>('type').toUpperCase() != expectedType ||
          (row.read<int>('notnull') == 0) != column.nullable) {
        _fail(BackupError.unsupportedVersion);
      }
    }
  }
}

Future<_Tables> _snapshot(AppDatabase db) => db.transaction(() async {
  // Force opening outside the deferred-FK transaction used by replacement.
  await _checkSchema(db);
  final tables = <String, List<_Row>>{};
  var count = 0;
  var tableBytes = 0;
  for (final entry in _schema.entries) {
    final name = entry.key;
    final n =
        (await db.customSelect('SELECT COUNT(*) AS n FROM "$name"').getSingle())
            .read<int>('n');
    _limit(n, BackupService.maxRowsPerTable);
    count += n;
    _limit(count, BackupService.maxRows);
    if (name == 'attachments') _limit(n, BackupService.maxAttachments);
    // Check cell sizes IN SQLite before materializing potentially huge text.
    final texts = entry.value
        .where((c) => c.type == 's')
        .map((c) => 'COALESCE(length(CAST("${c.name}" AS BLOB)), 0)')
        .toList();
    final largest = texts.length == 1
        ? texts.single
        : 'MAX(${texts.join(',')})';
    final sizes = await db
        .customSelect(
          'SELECT COALESCE(MAX($largest),0) AS cell, '
          'COALESCE(SUM(${texts.join('+')}),0) AS total FROM "$name"',
        )
        .getSingle();
    _limit(sizes.read<int>('cell'), BackupService.maxTextBytes);
    tableBytes += sizes.read<int>('total');
    _limit(tableBytes, BackupService.maxTableBytes);
    final rows = await db
        .customSelect('SELECT * FROM "$name" ORDER BY ${_orderBy(name)}')
        .get();
    tables[name] = rows.map((r) {
      final row = Map<String, Object?>.from(r.data);
      for (final column in entry.value.where((c) => c.type == 'b')) {
        final value = row[column.name];
        _require(value == 0 || value == 1);
        row[column.name] = value == 1;
      }
      return row;
    }).toList();
  }
  _validateRows(tables);
  return tables;
});

// Primary-key order; fixed strings only, never taken from a backup.
String _orderBy(String table) => switch (table) {
  'app_settings' => '"key"',
  'schedule_changes' => '"schedule_id", "effective_month"',
  'entry_tags' => '"entry_id", "tag_id"',
  'budget_templates' => '"category_id"',
  'budgets' => '"owner_id", "month", "category_id"',
  'networth_snapshots' => '"owner_id", "month"',
  _ => '"id"',
};

bool _sameKeys(Iterable<Object?> actual, Iterable<Object?> expected) {
  final a = actual.toSet();
  final b = expected.toSet();
  return a.length == b.length && a.containsAll(b);
}

Map<String, Object?> _object(Object? value) {
  _require(value is Map<String, Object?>);
  return value! as Map<String, Object?>;
}

List<Object?> _list(Object? value) {
  _require(value is List<Object?>);
  return value! as List<Object?>;
}

_Payload _decodePayload(Uint8List plaintext) {
  try {
    final text = utf8.decode(plaintext);
    _guardJson(text);
    final root = _object(jsonDecode(text));
    // Canonical compact Dart JSON, also disallowing duplicate object keys and
    // ambiguous/rounded numeric spellings. No silent last-key-wins imports.
    _require(jsonEncode(root) == text);
    _require(
      _sameKeys(root.keys, [
        'formatVersion',
        'schemaVersion',
        'manifest',
        'tables',
        'attachments',
      ]),
    );
    _require(root['formatVersion'] is int && root['formatVersion'] == 1);
    _require(root['schemaVersion'] is int && root['schemaVersion'] == 1);
    final encodedTables = _object(root['tables']);
    _require(_sameKeys(encodedTables.keys, _schema.keys));
    final tables = <String, List<_Row>>{};
    var count = 0;
    for (final entry in _schema.entries) {
      final table = _object(encodedTables[entry.key]);
      _require(_sameKeys(table.keys, ['columns', 'rows']));
      final columns = _list(table['columns']);
      final expected = entry.value.map((c) => c.name).toList();
      _require(jsonEncode(columns) == jsonEncode(expected));
      final rows = _list(table['rows']);
      _limit(rows.length, BackupService.maxRowsPerTable);
      count += rows.length;
      _limit(count, BackupService.maxRows);
      tables[entry.key] = rows
          .map((r) => Map<String, Object?>.from(_object(r)))
          .toList();
    }
    _validateRows(tables);
    final encodedFiles = _list(root['attachments']);
    _require(encodedFiles.length == tables['attachments']!.length);
    final metadata = {for (final row in tables['attachments']!) row['id']: row};
    final files = <String, Uint8List>{};
    var total = 0;
    for (final item in encodedFiles) {
      final file = _object(item);
      _require(_sameKeys(file.keys, ['attachmentId', 'bytes']));
      final id = file['attachmentId'];
      final encoded = file['bytes'];
      _require(
        id is String && metadata.containsKey(id) && !files.containsKey(id),
      );
      _require(encoded is String);
      final base64Text = encoded! as String;
      _limit(
        base64Text.length,
        ((BackupService.maxAttachmentBytes + 2) ~/ 3) * 4,
      );
      // Bound total BEFORE decoding another attachment buffer.
      final row = metadata[id]!;
      total += row['size_bytes']! as int;
      _limit(total, BackupService.maxTotalAttachmentBytes);
      final bytes = base64Decode(base64Text);
      _require(base64Encode(bytes) == base64Text);
      _verifyAttachment(row, bytes);
      files[id! as String] = bytes;
    }
    final payload = _Payload(tables, files);
    _require(jsonEncode(root['manifest']) == jsonEncode(_manifest(payload)));
    return payload;
  } on BackupException {
    rethrow;
  } catch (_) {
    _fail(BackupError.invalidData);
  }
}

Map<String, Object> _manifest(_Payload payload) => {
  'rowCounts': {
    for (final table in _schema.keys) table: payload.tables[table]!.length,
  },
  'attachmentCount': payload.attachments.length,
  'attachmentBytes': payload.attachments.values.fold<int>(
    0,
    (n, b) => n + b.length,
  ),
};

Uint8List _encodePayload(_Payload payload) {
  final tables = <String, Object?>{};
  for (final entry in _schema.entries) {
    tables[entry.key] = {
      'columns': entry.value.map((c) => c.name).toList(),
      'rows': payload.tables[entry.key],
    };
  }
  // Chunked encoding stops at the byte limit rather than allocating an
  // unbounded final JSON string. The logical objects themselves remain in RAM.
  final sink = _BoundedBytes(BackupService.maxPayloadBytes);
  final encoder = json.encoder.startChunkedConversion(
    utf8.encoder.startChunkedConversion(sink),
  );
  encoder.add({
    'formatVersion': 1,
    'schemaVersion': 1,
    'manifest': _manifest(payload),
    'tables': tables,
    'attachments': [
      for (final entry in payload.attachments.entries)
        {'attachmentId': entry.key, 'bytes': base64Encode(entry.value)},
    ],
  });
  encoder.close();
  return sink.takeBytes();
}

final class _BoundedBytes extends ByteConversionSink {
  _BoundedBytes(this.maximum);
  final int maximum;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  @override
  void add(List<int> chunk) {
    _limit(_builder.length + chunk.length, maximum);
    _builder.add(chunk);
  }

  @override
  void close() {}
  Uint8List takeBytes() => _builder.takeBytes();
}

// Bound parser recursion and token/object allocation before jsonDecode. String
// contents (notably base64) are scanned without counting punctuation inside them.
void _guardJson(String text) {
  var depth = 0;
  var tokens = 0;
  var quoted = false;
  var escaped = false;
  for (final unit in text.codeUnits) {
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (unit == 92) {
        escaped = true;
      } else if (unit == 34) {
        quoted = false;
      }
    } else if (unit == 34) {
      quoted = true;
      tokens++;
    } else if (unit == 91 || unit == 123) {
      depth++;
      tokens++;
      _limit(depth, 32);
    } else if (unit == 93 || unit == 125) {
      depth--;
    } else if (unit == 44 || unit == 58) {
      tokens++;
    }
    _limit(tokens, BackupService.maxJsonTokens);
  }
}

void _validateRows(_Tables tables) {
  var tableBytes = 0;
  _limit(tables['attachments']!.length, BackupService.maxAttachments);
  var attachmentBytes = 0;
  final ruleKeys = <String>{};
  final incomeSourceNames = <String>{};
  final changeMonths = <String>{};
  final outcomeMonths = <String>{};
  final outcomeEntries = <String>{};
  final tagNames = <String>{};
  final entryTagPairs = <String>{};
  final budgetKeys = <String>{};
  final closeKeys = <String>{};
  for (final entry in _schema.entries) {
    for (final row in tables[entry.key]!) {
      _require(_sameKeys(row.keys, entry.value.map((c) => c.name)));
      for (final column in entry.value) {
        final value = row[column.name];
        if (value == null) {
          _require(column.nullable);
          continue;
        }
        switch (column.type) {
          case 's':
            _require(value is String);
            final text = value as String;
            final encoded = utf8.encode(text);
            _require(utf8.decode(encoded) == text && !text.contains('\u0000'));
            _limit(encoded.length, BackupService.maxTextBytes);
            if (column.name == 'id' ||
                column.name == 'key' ||
                column.name.endsWith('_id')) {
              _require(text.trim().isNotEmpty);
            }
          case 'i':
            _require(value is int);
          case 'b':
            _require(value is bool);
        }
        if (column.name.endsWith('_json')) {
          final text = value as String;
          _guardJson(text);
          jsonDecode(text);
        }
        if (column.name == 'date' ||
            column.name == 'opening_date' ||
            column.name == 'period_start' ||
            column.name == 'period_end') {
          _require(LocalDate.tryParse(value as String) != null);
        }
        if (column.name == 'created_at' ||
            column.name == 'updated_at' ||
            column.name == 'committed_at' ||
            column.name == 'undone_at') {
          _require(_utc(value as String) != null);
        }
      }
      if (row.containsKey('updated_at')) {
        _require(
          !_utc(row['updated_at']! as String)!
              .isBefore(_utc(row['created_at']! as String)!),
        );
      }
      tableBytes += utf8.encode(jsonEncode(row)).length;
      _limit(tableBytes, BackupService.maxTableBytes);
      if (entry.key == 'accounts') {
        if (row['number_last4'] != null) {
          _require(_matches(r'^[0-9]{4}$', row['number_last4']! as String));
        }
        _require(const {'statement', 'manual'}.contains(row['tracking']));
      }
      if (entry.key == 'bank_profiles') {
        _require((row['name']! as String).trim().isNotEmpty);
        _require(const {'bank', 'creditCard'}.contains(row['statement_type']));
        _require(const {'csv', 'xlsx', 'pdf'}.contains(row['source_format']));
        _require(const {'manual', 'ai'}.contains(row['origin']));
      }
      if (entry.key == 'attachments') {
        final size = row['size_bytes']! as int;
        _require(size >= 0);
        _limit(size, BackupService.maxAttachmentBytes);
        attachmentBytes += size;
        _limit(attachmentBytes, BackupService.maxTotalAttachmentBytes);
        _require(_matches(r'^[0-9a-f]{32}$', row['file_id']! as String));
        _require(_matches(r'^[0-9a-f]{64}$', row['sha256']! as String));
        final name = row['display_name']! as String;
        _require(
          name.trim().isNotEmpty && !name.contains('/') && !name.contains('\\'),
        );
        _require((row['media_type']! as String).trim().isNotEmpty);
      }
      if (entry.key == 'import_batches') {
        _require(_matches(r'^[0-9a-f]{64}$', row['file_hash']! as String));
        if (row['period_start'] != null && row['period_end'] != null) {
          _require(
            (row['period_start']! as String).compareTo(
                  row['period_end']! as String,
                ) <=
                0,
          );
        }
        _require(const {'bank', 'creditCard'}.contains(row['statement_type']));
        final status = row['status']! as String;
        final reconcileStatus = row['reconcile_status']! as String;
        final committedRaw = row['committed_at'] as String?;
        final undoneRaw = row['undone_at'] as String?;
        _require(const {'staged', 'committed', 'undone'}.contains(status));
        _require(
          const {
            'pending',
            'reconciled',
            'acceptedIncomplete',
          }.contains(reconcileStatus),
        );
        switch (status) {
          case 'staged':
            _require(
              committedRaw == null &&
                  undoneRaw == null &&
                  reconcileStatus == 'pending',
            );
          case 'committed':
            _require(
              committedRaw != null &&
                  undoneRaw == null &&
                  reconcileStatus != 'pending',
            );
          case 'undone':
            _require(committedRaw != null && undoneRaw != null);
        }
        final created = _utc(row['created_at']! as String)!;
        final committed = committedRaw == null ? null : _utc(committedRaw)!;
        if (committed != null) {
          _require(!committed.isBefore(created));
        }
        if (undoneRaw != null) {
          final undone = _utc(undoneRaw)!;
          _require(committed != null && !undone.isBefore(committed));
        }
      }
      if (entry.key == 'ledger_entries') {
        _require(const {'manual', 'import', 'derived'}.contains(row['source']));
        _require(
          (row['source'] == 'manual') == (row['import_batch_id'] == null),
        );
        _require(row['income_source_id'] == null || row['kind'] == 'income');
        _require(row['rule_id'] == null || row['source'] == 'import');
      }
      if (entry.key == 'income_sources') {
        _require((row['name']! as String).trim().isNotEmpty);
        _require(_incomeSourceTypes.contains(row['type']));
        _require(incomeSourceNames.add(_key([row['owner_id'], row['name']])));
      }
      if (entry.key == 'rules') {
        _validateRuleRow(row);
        _require(
          ruleKeys.add(
            _key([row['owner_id'], row['source'], row['condition_key']]),
          ),
        );
      }
      if (entry.key == 'import_rows') {
        _require(
          row['ledger_entry_id'] == null || row['matched_entry_id'] == null,
        );
      }
      if (entry.key == 'recurring_schedules') {
        _validateScheduleRow(row);
      }
      if (entry.key == 'schedule_changes') {
        _require(_isMonth(row['effective_month']! as String));
        _require((row['amount_paise']! as int) > 0);
        _require(
          changeMonths.add(_key([row['schedule_id'], row['effective_month']])),
        );
      }
      if (entry.key == 'expected_entries') {
        _require(_isMonth(row['month']! as String));
        _require(const {'matched', 'skipped'}.contains(row['status']));
        final entryId = row['ledger_entry_id'] as String?;
        _require((row['status'] == 'matched') == (entryId != null));
        _require(outcomeMonths.add(_key([row['schedule_id'], row['month']])));
        // One ledger entry serves at most one schedule-month.
        if (entryId != null) _require(outcomeEntries.add(entryId));
      }
      if (entry.key == 'tags') _validateTagRow(row, tagNames);
      if (entry.key == 'entry_tags') _validateEntryTagRow(row, entryTagPairs);
      _validateBudgetRow(entry.key, row, budgetKeys);
      _validateCloseRow(entry.key, row, closeKeys);
      if (entry.key == 'app_settings') {
        _require((row['key']! as String).trim().isNotEmpty);
        final value = jsonDecode(row['value_json']! as String);
        if (row['key'] == 'financialYearStartMonth') {
          _require(value is int && value >= 1 && value <= 12);
        }
      }
      _validateImportJson(entry.key, row);
    }
  }
}

const _incomeSourceTypes = {
  'salary',
  'bonus',
  'interest',
  'dividend',
  'rent',
  'freelance',
  'business',
  'other',
};

const _scheduleTypes = {
  'sip',
  'salary',
  'income',
  'emi',
  'rent',
  'insurance',
  'subscription',
  'other',
};

// `YYYY-MM` with month 01-12, as the SQL month checks.
bool _isMonth(String value) => _matches(r'^[0-9]{4}-(0[1-9]|1[0-2])$', value);

// Mirrors the `recurring_schedules` SQL checks; the amount history is checked
// against the schedule in the business rules.
void _validateScheduleRow(_Row row) {
  final type = row['type']! as String;
  final day = row['day_of_month']! as int;
  final matchKey = row['match_key'] as String?;
  final tolerance = row['amount_tolerance_bp']! as int;
  final start = row['start_month']! as String;
  final end = row['end_month'] as String?;
  final counter = row['counter_account_id'];
  final incomeType = type == 'salary' || type == 'income';
  _require(_scheduleTypes.contains(type));
  _require((row['name']! as String).trim().isNotEmpty);
  _require(day >= 1 && day <= 31);
  if (matchKey != null) {
    // One spelling in the database: already a payee key.
    _require(matchKey.isNotEmpty && matchKey == normalizePayee(matchKey));
  }
  _require(tolerance >= 0 && tolerance <= 10000);
  _require(_isMonth(start));
  if (end != null) {
    _require(_isMonth(end) && end.compareTo(start) >= 0);
  }
  _require(!incomeType || matchKey != null);
  _require((type == 'emi') == (counter != null));
  _require(counter == null || counter != row['account_id']);
  _require(row['income_source_id'] == null || incomeType);
  _require(row['holding_id'] == null || type == 'sip');
}

// Unambiguous composite key for uniqueness checks (JSON escapes separators).
String _key(List<Object?> parts) => jsonEncode(parts);

// The JSON columns must decode with the current rule codec, build a valid
// `Rule`, and carry the condition key that `Rule` recomputes from them.
void _validateRuleRow(_Row row) {
  final id = row['id']! as String;
  final name = row['name']! as String;
  final source = row['source']! as String;
  final priority = row['priority']! as int;
  _require(name.trim().isNotEmpty);
  _require(const {'manual', 'learned', 'builtin'}.contains(source));
  _require(priority >= -1000 && priority <= 1000);
  _require((source == 'builtin') == id.startsWith('builtin.'));
  final conditionKey = row['condition_key']! as String;
  _require(conditionKey.isNotEmpty);
  final Rule rule;
  try {
    rule = Rule(
      id: id,
      name: name,
      source: RuleSource.values.byName(source),
      priority: priority,
      enabled: row['enabled']! as bool,
      conditions: decodeConditions(
        _object(jsonDecode(row['conditions_json']! as String)),
      ),
      actions: decodeActions(
        _object(jsonDecode(row['actions_json']! as String)),
      ),
    );
  } on BackupException {
    rethrow;
  } catch (_) {
    // Codec and constructor errors carry codes, never rule text; still, the
    // backup reports only its own category.
    _fail(BackupError.invalidData);
  }
  _require(rule.conditionKey == conditionKey);
}

bool _matches(String pattern, String value) {
  final match = RegExp(pattern).firstMatch(value);
  return match != null && match.end == value.length;
}

DateTime? _utc(String value) {
  if (!_matches(
    r'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}([0-9]{3})?Z$',
    value,
  )) {
    return null;
  }
  final parsed = DateTime.tryParse(value);
  return parsed != null && parsed.isUtc && parsed.toIso8601String() == value
      ? parsed
      : null;
}

void _verifyAttachment(_Row row, Uint8List bytes) {
  _limit(bytes.length, BackupService.maxAttachmentBytes);
  _require(
    bytes.length == row['size_bytes'] &&
        crypto.sha256.convert(bytes).toString() == row['sha256'],
  );
}

// A distinct runtime type avoids Drift's debug warning for an independent
// database of the same class. Never change global Drift logging options.
final class _StagingDatabase extends AppDatabase {
  _StagingDatabase() : super(NativeDatabase.memory());
}

Future<void> _validateStaging(_Payload payload) async {
  final staging = _StagingDatabase();
  try {
    // The staging DB's onCreate seeds the default profile; clear it so the backup's own rows are the only ones.
    await _replace(staging, payload.tables, deleteExisting: true);
    await _businessRules(staging);
  } on BackupException {
    rethrow;
  } catch (_) {
    // Constraints and SQL errors can contain private row values. Never expose.
    _fail(BackupError.invalidData);
  } finally {
    await staging.close();
  }
}

Future<void> _replace(
  AppDatabase db,
  _Tables tables, {
  required bool deleteExisting,
  bool clearPriceCacheSettings = false,
}) async {
  await _checkSchema(db); // Open first: beforeOpen must run before BEGIN.
  await db.transaction(() async {
    // Required for the import_rows -> ledger_entries -> import_batches cycle,
    // self-referencing originals and arbitrary ID ordering. Never disable FKs.
    await db.customStatement('PRAGMA defer_foreign_keys = ON');
    if (deleteExisting) {
      for (final name in _excludedTables) {
        await db.customUpdate(
          'DELETE FROM "$name"',
          updates: db.allTables.where((t) => t.actualTableName == name).toSet(),
        );
      }
      for (final name in _schema.keys.toList().reversed) {
        await db.customUpdate(
          'DELETE FROM "$name"',
          updates: db.allTables.where((t) => t.actualTableName == name).toSet(),
        );
      }
    }
    for (final entry in _schema.entries) {
      final columns = entry.value;
      final sql =
          'INSERT INTO "${entry.key}" '
          '(${columns.map((c) => '"${c.name}"').join(',')}) VALUES '
          '(${List.filled(columns.length, '?').join(',')})';
      // Batch is bounded by the global and per-table row limits.
      await db.batch((batch) {
        for (final row in tables[entry.key]!) {
          batch.customStatement(sql, [
            for (final c in columns)
              c.type == 'b' ? (row[c.name] == true ? 1 : 0) : row[c.name],
          ]);
        }
      });
    }
    if (clearPriceCacheSettings) {
      // Re-downloadable price-refresh state (`prices.*`) resets with `prices`.
      await db.customUpdate(
        'DELETE FROM "app_settings" WHERE substr("key", 1, 7) = \'prices.\'',
        updates: {db.appSettings},
      );
    }
    _require((await db.customSelect('PRAGMA foreign_key_check').get()).isEmpty);
    db.markTablesUpdated(db.allTables);
    // Keep defer_foreign_keys ON until COMMIT; switching it off could mask a
    // deferred violation. SQLite resets it on commit/rollback.
  });
}

Future<void> _businessRules(AppDatabase db) async {
  final accounts = {
    for (final row in await db.select(db.accounts).get()) row.id: row,
  };
  final categories = {
    for (final row in await db.select(db.categories).get()) row.id: row,
  };
  // Two levels only, and a child shares its parent's type.
  for (final category in categories.values) {
    final parent = category.parentId == null
        ? null
        : categories[category.parentId!];
    if (category.parentId != null) {
      _require(
        parent != null &&
            parent.parentId == null &&
            parent.type == category.type,
      );
    }
  }
  final incomeSources = {
    for (final row in await db.select(db.incomeSources).get()) row.id: row,
  };
  final rules = {
    for (final row in await db.select(db.rules).get()) row.id: row,
  };
  // A rule's targets must exist; archived ones only make the rule inapplicable.
  for (final rule in rules.values) {
    final actions = decodeActions(_object(jsonDecode(rule.actionsJson)));
    if (actions.categoryId != null) {
      _require(categories.containsKey(actions.categoryId));
    }
    if (actions.incomeSourceId != null) {
      _require(incomeSources.containsKey(actions.incomeSourceId));
    }
    final counterAccountId = actions.movementHint?.counterAccountId;
    if (counterAccountId != null) {
      _require(accounts.containsKey(counterAccountId));
    }
  }
  final entries = await db.select(db.ledgerEntries).get();
  final originals = {for (final row in entries) row.id: row};
  final movements = <String, List<LedgerRow>>{};
  final refunds = <String, BigInt>{};
  final imports = {
    for (final row in await db.select(db.importBatches).get()) row.id: row,
  };
  for (final row in entries) {
    final account = accounts[row.accountId]!;
    _require(row.date.compareTo(account.openingDate) >= 0);
    if (row.ruleId != null) {
      _require(rules.containsKey(row.ruleId) && row.source == 'import');
    }
    if (row.incomeSourceId != null) {
      _require(
        incomeSources.containsKey(row.incomeSourceId) && row.kind == 'income',
      );
    }
    // Historical rows may refer to accounts/categories archived AFTER posting.
    // Do not apply the repository's "no new entries on archived" check here.
    if (row.linkGroupId != null) {
      (movements[row.linkGroupId!] ??= []).add(row);
    }
    final originalId = row.originalTransactionId;
    if (originalId != null) {
      _require(row.kind == 'refund' || row.kind == 'reimbursement');
      final original = originals[originalId]!;
      _require(
        original.kind == 'expense' &&
            original.direction == 'debit' &&
            row.date.compareTo(original.date) >= 0,
      );
      if (row.kind == 'refund') {
        refunds[originalId] =
            (refunds[originalId] ?? BigInt.zero) + BigInt.from(row.amountPaise);
      }
    }
    if (row.source == 'import') {
      _require(
        row.importBatchId != null &&
            imports[row.importBatchId]!.accountId == row.accountId,
      );
    } else if (row.source == 'derived') {
      _require(row.importBatchId != null && row.linkGroupId != null);
    }
    // Imported and derived entries exist only for a committed batch: the
    // commit inserts them and undo deletes them.
    if (row.source == 'import' || row.source == 'derived') {
      _require(imports[row.importBatchId]!.status == 'committed');
    }
    if (row.kind == 'investment') {
      _require(const {'bank', 'cash', 'wallet'}.contains(account.type));
    }
    if (row.categoryId != null) {
      final categoryType = categories[row.categoryId]!.type;
      switch (row.kind) {
        case 'expense' || 'refund' || 'reimbursement':
          _require(categoryType == 'expense');
        case 'income':
          _require(categoryType == 'income');
      }
    }
  }
  _require(
    (await db.select(db.profiles).get()).any((p) => p.id == defaultProfileId),
  );
  for (final entry in refunds.entries) {
    _require(entry.value <= BigInt.from(originals[entry.key]!.amountPaise));
  }
  for (final link in await db.select(db.movementLinks).get()) {
    final legs = movements[link.id] ?? [];
    _require(legs.length == 2);
    final debit = legs.where((r) => r.direction == 'debit').toList();
    final credit = legs.where((r) => r.direction == 'credit').toList();
    _require(debit.length == 1 && credit.length == 1);
    final a = debit.single;
    final b = credit.single;
    _require(
      a.kind == link.kind &&
          b.kind == link.kind &&
          a.amountPaise == b.amountPaise &&
          LocalDate.parse(a.date)
                  .differenceInDays(LocalDate.parse(b.date))
                  .abs() <=
              7 &&
          a.accountId != b.accountId,
    );
    if (a.source == 'derived') {
      _require(b.source == 'import' && b.importBatchId == a.importBatchId);
    }
    if (b.source == 'derived') {
      _require(a.source == 'import' && a.importBatchId == b.importBatchId);
    }
    final fromType = accounts[a.accountId]!.type;
    final toType = accounts[b.accountId]!.type;
    if (link.kind == 'cardPayment') {
      _require(
        const {'bank', 'cash', 'wallet'}.contains(fromType) &&
            toType == 'creditCard',
      );
    } else {
      _require(fromType != 'creditCard' && toType != 'creditCard');
    }
  }
  // A committed batch's account is statement-tracked (D-044); staged and
  // undone batches impose nothing.
  for (final batch in imports.values) {
    if (batch.status == 'committed') {
      _require(accounts[batch.accountId]!.tracking == 'statement');
    }
  }
  for (final row in await db.select(db.importRows).get()) {
    if (row.ledgerEntryId != null) {
      _require(originals[row.ledgerEntryId]!.importBatchId == row.batchId);
    }
    if (row.matchedEntryId != null) {
      _require(originals[row.matchedEntryId]!.importBatchId != row.batchId);
      // Undo releases every claim of its rows (D-041).
      _require(imports[row.batchId]!.status != 'undone');
    }
  }
  // Each schedule with its amount history must build a valid domain schedule:
  // at least one change, the earliest at start_month, none after end_month.
  final changes = <String, List<ScheduleChangeRow>>{};
  for (final row in await db.select(db.scheduleChanges).get()) {
    (changes[row.scheduleId] ??= []).add(row);
  }
  final schedules = <String, RecurringSchedule>{};
  for (final row in await db.select(db.recurringSchedules).get()) {
    _require(accounts.containsKey(row.accountId));
    if (row.counterAccountId != null) {
      _require(accounts.containsKey(row.counterAccountId));
    }
    if (row.categoryId != null) {
      _require(categories.containsKey(row.categoryId));
    }
    if (row.incomeSourceId != null) {
      _require(incomeSources.containsKey(row.incomeSourceId));
    }
    final RecurringSchedule schedule;
    try {
      schedule = RecurringSchedule(
        id: row.id,
        name: row.name,
        type: ScheduleType.values.byName(row.type),
        dayOfMonth: row.dayOfMonth,
        accountId: row.accountId,
        counterAccountId: row.counterAccountId,
        categoryId: row.categoryId,
        incomeSourceId: row.incomeSourceId,
        holdingId: row.holdingId,
        matchKey: row.matchKey,
        amountToleranceBp: row.amountToleranceBp,
        startMonth: YearMonth.parse(row.startMonth),
        endMonth: row.endMonth == null ? null : YearMonth.parse(row.endMonth!),
        active: row.active,
        changes: [
          for (final change in changes[row.id] ?? const <ScheduleChangeRow>[])
            ScheduleChange(
              effectiveMonth: YearMonth.parse(change.effectiveMonth),
              amount: Money(change.amountPaise),
            ),
        ],
      );
    } on BackupException {
      rethrow;
    } catch (_) {
      // Constructor errors are fixed texts; the backup still reports only its
      // own category.
      _fail(BackupError.invalidData);
    }
    _require(schedule.matchKey == row.matchKey);
    schedules[row.id] = schedule;
  }
  // A matched outcome's entry is the schedule's own money movement: on its
  // account, in its direction, not a derived leg (the rule
  // `RecurringRepository._checkMatchEntry` enforces), and not from a staged
  // or undone import.
  for (final row in await db.select(db.expectedEntries).get()) {
    final schedule = schedules[row.scheduleId];
    _require(schedule != null);
    // Every outcome lies within the schedule's months; `active` is not part of
    // the rule because pausing keeps history.
    _require(schedule!.coversMonth(YearMonth.parse(row.month)));
    if (row.ledgerEntryId == null) continue;
    final matched = originals[row.ledgerEntryId];
    _require(
      matched != null &&
          matched.source != 'derived' &&
          matched.accountId == schedule.accountId &&
          matched.direction == schedule.direction.name,
    );
    // A linked entry matches only the EMI schedule of its other leg's account
    // (NA-1, D-058 f; the rule `RecurringService.confirmMatch` enforces).
    if (matched!.linkGroupId != null) {
      final legs = movements[matched.linkGroupId];
      _require(legs != null);
      final others = legs!.where((e) => e.id != matched.id).toList();
      _require(
        matched.kind == TransactionKind.transfer.name &&
            schedule.type == ScheduleType.emi &&
            others.length == 1 &&
            others.single.accountId == schedule.counterAccountId,
      );
    }
    // Already implied by the ledger rule above; kept as a second safeguard.
    if (matched.importBatchId != null) {
      _require(imports[matched.importBatchId]!.status == 'committed');
    }
  }
  await _tagBusinessRules(db);
  await _importBusinessRules(db);
  await _investmentBusinessRules(db);
  await _budgetBusinessRules(db);
}
