import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/files/encrypted_file_store.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:expense_manager/features/backup/backup_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_history.dart';

const _password = 'correct horse battery staple';

void main() {
  test(
    '5-year synthetic history round-trips within 40% of every backup limit',
    () async {
      final source = await _Side.create();
      final target = await _Side.create();
      addTearDown(source.close);
      addTearDown(target.close);

      final counts = await seedSyntheticHistory(source.db);

      final total = counts.values.fold<int>(0, (a, b) => a + b);
      expect(total, lessThanOrEqualTo(BackupService.maxRows * 0.4));
      for (final entry in counts.entries) {
        expect(
          entry.value,
          lessThanOrEqualTo(BackupService.maxRowsPerTable * 0.4),
          reason: entry.key,
        );
      }
      expect(counts['ledger_entries'], greaterThanOrEqualTo(15000));
      expect(counts['import_rows'], greaterThanOrEqualTo(12000));
      expect(counts['rules'], greaterThanOrEqualTo(6));
      expect(counts['income_sources'], 3);
      expect(counts['recurring_schedules'], 7);
      expect(counts['schedule_changes'], 9);
      expect(counts['expected_entries'], greaterThanOrEqualTo(100));
      expect(counts['tags'], 7);
      expect(counts['entry_tags'], greaterThanOrEqualTo(1000));
      expect(counts['budget_templates'], 5);
      expect(counts['budgets'], 60 * 4 + 9);
      expect(counts['networth_snapshots'], 3);
      expect(counts['instrument_categories'], 16);
      expect(counts['instruments'], 8);
      expect(counts['holdings'], 8);
      expect(counts['cas_batches'], 2);
      expect(counts['investment_txns'], greaterThanOrEqualTo(100));
      expect(counts['valuations'], 4);
      expect(counts['prices'], greaterThanOrEqualTo(60));

      final bytes = await source.service.export(passphrase: _password);
      final payloadBytes = bytes.length - BackupService.envelopeOverheadBytes;
      expect(
        payloadBytes,
        lessThanOrEqualTo(BackupService.maxPayloadBytes * 0.4),
      );

      await target.service.restore(bytes: bytes, passphrase: _password);

      for (final table in source.db.allTables) {
        final name = table.actualTableName;
        final targetRows = await _rows(target.db, name);
        if (name == 'prices') {
          // Re-downloadable cache: never exported, emptied by a restore.
          expect(targetRows, isEmpty, reason: 'prices after restore');
          continue;
        }
        final sourceRows = await _rows(source.db, name);
        // Compare serialized rows so a failure never dumps thousands of rows.
        expect(
          jsonEncode(targetRows) == jsonEncode(sourceRows),
          isTrue,
          reason: 'table $name differs after restore',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Future<List<Map<String, Object?>>> _rows(AppDatabase db, String table) async {
  final key = switch (table) {
    'app_settings' => '"key"',
    'schedule_changes' => '"schedule_id", "effective_month"',
    'prices' => '"instrument_id", "date"',
    'entry_tags' => '"entry_id", "tag_id"',
    'budget_templates' => '"category_id"',
    'budgets' => '"owner_id", "month", "category_id"',
    'networth_snapshots' => '"owner_id", "month"',
    _ => '"id"',
  };
  final rows = await db
      .customSelect('SELECT * FROM "$table" ORDER BY $key')
      .get();
  return rows.map((r) => Map<String, Object?>.from(r.data)).toList();
}

final class _Side {
  _Side(this.root, this.db, this.service);
  final Directory root;
  final AppDatabase db;
  final BackupService service;

  static Future<_Side> create() async {
    final root = await Directory.systemTemp.createTemp('backup-scale-');
    final db = AppDatabase(NativeDatabase.memory());
    final files = EncryptedFileStore(
      directory: Directory('${root.path}/attachments'),
      keyStore: InMemoryKeyStore(),
    );
    return _Side(root, db, BackupService(database: db, files: files));
  }

  Future<void> close() async {
    await db.close();
    await root.delete(recursive: true);
  }
}
