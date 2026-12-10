import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../domain/income_source.dart';

/// Persistence boundary for [IncomeSource]s of the default profile.
///
/// Sources are archived, never deleted: the ledger foreign key has no delete
/// action.
final class IncomeSourceRepository {
  /// Creates an [IncomeSourceRepository] backed by [db].
  IncomeSourceRepository(this.db, {required this.ids});

  final AppDatabase db;
  final IdGenerator ids;

  /// Sources ordered by name, then id; archived ones only when
  /// [includeArchived] is true.
  Future<List<IncomeSource>> list({bool includeArchived = true}) async {
    final rows =
        await (db.select(db.incomeSources)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    (includeArchived
                        ? const Constant(true)
                        : t.archived.equals(false)),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(_fromRow).toList();
  }

  /// Returns the source with [id], or `null` if it does not exist.
  Future<IncomeSource?> byId(String id) async {
    final row = await (db.select(
      db.incomeSources,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  /// Creates an unarchived source. The name is trimmed and validated.
  Future<IncomeSource> create({
    required String name,
    required IncomeSourceType type,
  }) => db.transaction(() async {
    final source = IncomeSource(id: ids.newId(), name: name, type: type);
    await _guardUnique(
      () => db
          .into(db.incomeSources)
          .insert(
            IncomeSourcesCompanion.insert(
              id: source.id,
              name: source.name,
              type: source.type.name,
            ),
          ),
    );
    return source;
  });

  /// Replaces the name and type of the source [id].
  Future<IncomeSource> update(
    String id, {
    required String name,
    required IncomeSourceType type,
  }) => db.transaction(() async {
    final old = await _requireRow(id);
    final source = IncomeSource(
      id: id,
      name: name,
      type: type,
      archived: old.archived,
    );
    await _guardUnique(
      () => (db.update(db.incomeSources)..where((t) => t.id.equals(id))).write(
        IncomeSourcesCompanion(
          name: Value(source.name),
          type: Value(source.type.name),
        ),
      ),
    );
    return source;
  });

  /// Archives or unarchives the source [id].
  Future<void> setArchived(String id, bool archived) =>
      db.transaction(() async {
        await _requireRow(id);
        await (db.update(db.incomeSources)..where((t) => t.id.equals(id)))
            .write(IncomeSourcesCompanion(archived: Value(archived)));
      });

  Future<IncomeSourceRow> _requireRow(String id) async {
    final row = await (db.select(
      db.incomeSources,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw StateError('Income source $id not found.');
    return row;
  }

  IncomeSource _fromRow(IncomeSourceRow row) => IncomeSource(
    id: row.id,
    name: row.name,
    type: IncomeSourceType.values.byName(row.type),
    archived: row.archived,
  );
}

Future<T> _guardUnique<T>(Future<T> Function() write) async {
  try {
    return await write();
  } on SqliteException catch (e) {
    if (_isUniqueViolation(e)) {
      throw StateError('An income source with this name already exists.');
    }
    rethrow;
  }
}

bool _isUniqueViolation(SqliteException e) =>
    e.extendedResultCode == 2067 ||
    (e.resultCode == 19 && e.message.contains('UNIQUE'));
