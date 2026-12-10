import 'package:drift/drift.dart';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';

/// What an `ai_insights` row holds.
enum AiInsightKind { monthlyReview }

/// Longest stored AI text, matching the `ai_insights` CHECK.
const int maxAiInsightTextLength = 16000;

final RegExp _hashPattern = RegExp(r'^[0-9a-f]{64}$');

/// One cached AI text (G-02); regenerable, never backed up (D-067 d).
final class AiInsightRecord {
  /// Creates a record.
  const AiInsightRecord({
    required this.id,
    required this.kind,
    required this.month,
    required this.inputHash,
    required this.promptVersion,
    required this.model,
    required this.textOrJson,
    required this.createdAt,
  });

  /// Row id.
  final String id;

  /// What the text is.
  final AiInsightKind kind;

  /// The month it is about; null for kinds without a month.
  final YearMonth? month;

  /// Fingerprint of the input it was made from.
  final String inputHash;

  /// The prompt version used.
  final String promptVersion;

  /// The model id used.
  final String model;

  /// The stored text or JSON.
  final String textOrJson;

  /// When it was stored (UTC).
  final DateTime createdAt;
}

/// Reads and replaces the profile's cached AI insights.
final class AiInsightRepository {
  /// Creates a repository over [db].
  AiInsightRepository(this.db, {required this.clock, required this.ids});

  /// The database.
  final AppDatabase db;

  /// Source of `created_at`.
  final Clock clock;

  /// Source of row ids.
  final IdGenerator ids;

  /// Deletes the owner's row for (kind, month) and inserts the new one, in one transaction.
  Future<AiInsightRecord> replace({
    required AiInsightKind kind,
    required YearMonth month,
    required String inputHash,
    required String promptVersion,
    required String model,
    required String textOrJson,
  }) async {
    if (!_hashPattern.hasMatch(inputHash)) {
      throw ArgumentError('inputHash must be 64 lower-case hex characters');
    }
    if (promptVersion.trim().isEmpty) {
      throw ArgumentError('promptVersion must not be blank');
    }
    if (model.trim().isEmpty) throw ArgumentError('model must not be blank');
    if (textOrJson.isEmpty || textOrJson.length > maxAiInsightTextLength) {
      throw ArgumentError('textOrJson length out of range');
    }
    final record = AiInsightRecord(
      id: ids.newId(),
      kind: kind,
      month: month,
      inputHash: inputHash,
      promptVersion: promptVersion,
      model: model,
      textOrJson: textOrJson,
      createdAt: clock.nowUtc(),
    );
    await db.transaction(() async {
      await (db.delete(db.aiInsights)..where(
            (t) =>
                t.ownerId.equals(defaultProfileId) &
                t.kind.equals(kind.name) &
                t.month.equals(month.toIso()),
          ))
          .go();
      await db
          .into(db.aiInsights)
          .insert(
            AiInsightsCompanion.insert(
              id: record.id,
              month: Value(month.toIso()),
              kind: kind.name,
              inputHash: inputHash,
              promptVersion: promptVersion,
              model: model,
              textOrJson: textOrJson,
              createdAt: record.createdAt.toIso8601String(),
            ),
          );
    });
    return record;
  }

  /// The owner's row for (kind, month), or null.
  Future<AiInsightRecord?> find(AiInsightKind kind, YearMonth month) async {
    final row =
        await (db.select(db.aiInsights)..where(
              (t) =>
                  t.ownerId.equals(defaultProfileId) &
                  t.kind.equals(kind.name) &
                  t.month.equals(month.toIso()),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    return AiInsightRecord(
      id: row.id,
      kind: AiInsightKind.values.byName(row.kind),
      month: row.month == null ? null : YearMonth.parse(row.month!),
      inputHash: row.inputHash,
      promptVersion: row.promptVersion,
      model: row.model,
      textOrJson: row.textOrJson,
      createdAt: DateTime.parse(row.createdAt),
    );
  }
}
