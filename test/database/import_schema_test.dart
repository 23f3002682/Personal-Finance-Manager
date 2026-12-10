import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';

final _constraintFailure = isA<SqliteException>().having(
  (error) => error.resultCode,
  'SQLite constraint result code',
  19,
);

void main() {
  late AppDatabase db;
  var nextId = 0;

  String uid() => 'id-${nextId++}';

  Future<void> insert(String table, Map<String, Object?> values) =>
      db.customStatement(
        'INSERT INTO $table (${values.keys.join(', ')}) '
        'VALUES (${List.filled(values.length, '?').join(', ')})',
        values.values.toList(),
      );

  Map<String, Object?> profileRow([
    Map<String, Object?> overrides = const {},
  ]) => {
    'id': uid(),
    'name': 'Profile ${nextId++}',
    'statement_type': 'bank',
    'source_format': 'csv',
    'created_at': '2026-01-01T00:00:00.000Z',
    'updated_at': '2026-01-01T00:00:00.000Z',
    ...overrides,
  };

  Map<String, Object?> accountRow([
    Map<String, Object?> overrides = const {},
  ]) => {
    'id': uid(),
    'name': 'Account ${nextId++}',
    'type': 'bank',
    'opening_date': '2026-01-01',
    ...overrides,
  };

  Map<String, Object?> batchRow([Map<String, Object?> overrides = const {}]) =>
      {
        'id': uid(),
        'account_id': 'bank',
        'file_hash': 'hash-${nextId++}',
        'created_at': '2026-01-01T00:00:00.000Z',
        ...overrides,
      };

  Map<String, Object?> entryRow([Map<String, Object?> overrides = const {}]) =>
      {
        'id': uid(),
        'account_id': 'bank',
        'date': '2026-01-15',
        'amount_paise': 1000,
        'direction': 'debit',
        'kind': 'unclassified',
        'created_at': '2026-01-15T00:00:00.000Z',
        'updated_at': '2026-01-15T00:00:00.000Z',
        ...overrides,
      };

  Map<String, Object?> importRow([Map<String, Object?> overrides = const {}]) =>
      {
        'id': uid(),
        'batch_id': 'batch',
        'ordinal': nextId++,
        'evidence_json': '{}',
        ...overrides,
      };

  Future<void> reject(
    String table,
    Map<String, Object?> Function([Map<String, Object?>]) base,
    Map<String, Object?> overrides,
  ) => expectLater(
    insert(table, base(overrides)),
    throwsA(_constraintFailure),
    reason: '$table must reject $overrides',
  );

  setUp(() async {
    nextId = 0;
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await insert('accounts', accountRow({'id': 'bank'}));
  });

  group('bank_profiles', () {
    test('defaults, owner_id FK and delete protection', () async {
      await insert('bank_profiles', profileRow({'id': 'bp-default'}));
      final stored = await (db.select(
        db.bankProfiles,
      )..where((t) => t.id.equals('bp-default'))).getSingle();
      expect(stored.ownerId, defaultProfileId);
      expect(stored.institution, '');
      expect(stored.configJson, '{}');
      expect(stored.signature, '');
      expect(stored.origin, 'manual');
      expect(stored.archived, isFalse);

      await reject('bank_profiles', profileRow, {'owner_id': 'missing'});
      await insert('profiles', {'id': 'family', 'name': 'Family'});
      await insert('bank_profiles', profileRow({'owner_id': 'family'}));
      await expectLater(
        db.customStatement("DELETE FROM profiles WHERE id = 'family'"),
        throwsA(_constraintFailure),
      );
    });

    test('name must be non-blank and unique per owner', () async {
      for (final blank in ['', '   ']) {
        await reject('bank_profiles', profileRow, {'name': blank});
      }
      await insert('bank_profiles', profileRow({'name': 'HDFC Savings'}));
      await reject('bank_profiles', profileRow, {'name': 'HDFC Savings'});

      await insert('profiles', {'id': 'family', 'name': 'Family'});
      await insert(
        'bank_profiles',
        profileRow({'owner_id': 'family', 'name': 'HDFC Savings'}),
      );
    });

    test('statement_type, source_format and origin enums', () async {
      for (final bad in ['loan', 'cash', '']) {
        await reject('bank_profiles', profileRow, {'statement_type': bad});
      }
      for (final good in ['bank', 'creditCard']) {
        await insert('bank_profiles', profileRow({'statement_type': good}));
      }

      for (final bad in ['xls', 'txt', '']) {
        await reject('bank_profiles', profileRow, {'source_format': bad});
      }
      for (final good in ['csv', 'xlsx', 'pdf']) {
        await insert('bank_profiles', profileRow({'source_format': good}));
      }

      for (final bad in ['auto', 'rule', '']) {
        await reject('bank_profiles', profileRow, {'origin': bad});
      }
      for (final good in ['manual', 'ai']) {
        await insert('bank_profiles', profileRow({'origin': good}));
      }
    });
  });

  group('accounts', () {
    test('number_last4 requires null or exactly 4 ASCII digits', () async {
      final defaultRow = await (db.select(
        db.accounts,
      )..where((t) => t.id.equals('bank'))).getSingle();
      expect(defaultRow.numberLast4, isNull);

      for (final bad in ['', '123', '12345', '12a4', '12 4', 'abcd']) {
        await reject('accounts', accountRow, {'number_last4': bad});
      }
      for (final good in [null, '0000', '1234', '9876']) {
        await insert('accounts', accountRow({'number_last4': good}));
      }
    });

    test('tracking defaults to manual and enforces enum', () async {
      final defaultRow = await (db.select(
        db.accounts,
      )..where((t) => t.id.equals('bank'))).getSingle();
      expect(defaultRow.tracking, 'manual');

      for (final bad in ['auto', 'imported', '']) {
        await reject('accounts', accountRow, {'tracking': bad});
      }
      for (final good in ['statement', 'manual']) {
        await insert('accounts', accountRow({'tracking': good}));
      }
    });
  });

  group('import_batches', () {
    test('defaults, profile_id FK and delete protection', () async {
      await insert('import_batches', batchRow({'id': 'b-default'}));
      final stored = await (db.select(
        db.importBatches,
      )..where((t) => t.id.equals('b-default'))).getSingle();
      expect(stored.profileId, isNull);
      expect(stored.sourceName, '');
      expect(stored.statementType, 'bank');
      expect(stored.openingPaise, isNull);
      expect(stored.closingPaise, isNull);
      expect(stored.reconcileStatus, 'pending');
      expect(stored.status, 'staged');
      expect(stored.committedAt, isNull);
      expect(stored.undoneAt, isNull);

      await reject('import_batches', batchRow, {'profile_id': 'missing'});
      await insert('bank_profiles', profileRow({'id': 'bp1'}));
      await insert(
        'import_batches',
        batchRow({
          'status': 'committed',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-01T00:00:00.000Z',
          'profile_id': 'bp1',
        }),
      );
      await expectLater(
        db.customStatement("DELETE FROM bank_profiles WHERE id = 'bp1'"),
        throwsA(_constraintFailure),
      );
    });

    test('statement_type and reconcile_status enums', () async {
      for (final bad in ['loan', '']) {
        await reject('import_batches', batchRow, {'statement_type': bad});
      }
      await insert(
        'accounts',
        accountRow({'id': 'card', 'type': 'creditCard'}),
      );
      await insert(
        'import_batches',
        batchRow({'account_id': 'card', 'statement_type': 'creditCard'}),
      );

      for (final bad in ['failed', 'complete', '']) {
        await reject('import_batches', batchRow, {'reconcile_status': bad});
      }
      for (final good in ['reconciled', 'acceptedIncomplete']) {
        await insert(
          'import_batches',
          batchRow({
            'status': 'committed',
            'reconcile_status': good,
            'committed_at': '2026-01-01T00:00:00.000Z',
          }),
        );
      }
    });

    test('opening_paise and closing_paise require integer or null', () async {
      for (final column in ['opening_paise', 'closing_paise']) {
        for (final bad in [1.5, 'not-money']) {
          await reject('import_batches', batchRow, {column: bad});
        }
      }
      await insert(
        'import_batches',
        batchRow({'opening_paise': -5000, 'closing_paise': 0}),
      );
    });

    test(
      'status enum and consistency with timestamps and reconcile_status',
      () async {
        for (final bad in ['failed', 'unknown', '']) {
          await reject('import_batches', batchRow, {'status': bad});
        }

        // staged rejects committed_at, undone_at, or non-pending reconcile_status.
        await reject('import_batches', batchRow, {
          'status': 'staged',
          'committed_at': '2026-01-01T00:00:00.000Z',
        });
        await reject('import_batches', batchRow, {
          'status': 'staged',
          'undone_at': '2026-01-01T00:00:00.000Z',
        });
        for (final badReconcile in ['reconciled', 'acceptedIncomplete']) {
          await reject('import_batches', batchRow, {
            'status': 'staged',
            'reconcile_status': badReconcile,
          });
        }

        // committed rejects missing committed_at, non-null undone_at, or pending reconcile_status.
        await reject('import_batches', batchRow, {
          'status': 'committed',
          'reconcile_status': 'reconciled',
        });
        await reject('import_batches', batchRow, {
          'status': 'committed',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-01T00:00:00.000Z',
          'undone_at': '2026-01-02T00:00:00.000Z',
        });
        await reject('import_batches', batchRow, {
          'status': 'committed',
          'reconcile_status': 'pending',
          'committed_at': '2026-01-01T00:00:00.000Z',
        });
        await insert(
          'import_batches',
          batchRow({
            'status': 'committed',
            'reconcile_status': 'reconciled',
            'committed_at': '2026-01-01T00:00:00.000Z',
          }),
        );

        // undone requires both committed_at and undone_at.
        await reject('import_batches', batchRow, {
          'status': 'undone',
          'reconcile_status': 'reconciled',
          'undone_at': '2026-01-02T00:00:00.000Z',
        });
        await reject('import_batches', batchRow, {
          'status': 'undone',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-01T00:00:00.000Z',
        });
        await insert(
          'import_batches',
          batchRow({
            'status': 'undone',
            'reconcile_status': 'acceptedIncomplete',
            'committed_at': '2026-01-01T00:00:00.000Z',
            'undone_at': '2026-01-02T00:00:00.000Z',
          }),
        );
      },
    );

    test('live hash uniqueness rejects second live batch but allows re-import after undo', () async {
      const hash = 'same-file-hash';
      await insert(
        'import_batches',
        batchRow({'id': 'b1', 'file_hash': hash, 'status': 'staged'}),
      );
      // Second live batch (committed) with same account + hash is rejected.
      await reject('import_batches', batchRow, {
        'file_hash': hash,
        'status': 'committed',
        'reconcile_status': 'reconciled',
        'committed_at': '2026-01-01T00:00:00.000Z',
      });

      // Mark first batch undone -> same hash can be staged and committed again.
      await db.customStatement(
        "UPDATE import_batches SET status = 'undone', reconcile_status = 'reconciled', "
        "committed_at = '2026-01-01T00:00:00.000Z', undone_at = '2026-01-02T00:00:00.000Z' "
        "WHERE id = 'b1'",
      );
      await insert(
        'import_batches',
        batchRow({'id': 'b2', 'file_hash': hash, 'status': 'staged'}),
      );
      // Second live batch while b2 is staged is rejected.
      await reject('import_batches', batchRow, {
        'file_hash': hash,
        'status': 'committed',
        'reconcile_status': 'reconciled',
        'committed_at': '2026-01-03T00:00:00.000Z',
      });
      // Same hash on a different account is allowed.
      await insert('accounts', accountRow({'id': 'other'}));
      await insert(
        'import_batches',
        batchRow({
          'account_id': 'other',
          'file_hash': hash,
          'status': 'committed',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-03T00:00:00.000Z',
        }),
      );
    });

    test('at most one staged batch per account', () async {
      await insert(
        'import_batches',
        batchRow({'file_hash': 'hash-1', 'status': 'staged'}),
      );
      await reject('import_batches', batchRow, {
        'file_hash': 'hash-2',
        'status': 'staged',
      });
      // A committed batch on the same account is allowed alongside a staged one.
      await insert(
        'import_batches',
        batchRow({
          'file_hash': 'hash-2',
          'status': 'committed',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-01T00:00:00.000Z',
        }),
      );
      // Another account can have its own staged batch.
      await insert('accounts', accountRow({'id': 'other'}));
      await insert(
        'import_batches',
        batchRow({
          'account_id': 'other',
          'file_hash': 'hash-3',
          'status': 'staged',
        }),
      );
    });
  });

  group('import_rows', () {
    setUp(() async {
      await insert(
        'import_batches',
        batchRow({
          'id': 'batch',
          'status': 'committed',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-15T00:00:00.000Z',
        }),
      );
      await insert('ledger_entries', entryRow({'id': 'manual-entry'}));
      await insert(
        'ledger_entries',
        entryRow({
          'id': 'created-entry',
          'source': 'import',
          'import_batch_id': 'batch',
        }),
      );
    });

    test('matched_entry_id FK rejects missing entry and blocks deleting matched entry', () async {
      await reject('import_rows', importRow, {'matched_entry_id': 'missing'});
      await insert(
        'import_rows',
        importRow({'matched_entry_id': 'manual-entry'}),
      );
      await expectLater(
        db.customStatement(
          "DELETE FROM ledger_entries WHERE id = 'manual-entry'",
        ),
        throwsA(_constraintFailure),
      );
    });

    test('ledger_entry_id and matched_entry_id cannot both be set', () async {
      await insert('import_rows', importRow());
      await insert(
        'import_rows',
        importRow({'ledger_entry_id': 'created-entry'}),
      );
      await insert(
        'import_rows',
        importRow({'id': 'matched-row', 'matched_entry_id': 'manual-entry'}),
      );
      await reject('import_rows', importRow, {
        'ledger_entry_id': 'created-entry',
        'matched_entry_id': 'manual-entry',
      });
      await expectLater(
        db.customStatement(
          "UPDATE import_rows SET ledger_entry_id = 'created-entry' WHERE id = 'matched-row'",
        ),
        throwsA(_constraintFailure),
      );
    });
  });

  group('ledger_entries source consistency', () {
    setUp(() async {
      await insert(
        'import_batches',
        batchRow({
          'id': 'batch',
          'status': 'committed',
          'reconcile_status': 'reconciled',
          'committed_at': '2026-01-15T00:00:00.000Z',
        }),
      );
    });

    test('source enum and import_batch_id pairing', () async {
      for (final bad in ['statement', 'ai', '']) {
        await reject('ledger_entries', entryRow, {
          'source': bad,
          'import_batch_id': 'batch',
        });
      }
      await reject('ledger_entries', entryRow, {
        'source': 'manual',
        'import_batch_id': 'batch',
      });
      await reject('ledger_entries', entryRow, {
        'source': 'import',
        'import_batch_id': null,
      });
      await reject('ledger_entries', entryRow, {
        'source': 'derived',
        'import_batch_id': null,
      });

      await insert('ledger_entries', entryRow({'source': 'manual'}));
      await insert(
        'ledger_entries',
        entryRow({'source': 'import', 'import_batch_id': 'batch'}),
      );
      await insert(
        'ledger_entries',
        entryRow({'source': 'derived', 'import_batch_id': 'batch'}),
      );
    });
  });

  test('new import schema indexes have expected ordered columns', () async {
    const expected = {
      'bank_profile_signature': ['owner_id', 'signature'],
      'import_hash': ['file_hash'],
      'import_live_hash': ['account_id', 'file_hash'],
      'import_one_staged': ['account_id'],
      'import_period': ['account_id', 'period_start', 'period_end'],
      'import_row_entry': ['ledger_entry_id'],
      'import_row_matched': ['matched_entry_id'],
    };
    for (final index in expected.entries) {
      final info = await db
          .customSelect('PRAGMA index_info(${index.key})')
          .get();
      expect(
        info.map((r) => r.read<String>('name')),
        index.value,
        reason: index.key,
      );
    }
  });
}
