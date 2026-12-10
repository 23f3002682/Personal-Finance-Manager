import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../domain/tag.dart';

/// Persistence boundary for user tags (D-040) of the default profile.
///
/// Tag writes touch only `tags` and `entry_tags`: never the ledger entry
/// itself (no `updated_at`, `reviewed` or `rule_id` change) and never
/// `change_logs`. Error texts are fixed and never carry tag or entry data.
final class TagRepository {
  /// Creates a [TagRepository] backed by [db].
  TagRepository(this.db, {required this.ids});

  final AppDatabase db;
  final IdGenerator ids;

  /// Default-profile tags ordered by `name COLLATE NOCASE`, then `name`, then `id`;
  /// archived ones only when [includeArchived] is true.
  Future<List<Tag>> list({bool includeArchived = true}) async {
    final rows =
        await (db.select(db.tags)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    (includeArchived
                        ? const Constant(true)
                        : t.archived.equals(false)),
              )
              ..orderBy(_tagOrder))
            .get();
    return rows.map(_fromRow).toList();
  }

  /// The tag with [id] (any owner), or null.
  Future<Tag?> byId(String id) async {
    final row = await (db.select(
      db.tags,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  /// Creates an unarchived default-profile tag with `ids.newId()`.
  Future<Tag> create(String name) => db.transaction(() async {
    final normalized = normalizeTagName(name);
    await _requireNameFree(defaultProfileId, normalized, exceptId: null);
    final tag = Tag(id: ids.newId(), name: normalized);
    await _guardUnique(
      () => db
          .into(db.tags)
          .insert(TagsCompanion.insert(id: tag.id, name: tag.name)),
    );
    return tag;
  });

  /// Renames [id]; keeps `archived`.
  Future<Tag> rename(String id, String name) => db.transaction(() async {
    final old = await _requireTag(id);
    final tag = Tag(id: id, name: name, archived: old.archived);
    await _requireNameFree(old.ownerId, tag.name, exceptId: id);
    await _guardUnique(
      () => (db.update(db.tags)..where((t) => t.id.equals(id))).write(
        TagsCompanion(name: Value(tag.name)),
      ),
    );
    return tag;
  });

  /// Archives or unarchives [id]. Links stay.
  Future<void> setArchived(String id, bool archived) =>
      db.transaction(() async {
        await _requireTag(id);
        await (db.update(db.tags)..where((t) => t.id.equals(id))).write(
          TagsCompanion(archived: Value(archived)),
        );
      });

  /// Number of entries carrying [id].
  Future<int> usageCount(String id) => db.transaction(() async {
    await _requireTag(id);
    return _linkCount(id);
  });

  /// Deletes [id] and (by cascade) all its links; returns how many links were removed.
  Future<int> delete(String id) => db.transaction(() async {
    await _requireTag(id);
    final removed = await _linkCount(id);
    await (db.delete(db.tags)..where((t) => t.id.equals(id))).go();
    return removed;
  });

  /// Tags on [entryId], ordered like [list] (archived ones included).
  Future<List<Tag>> tagsForEntry(String entryId) => db.transaction(() async {
    await _requireEntry(entryId);
    final found = await _tagsOfEntries([entryId]);
    return found[entryId] ?? <Tag>[];
  });

  /// Tags for many entries at once (for lists). Every requested id is a key;
  /// an entry with no tags, or an unknown id, maps to an empty list. Queries
  /// in chunks of at most 500 ids. Read-only, no existence check.
  Future<Map<String, List<Tag>>> tagsForEntries(
    Iterable<String> entryIds,
  ) async {
    final unique = entryIds.toSet().toList();
    final result = <String, List<Tag>>{for (final id in unique) id: <Tag>[]};
    for (var start = 0; start < unique.length; start += _chunkSize) {
      final end = start + _chunkSize < unique.length
          ? start + _chunkSize
          : unique.length;
      final found = await _tagsOfEntries(unique.sublist(start, end));
      for (final entry in found.entries) {
        result[entry.key]!.addAll(entry.value);
      }
    }
    return result;
  }

  /// Makes [tagIds] exactly the entry's tag set (duplicates in the input are ignored).
  Future<void> setEntryTags(
    String entryId,
    Iterable<String> tagIds,
  ) => db.transaction(() async {
    final entry = await _requireEntry(entryId);
    final wanted = tagIds.toSet();
    final current = await _linkedTagIds(entryId);
    // Every check runs before the first write.
    for (final tagId in wanted) {
      final tag = await _requireTag(tagId);
      _checkLinkable(tag, entry, alreadyLinked: current.contains(tagId));
    }
    if (wanted.isEmpty) {
      await (db.delete(
        db.entryTags,
      )..where((t) => t.entryId.equals(entryId))).go();
      return;
    }
    await (db.delete(
      db.entryTags,
    )..where((t) => t.entryId.equals(entryId) & t.tagId.isNotIn(wanted))).go();
    for (final tagId in wanted.difference(current)) {
      await db
          .into(db.entryTags)
          .insert(EntryTagsCompanion.insert(entryId: entryId, tagId: tagId));
    }
  });

  /// Adds one tag; adding a tag the entry already has is a no-op.
  Future<void> addTag(String entryId, String tagId) => db.transaction(() async {
    final entry = await _requireEntry(entryId);
    final tag = await _requireTag(tagId);
    final current = await _linkedTagIds(entryId);
    final linked = current.contains(tagId);
    _checkLinkable(tag, entry, alreadyLinked: linked);
    if (linked) return;
    await db
        .into(db.entryTags)
        .insert(EntryTagsCompanion.insert(entryId: entryId, tagId: tagId));
  });

  /// Removes one tag; removing a tag the entry does not have is a no-op.
  Future<void> removeTag(String entryId, String tagId) =>
      db.transaction(() async {
        await _requireEntry(entryId);
        await (db.delete(db.entryTags)
              ..where((t) => t.entryId.equals(entryId) & t.tagId.equals(tagId)))
            .go();
      });

  static const _chunkSize = 500;

  static final List<OrderClauseGenerator<$TagsTable>> _tagOrder = [
    (t) => OrderingTerm.asc(t.name.collate(Collate.noCase)),
    (t) => OrderingTerm.asc(t.name),
    (t) => OrderingTerm.asc(t.id),
  ];

  Future<TagRow> _requireTag(String id) async {
    final row = await (db.select(
      db.tags,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw StateError('Tag not found.');
    return row;
  }

  Future<LedgerRow> _requireEntry(String id) async {
    final row = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw StateError('Entry not found.');
    return row;
  }

  /// Duplicate pre-check, ASCII case-insensitive like the SQL constraint.
  Future<void> _requireNameFree(
    String ownerId,
    String name, {
    required String? exceptId,
  }) async {
    final clash =
        await (db.select(db.tags)
              ..where(
                (t) =>
                    t.ownerId.equals(ownerId) &
                    t.name.collate(Collate.noCase).equals(name) &
                    (exceptId == null
                        ? const Constant(true)
                        : t.id.equals(exceptId).not()),
              )
              ..limit(1))
            .get();
    if (clash.isNotEmpty) {
      throw StateError('A tag with this name already exists.');
    }
  }

  void _checkLinkable(
    TagRow tag,
    LedgerRow entry, {
    required bool alreadyLinked,
  }) {
    if (tag.ownerId != entry.ownerId) {
      throw StateError('Tag belongs to another profile.');
    }
    if (tag.archived && !alreadyLinked) {
      throw StateError('Tag is archived.');
    }
  }

  Future<int> _linkCount(String tagId) async {
    final count = db.entryTags.entryId.count();
    final query = db.selectOnly(db.entryTags)
      ..addColumns([count])
      ..where(db.entryTags.tagId.equals(tagId));
    return (await query.getSingle()).read(count) ?? 0;
  }

  Future<Set<String>> _linkedTagIds(String entryId) async {
    final rows = await (db.select(
      db.entryTags,
    )..where((t) => t.entryId.equals(entryId))).get();
    return rows.map((r) => r.tagId).toSet();
  }

  /// Tags per entry id for one chunk; entries without tags are absent.
  Future<Map<String, List<Tag>>> _tagsOfEntries(List<String> entryIds) async {
    final query =
        db.select(db.tags).join([
            innerJoin(db.entryTags, db.entryTags.tagId.equalsExp(db.tags.id)),
          ])
          ..where(db.entryTags.entryId.isIn(entryIds))
          ..orderBy([
            OrderingTerm.asc(db.tags.name.collate(Collate.noCase)),
            OrderingTerm.asc(db.tags.name),
            OrderingTerm.asc(db.tags.id),
          ]);
    final found = <String, List<Tag>>{};
    for (final row in await query.get()) {
      final entryId = row.read(db.entryTags.entryId)!;
      found
          .putIfAbsent(entryId, () => <Tag>[])
          .add(_fromRow(row.readTable(db.tags)));
    }
    return found;
  }

  Tag _fromRow(TagRow row) =>
      Tag(id: row.id, name: row.name, archived: row.archived);
}

Future<T> _guardUnique<T>(Future<T> Function() write) async {
  try {
    return await write();
  } on SqliteException catch (e) {
    if (_isUniqueViolation(e)) {
      throw StateError('A tag with this name already exists.');
    }
    rethrow;
  }
}

bool _isUniqueViolation(SqliteException e) =>
    e.extendedResultCode == 2067 ||
    (e.resultCode == 19 && e.message.contains('UNIQUE'));
