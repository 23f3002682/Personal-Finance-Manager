import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../personal/data/change_log_writer.dart';
import '../domain/bank_profile.dart';

/// Persistence and lookup boundary for reusable [BankProfile] records.
final class BankProfileRepository {
  /// Creates a [BankProfileRepository] backed by [db].
  BankProfileRepository(this.db, {required this.clock, required this.ids});

  final AppDatabase db;
  final Clock clock;
  final IdGenerator ids;

  /// Creates and persists a new [BankProfile].
  Future<BankProfile> create({
    required String name,
    String institution = '',
    required StatementType statementType,
    required SourceFormat sourceFormat,
    CsvMapping? csvMapping,
    PdfLayout? pdfLayout,
    String signature = '',
    ProfileOrigin origin = ProfileOrigin.manual,
  }) => db.transaction(() async {
    final now = clock.nowUtc();
    final profile = BankProfile(
      id: ids.newId(),
      name: name,
      institution: institution,
      statementType: statementType,
      sourceFormat: sourceFormat,
      csvMapping: csvMapping,
      pdfLayout: pdfLayout,
      signature: signature,
      origin: origin,
      archived: false,
      createdAt: now,
      updatedAt: now,
    );
    try {
      await db
          .into(db.bankProfiles)
          .insert(
            BankProfilesCompanion.insert(
              id: profile.id,
              name: profile.name,
              institution: Value(profile.institution),
              statementType: profile.statementType.wire,
              sourceFormat: profile.sourceFormat.wire,
              configJson: Value(profile.configJson),
              signature: Value(profile.signature),
              origin: Value(profile.origin.wire),
              archived: const Value(false),
              createdAt: profile.createdAt.toIso8601String(),
              updatedAt: profile.updatedAt.toIso8601String(),
            ),
          );
    } on SqliteException catch (e) {
      if (_isUniqueViolation(e)) {
        throw StateError('A profile with this name already exists.');
      }
      rethrow;
    }
    return profile;
  });

  /// Updates mutable fields of an existing [BankProfile] and audits the change.
  Future<BankProfile> update(
    String id, {
    String? name,
    String? institution,
    CsvMapping? csvMapping,
    PdfLayout? pdfLayout,
    String? signature,
  }) => db.transaction(() async {
    final old = await (db.select(
      db.bankProfiles,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (old == null) {
      throw StateError('Bank profile $id not found.');
    }
    final current = _fromRow(old);
    if (current.sourceFormat == SourceFormat.pdf && csvMapping != null) {
      throw ArgumentError('Cannot set csvMapping on a pdf profile.');
    }
    if (current.sourceFormat != SourceFormat.pdf && pdfLayout != null) {
      throw ArgumentError(
        'Cannot set pdfLayout on a ${current.sourceFormat.wire} profile.',
      );
    }

    final updated = BankProfile(
      id: current.id,
      name: name ?? current.name,
      institution: institution ?? current.institution,
      statementType: current.statementType,
      sourceFormat: current.sourceFormat,
      csvMapping: csvMapping ?? current.csvMapping,
      pdfLayout: pdfLayout ?? current.pdfLayout,
      signature: signature ?? current.signature,
      origin: current.origin,
      archived: current.archived,
      createdAt: current.createdAt,
      updatedAt: clock.nowUtc(),
    );

    await writeChangeLog(
      db,
      clock: clock,
      ids: ids,
      entityType: 'bank_profile',
      entityId: id,
      action: 'edit',
      previous: old.toJson(),
    );
    try {
      await (db.update(db.bankProfiles)..where((t) => t.id.equals(id))).write(
        BankProfilesCompanion(
          name: Value(updated.name),
          institution: Value(updated.institution),
          configJson: Value(updated.configJson),
          signature: Value(updated.signature),
          updatedAt: Value(updated.updatedAt.toIso8601String()),
        ),
      );
    } on SqliteException catch (e) {
      if (_isUniqueViolation(e)) {
        throw StateError('A profile with this name already exists.');
      }
      rethrow;
    }
    return updated;
  });

  /// Archives an existing [BankProfile] and audits the change.
  Future<void> archive(String id) => db.transaction(() async {
    final old = await (db.select(
      db.bankProfiles,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (old == null) {
      throw StateError('Bank profile $id not found.');
    }
    if (old.archived) return;
    await writeChangeLog(
      db,
      clock: clock,
      ids: ids,
      entityType: 'bank_profile',
      entityId: id,
      action: 'archive',
      previous: old.toJson(),
    );
    await (db.update(db.bankProfiles)..where((t) => t.id.equals(id))).write(
      BankProfilesCompanion(
        archived: const Value(true),
        updatedAt: Value(clock.nowUtc().toIso8601String()),
      ),
    );
  });

  /// Lists all non-archived profiles ordered by name.
  Future<List<BankProfile>> listActive() async {
    final rows =
        await (db.select(db.bankProfiles)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    t.archived.equals(false),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(_fromRow).toList();
  }

  /// Returns the profile with [id], or `null` if it does not exist.
  Future<BankProfile?> byId(String id) async {
    final row = await (db.select(
      db.bankProfiles,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  /// Lists active profiles matching [signature] using the signature index.
  Future<List<BankProfile>> bySignature(String signature) async {
    final rows =
        await (db.select(db.bankProfiles)
              ..where(
                (t) =>
                    t.ownerId.equals(defaultProfileId) &
                    t.signature.equals(signature) &
                    t.archived.equals(false),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.name),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(_fromRow).toList();
  }

  BankProfile _fromRow(BankProfileRow row) {
    try {
      final statementType = _byWire(
        StatementType.values,
        row.statementType,
        (v) => v.wire,
      );
      final sourceFormat = _byWire(
        SourceFormat.values,
        row.sourceFormat,
        (v) => v.wire,
      );
      final origin = _byWire(ProfileOrigin.values, row.origin, (v) => v.wire);
      final (:csvMapping, :pdfLayout) = decodeProfileConfig(
        row.configJson,
        sourceFormat: sourceFormat,
      );
      return BankProfile(
        id: row.id,
        name: row.name,
        institution: row.institution,
        statementType: statementType,
        sourceFormat: sourceFormat,
        csvMapping: csvMapping,
        pdfLayout: pdfLayout,
        signature: row.signature,
        origin: origin,
        archived: row.archived,
        createdAt: DateTime.parse(row.createdAt),
        updatedAt: DateTime.parse(row.updatedAt),
      );
    } on Object {
      throw FormatException(
        'Bank profile ${row.id} has an invalid configuration.',
      );
    }
  }
}

T _byWire<T>(List<T> values, String wire, String Function(T) getWire) {
  for (final value in values) {
    if (getWire(value) == wire) return value;
  }
  throw FormatException('Invalid wire value: $wire');
}

bool _isUniqueViolation(SqliteException e) =>
    e.extendedResultCode == 2067 ||
    (e.resultCode == 19 && e.message.contains('UNIQUE'));
