part of '../backup_service.dart';

// Restore rules of `tags` and `entry_tags` (D-040, TASK-062). They mirror the
// SQL constraints and `normalizeTagName` / `tagNameKey`.

/// A tag name must already be in its one stored spelling, and unique per
/// owner ignoring ASCII case (SQLite `NOCASE`). The name never reaches an error.
void _validateTagRow(_Row row, Set<String> tagNames) {
  final name = row['name']! as String;
  final String normalized;
  try {
    normalized = normalizeTagName(name);
  } on ArgumentError {
    _fail(BackupError.invalidData);
  }
  _require(normalized == name);
  _require(tagNames.add(_key([row['owner_id'], tagNameKey(name)])));
}

/// One link per (entry, tag) pair.
void _validateEntryTagRow(_Row row, Set<String> pairs) {
  _require(pairs.add(_key([row['entry_id'], row['tag_id']])));
}

/// A link's tag and entry belong to the same profile. Dangling ids are already
/// rejected by `PRAGMA foreign_key_check`.
Future<void> _tagBusinessRules(AppDatabase db) async {
  final crossOwner = await db
      .customSelect(
        'SELECT 1 FROM entry_tags et '
        'JOIN tags t ON t.id = et.tag_id '
        'JOIN ledger_entries e ON e.id = et.entry_id '
        'WHERE t.owner_id != e.owner_id LIMIT 1',
      )
      .get();
  _require(crossOwner.isEmpty);
}
