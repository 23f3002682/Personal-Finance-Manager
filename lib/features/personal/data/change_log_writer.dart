import 'dart:convert';

import '../../../core/common/clock.dart';
import '../../../core/common/id_generator.dart';
import '../../../core/database/app_database.dart';

/// Appends one audit row; callers run it inside their own transaction.
Future<void> writeChangeLog(
  AppDatabase database, {
  required Clock clock,
  required IdGenerator ids,
  required String entityType,
  required String entityId,
  required String action,
  required Map<String, dynamic> previous,
}) async {
  await database
      .into(database.changeLogs)
      .insert(
        ChangeLogsCompanion.insert(
          id: ids.newId(),
          entityType: entityType,
          entityId: entityId,
          action: action,
          previousJson: jsonEncode(previous),
          createdAt: clock.nowUtc().toIso8601String(),
        ),
      );
}
