import 'package:drift/drift.dart' show Variable;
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

  Future<void> insert(String table, Map<String, Object?> values) =>
      db.customStatement(
        'INSERT INTO $table (${values.keys.join(', ')}) '
        'VALUES (${List.filled(values.length, '?').join(', ')})',
        values.values.toList(),
      );

  Map<String, Object?> row(String table) {
    final id = 'row-${nextId++}';
    return switch (table) {
      'accounts' => {
        'id': id,
        'name': 'Bank',
        'type': 'bank',
        'opening_date': '2024-02-29',
      },
      'ledger_entries' => {
        'id': id,
        'account_id': 'bank',
        'date': '2024-02-29',
        'amount_paise': 100,
        'direction': 'debit',
        'kind': 'expense',
        'created_at': '2024-02-29T10:00:00Z',
        'updated_at': '2024-02-29T10:00:00Z',
      },
      'rules' => {
        'id': id,
        'name': 'Rule',
        'source': 'manual',
        'conditions_json': '{}',
        'actions_json': '{}',
        'condition_key': 'key-$id',
        'created_at': '2024-02-29T10:00:00Z',
        'updated_at': '2024-02-29T10:00:00Z',
      },
      'income_sources' => {'id': id, 'name': 'Source $id', 'type': 'salary'},
      _ => throw ArgumentError.value(table),
    };
  }

  Future<void> reject(String table, Map<String, Object?> overrides) async {
    await expectLater(
      insert(table, {...row(table), ...overrides}),
      throwsA(_constraintFailure),
      reason: '$table must reject $overrides',
    );
  }

  setUp(() async {
    nextId = 0;
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await insert('accounts', {...row('accounts'), 'id': 'bank'});
    await insert('categories', {'id': 'food', 'name': 'Food'});
  });

  test('v1 creates all app tables and enables foreign keys', () async {
    expect(db.schemaVersion, 1);
    expect(
      (await db.customSelect('PRAGMA foreign_keys').getSingle()).read<int>(
        'foreign_keys',
      ),
      1,
    );
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
        )
        .get();
    expect(
      tables.map((r) => r.read<String>('name')),
      unorderedEquals([
        'profiles',
        'accounts',
        'categories',
        'bank_profiles',
        'movement_links',
        'rules',
        'income_sources',
        'tags',
        'ledger_entries',
        'import_batches',
        'import_rows',
        'recurring_schedules',
        'schedule_changes',
        'expected_entries',
        'entry_tags',
        'budget_templates',
        'budgets',
        'networth_snapshots',
        'instrument_categories',
        'instruments',
        'holdings',
        'cas_batches',
        'investment_txns',
        'valuations',
        'prices',
        'attachments',
        'attachment_links',
        'change_logs',
        'app_settings',
        'ai_insights',
      ]),
    );
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('ledger foreign keys reject every dangling reference', () async {
    for (final column in [
      'account_id',
      'category_id',
      'original_transaction_id',
      'import_batch_id',
    ]) {
      await reject('ledger_entries', {column: 'missing'});
    }
    await reject('ledger_entries', {
      'kind': 'transfer',
      'link_group_id': 'missing',
    });
    await reject('ledger_entries', {
      'kind': 'income',
      'direction': 'credit',
      'income_source_id': 'missing',
    });
    await insert('import_batches', {
      'id': 'batch',
      'account_id': 'bank',
      'file_hash': 'hash',
      'created_at': 'now',
    });
    await reject('ledger_entries', {
      'source': 'import',
      'import_batch_id': 'batch',
      'rule_id': 'missing',
    });
    await expectLater(
      insert('rules', {...row('rules'), 'owner_id': 'missing'}),
      throwsA(_constraintFailure),
    );
    await expectLater(
      insert('income_sources', {
        ...row('income_sources'),
        'owner_id': 'missing',
      }),
      throwsA(_constraintFailure),
    );
    await expectLater(
      insert('import_batches', {
        'id': 'batch-2',
        'account_id': 'missing',
        'file_hash': 'hash',
        'created_at': 'now',
      }),
      throwsA(_constraintFailure),
    );
    await db.customStatement("DELETE FROM import_batches WHERE id = 'batch'");
    await expectLater(
      db.customStatement("DELETE FROM accounts WHERE id = 'bank'"),
      completes,
    );
    await reject('ledger_entries', {'account_id': 'bank'});
  });

  group('rules and income sources', () {
    test(
      'rule rows enforce name, source, priority, key and builtin id',
      () async {
        for (final bad in <Map<String, Object?>>[
          {'name': ''},
          {'name': '   '},
          {'source': 'ai'},
          {'priority': 1001},
          {'priority': -1001},
          {'condition_key': ''},
          {'id': 'swiggy', 'source': 'builtin'},
          {'id': 'builtin.swiggy', 'source': 'manual'},
          {'id': 'builtin.swiggy', 'source': 'learned'},
          // The prefix is case-sensitive, as in the backup rule.
          {'id': 'BUILTIN.swiggy', 'source': 'builtin'},
        ]) {
          await reject('rules', bad);
        }
        await insert('rules', {...row('rules'), 'priority': 1000});
        await insert('rules', {...row('rules'), 'priority': -1000});
        await insert('rules', {
          ...row('rules'),
          'id': 'builtin.swiggy',
          'source': 'builtin',
        });
      },
    );

    test('one rule per condition key and source, per owner', () async {
      await insert('rules', {...row('rules'), 'condition_key': 'same'});
      await reject('rules', {'condition_key': 'same'});
      // The same key in another source is a different rule.
      await insert('rules', {
        ...row('rules'),
        'source': 'learned',
        'condition_key': 'same',
      });
      await insert('profiles', {'id': 'family', 'name': 'Family'});
      await insert('rules', {
        ...row('rules'),
        'owner_id': 'family',
        'condition_key': 'same',
      });
    });

    test(
      'income sources need a non-blank unique name and a known type',
      () async {
        await insert('income_sources', {
          ...row('income_sources'),
          'name': 'Pay',
        });
        for (final bad in <Map<String, Object?>>[
          {'name': ''},
          {'name': ' '},
          {'name': 'Pay'},
          {'type': 'lottery'},
        ]) {
          await reject('income_sources', bad);
        }
        for (final type in [
          'salary',
          'bonus',
          'interest',
          'dividend',
          'rent',
          'freelance',
          'business',
          'other',
        ]) {
          await insert('income_sources', {
            ...row('income_sources'),
            'name': 'Pay $type',
            'type': type,
          });
        }
        await insert('profiles', {'id': 'family', 'name': 'Family'});
        await insert('income_sources', {
          ...row('income_sources'),
          'name': 'Pay',
          'owner_id': 'family',
        });
      },
    );

    test('income_source_id is only allowed on income entries', () async {
      await insert('income_sources', {...row('income_sources'), 'id': 'pay'});
      for (final kind in ['expense', 'unclassified', 'adjustment']) {
        await reject('ledger_entries', {
          'kind': kind,
          'direction': 'debit',
          'income_source_id': 'pay',
        });
      }
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'kind': 'income',
        'direction': 'credit',
        'income_source_id': 'pay',
      });
    });

    test('rule_id is only allowed on imported entries', () async {
      await insert('rules', {...row('rules'), 'id': 'rule'});
      await insert('import_batches', {
        'id': 'batch',
        'account_id': 'bank',
        'file_hash': 'hash',
        'created_at': 'now',
      });
      await reject('ledger_entries', {'rule_id': 'rule'});
      await insert('movement_links', {'id': 'link', 'kind': 'transfer'});
      await reject('ledger_entries', {
        'kind': 'transfer',
        'link_group_id': 'link',
        'source': 'derived',
        'import_batch_id': 'batch',
        'rule_id': 'rule',
      });
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'source': 'import',
        'import_batch_id': 'batch',
        'rule_id': 'rule',
      });
    });

    test(
      'deleting a rule keeps the classification; a used source stays',
      () async {
        await insert('rules', {...row('rules'), 'id': 'rule'});
        await insert('income_sources', {...row('income_sources'), 'id': 'pay'});
        await insert('income_sources', {
          ...row('income_sources'),
          'id': 'unused',
          'name': 'Unused',
        });
        await insert('import_batches', {
          'id': 'batch',
          'account_id': 'bank',
          'file_hash': 'hash',
          'created_at': 'now',
        });
        await insert('ledger_entries', {
          ...row('ledger_entries'),
          'id': 'classified',
          'category_id': 'food',
          'source': 'import',
          'import_batch_id': 'batch',
          'rule_id': 'rule',
        });
        await insert('ledger_entries', {
          ...row('ledger_entries'),
          'id': 'paid',
          'kind': 'income',
          'direction': 'credit',
          'income_source_id': 'pay',
        });
        await db.customStatement("DELETE FROM rules WHERE id = 'rule'");
        final kept = await (db.select(
          db.ledgerEntries,
        )..where((t) => t.id.equals('classified'))).getSingle();
        expect(kept.ruleId, isNull);
        expect(kept.kind, 'expense');
        expect(kept.categoryId, 'food');
        await expectLater(
          db.customStatement("DELETE FROM income_sources WHERE id = 'pay'"),
          throwsA(_constraintFailure),
        );
        await db.customStatement(
          "DELETE FROM income_sources WHERE id = 'unused'",
        );
        expect(await db.select(db.incomeSources).get(), hasLength(1));
      },
    );
  });

  test(
    'referenced accounts, categories and originals cannot be deleted',
    () async {
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'id': 'original',
        'category_id': 'food',
      });
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'kind': 'refund',
        'direction': 'credit',
        'original_transaction_id': 'original',
      });
      for (final sql in [
        "DELETE FROM accounts WHERE id = 'bank'",
        "DELETE FROM categories WHERE id = 'food'",
        "DELETE FROM ledger_entries WHERE id = 'original'",
      ]) {
        await expectLater(db.customStatement(sql), throwsA(_constraintFailure));
      }
    },
  );

  test(
    'financial amounts require integer storage and positive values',
    () async {
      const columns = {'ledger_entries': 'amount_paise'};
      for (final entry in columns.entries) {
        for (final invalid in [0, -1, 1.5, 'not-money']) {
          await reject(entry.key, {entry.value: invalid});
        }
        await insert(entry.key, {...row(entry.key), entry.value: 1});
      }
    },
  );

  test(
    'signed opening balances and large amounts are stored as integers',
    () async {
      for (final invalid in [1.5, 'not-money']) {
        await reject('accounts', {'opening_paise': invalid});
      }
      await insert('accounts', {...row('accounts'), 'opening_paise': -12345});
      const large = 9007199254740993;
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'id': 'large',
        'amount_paise': large,
      });
      final stored = await db
          .customSelect(
            "SELECT amount_paise, typeof(amount_paise) AS storage FROM ledger_entries WHERE id = 'large'",
          )
          .getSingle();
      expect(stored.read<int>('amount_paise'), large);
      expect(stored.read<String>('storage'), 'integer');
    },
  );

  test(
    'all financial date columns reject malformed and impossible dates',
    () async {
      for (final table in ['accounts', 'ledger_entries']) {
        final column = table == 'accounts' ? 'opening_date' : 'date';
        for (final invalid in [
          '2023-02-29',
          '1900-02-29',
          '2024-04-31',
          '2024-13-01',
          '2024-00-01',
          '2024-01-00',
          '2024-01-32',
          '0000-01-01',
          '2024-2-09',
          '2024-02-29T00:00:00Z',
          '2024-02-29\n',
          'not-a-date',
        ]) {
          await reject(table, {column: invalid});
        }
        for (final valid in [
          '0001-01-01',
          '2000-02-29',
          '2024-02-29',
          '9999-12-31',
        ]) {
          await insert(table, {...row(table), column: valid});
        }
      }
    },
  );

  test('ledger kinds and directions enforce financial semantics', () async {
    await reject('ledger_entries', {'direction': 'sideways'});
    await reject('ledger_entries', {'kind': 'unknown'});
    for (final kind in ['expense', 'income', 'refund', 'reimbursement']) {
      final validDirection = kind == 'expense' ? 'debit' : 'credit';
      await reject('ledger_entries', {
        'kind': kind,
        'direction': validDirection == 'debit' ? 'credit' : 'debit',
      });
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'kind': kind,
        'direction': validDirection,
      });
    }
    for (final kind in ['adjustment', 'unclassified']) {
      for (final direction in ['debit', 'credit']) {
        await insert('ledger_entries', {
          ...row('ledger_entries'),
          'kind': kind,
          'direction': direction,
        });
      }
    }
    await reject('ledger_entries', {
      'id': 'self',
      'original_transaction_id': 'self',
    });
  });

  test('only movement kinds may have a link, and must have one', () async {
    await insert('movement_links', {'id': 'link', 'kind': 'transfer'});
    for (final kind in ['transfer', 'cardPayment']) {
      await reject('ledger_entries', {'kind': kind});
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'kind': kind,
        'link_group_id': 'link',
      });
    }
    await reject('ledger_entries', {'link_group_id': 'link'});
    await expectLater(
      insert('movement_links', {'id': 'invalid', 'kind': 'expense'}),
      throwsA(_constraintFailure),
    );
  });

  test(
    'imports are unique per account/hash and rows cascade on batch deletion',
    () async {
      final batch = {
        'id': 'batch',
        'account_id': 'bank',
        'file_hash': 'hash',
        'created_at': 'now',
      };
      await insert('import_batches', batch);
      await expectLater(
        insert('import_batches', {...batch, 'id': 'duplicate'}),
        throwsA(_constraintFailure),
      );
      await insert('accounts', {...row('accounts'), 'id': 'another'});
      await insert('import_batches', {
        ...batch,
        'id': 'other-batch',
        'account_id': 'another',
      });
      final importRow = {
        'id': 'import-row',
        'batch_id': 'batch',
        'ordinal': 0,
        'evidence_json': '{}',
      };
      await insert('import_rows', importRow);
      for (final overrides in [
        {'id': 'duplicate'},
        {'id': 'negative', 'ordinal': -1},
        {'id': 'dangling', 'batch_id': 'missing'},
        {'id': 'entry', 'ordinal': 1, 'ledger_entry_id': 'missing'},
      ]) {
        await expectLater(
          insert('import_rows', {...importRow, ...overrides}),
          throwsA(_constraintFailure),
        );
      }
      await db.customStatement("DELETE FROM import_batches WHERE id = 'batch'");
      expect(await db.select(db.importRows).get(), isEmpty);
      expect(await db.select(db.importBatches).get(), hasLength(1));
    },
  );

  test(
    'attachment links require an existing ledger entry and cascade only links',
    () async {
      await insert('attachments', {
        'id': 'attachment',
        'file_id': 'file',
        'sha256': 'hash',
        'display_name': 'receipt',
        'media_type': 'image/png',
        'size_bytes': 10,
        'created_at': 'now',
      });
      await insert('ledger_entries', {...row('ledger_entries'), 'id': 'entry'});
      final link = {'id': 'attachment-link', 'attachment_id': 'attachment'};
      for (final owners in <Map<String, Object?>>[
        {},
        {'ledger_entry_id': 'missing'},
        {'ledger_entry_id': 'entry', 'attachment_id': 'missing'},
      ]) {
        await expectLater(
          insert('attachment_links', {...link, ...owners}),
          throwsA(_constraintFailure),
        );
      }
      await insert('attachment_links', {...link, 'ledger_entry_id': 'entry'});
      await expectLater(
        insert('attachment_links', {
          ...link,
          'id': 'duplicate',
          'ledger_entry_id': 'entry',
        }),
        throwsA(_constraintFailure),
      );
      await db.customStatement("DELETE FROM ledger_entries WHERE id = 'entry'");
      expect(await db.select(db.attachmentLinks).get(), isEmpty);
      expect(await db.select(db.attachments).get(), hasLength(1));
    },
  );

  test('a new database has exactly the default profile', () async {
    final profiles = await db.select(db.profiles).get();
    expect(profiles, hasLength(1));
    expect(profiles.single.id, defaultProfileId);
    expect(profiles.single.id, 'default');
    expect(profiles.single.name, 'Me');
  });

  test('profile names must not be blank', () async {
    for (final name in ['', '   ']) {
      await expectLater(
        insert('profiles', {'id': 'blank', 'name': name}),
        throwsA(_constraintFailure),
      );
    }
    await insert('profiles', {'id': 'family', 'name': 'Family'});
  });

  test('owner_id defaults to the default profile and must exist', () async {
    await insert('ledger_entries', {...row('ledger_entries'), 'id': 'entry'});
    for (final table in ['accounts', 'categories', 'ledger_entries']) {
      final id = switch (table) {
        'accounts' => 'bank',
        'categories' => 'food',
        _ => 'entry',
      };
      final owner = await db
          .customSelect(
            'SELECT owner_id FROM $table WHERE id = ?',
            variables: [Variable<String>(id)],
          )
          .getSingle();
      expect(owner.read<String>('owner_id'), defaultProfileId, reason: table);
    }
    await reject('accounts', {'owner_id': 'missing'});
    await expectLater(
      insert('categories', {'id': 'c', 'name': 'C', 'owner_id': 'missing'}),
      throwsA(_constraintFailure),
    );
    await reject('ledger_entries', {'owner_id': 'missing'});
    await insert('profiles', {'id': 'family', 'name': 'Family'});
    await insert('accounts', {...row('accounts'), 'owner_id': 'family'});
    await expectLater(
      db.customStatement("DELETE FROM profiles WHERE id = 'family'"),
      throwsA(_constraintFailure),
    );
  });

  test('loan is an accepted account type', () async {
    await insert('accounts', {...row('accounts'), 'type': 'loan'});
    await reject('accounts', {'type': 'mortgage'});
  });

  test('investment entries take either direction and no category', () async {
    for (final direction in ['debit', 'credit']) {
      await insert('ledger_entries', {
        ...row('ledger_entries'),
        'kind': 'investment',
        'direction': direction,
      });
    }
    await reject('ledger_entries', {
      'kind': 'investment',
      'category_id': 'food',
    });
    await insert('movement_links', {'id': 'link', 'kind': 'transfer'});
    await reject('ledger_entries', {
      'kind': 'investment',
      'link_group_id': 'link',
    });
    await insert('ledger_entries', {
      ...row('ledger_entries'),
      'kind': 'expense',
      'category_id': 'food',
    });
  });

  test('merchant, note and reviewed columns enforce their rules', () async {
    await reject('ledger_entries', {'merchant': '  '});
    await reject('ledger_entries', {'merchant': ''});
    await insert('ledger_entries', {
      ...row('ledger_entries'),
      'id': 'no-merchant',
      'merchant': null,
    });
    await insert('ledger_entries', {
      ...row('ledger_entries'),
      'id': 'with-merchant',
      'merchant': 'Swiggy',
    });
    final stored = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals('no-merchant'))).getSingle();
    expect(stored.merchant, isNull);
    expect(stored.note, '');
    expect(stored.reviewed, isFalse);
    final named = await (db.select(
      db.ledgerEntries,
    )..where((t) => t.id.equals('with-merchant'))).getSingle();
    expect(named.merchant, 'Swiggy');
  });

  test('category type and parent are constrained', () async {
    final stored = await (db.select(
      db.categories,
    )..where((t) => t.id.equals('food'))).getSingle();
    expect(stored.type, 'expense');
    expect(stored.parentId, isNull);
    await insert('categories', {
      'id': 'salary',
      'name': 'Salary',
      'type': 'income',
    });
    await insert('categories', {
      'id': 'delivery',
      'name': 'Delivery',
      'parent_id': 'food',
    });
    for (final bad in [
      {'type': 'transfer'},
      {'type': ''},
      {'parent_id': 'bad'},
      {'parent_id': 'missing'},
    ]) {
      await expectLater(
        insert('categories', {'id': 'bad', 'name': 'Bad', ...bad}),
        throwsA(_constraintFailure),
        reason: 'categories must reject $bad',
      );
    }
    await expectLater(
      db.customStatement(
        "UPDATE categories SET parent_id = id WHERE id = 'food'",
      ),
      throwsA(_constraintFailure),
    );
    await expectLater(
      db.customStatement("DELETE FROM categories WHERE id = 'food'"),
      throwsA(_constraintFailure),
      reason: 'a parent with children cannot be deleted',
    );
  });

  test('query indexes have the expected ordered columns', () async {
    const expected = {
      'ledger_account_date': ['account_id', 'date', 'id'],
      'ledger_category_date': ['category_id', 'date'],
      'ledger_date': ['date', 'id'],
      'ledger_import': ['import_batch_id'],
      'ledger_link': ['link_group_id'],
      'ledger_original': ['original_transaction_id'],
      'ledger_rule': ['rule_id'],
      'ledger_income_source': ['income_source_id', 'date'],
      'category_parent': ['parent_id'],
      'import_hash': ['file_hash'],
      'changes_entity': ['entity_type', 'entity_id'],
      'expected_one_per_entry': ['ledger_entry_id'],
      'schedule_account': ['account_id'],
      'entry_tags_tag': ['tag_id', 'entry_id'],
      'instrument_isin': ['isin'],
      'instrument_amfi': ['amfi_code'],
      'instrument_category': ['category_id'],
      'holding_instrument': ['instrument_id'],
      'cas_live_hash': ['owner_id', 'file_hash'],
      'investment_txn_holding_date': ['holding_id', 'date', 'id'],
      'investment_txn_ledger': ['ledger_entry_id'],
      'investment_txn_cas': ['cas_batch_id'],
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
    final plan = await db
        .customSelect(
          "EXPLAIN QUERY PLAN SELECT * FROM ledger_entries WHERE account_id = 'bank' "
          "AND date >= '2024-01-01' ORDER BY date, id",
        )
        .get();
    expect(
      plan.map((r) => r.read<String>('detail')).join(' '),
      contains('ledger_account_date'),
    );
  });
}
