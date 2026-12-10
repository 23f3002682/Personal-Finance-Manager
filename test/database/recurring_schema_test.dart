import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';

final _constraintFailure = isA<SqliteException>().having(
  (error) => error.resultCode,
  'SQLite constraint result code',
  19,
);

const _stamp = '2024-02-29T10:00:00.000Z';
const _badMonths = [
  '2026-13',
  '2026-00',
  '2026-1',
  '26-01',
  '2026/01',
  'abcd-01',
  '2026-01-01',
  '',
];

void main() {
  late AppDatabase db;
  var nextId = 0;

  Future<void> insert(String table, Map<String, Object?> values) =>
      db.customStatement(
        'INSERT INTO $table (${values.keys.join(', ')}) '
        'VALUES (${List.filled(values.length, '?').join(', ')})',
        values.values.toList(),
      );

  Map<String, Object?> row(String table) => switch (table) {
    'recurring_schedules' => {
      'id': 'row-${nextId++}',
      'type': 'sip',
      'name': 'Monthly SIP',
      'day_of_month': 5,
      'account_id': 'bank',
      'start_month': '2024-01',
      'created_at': _stamp,
      'updated_at': _stamp,
    },
    'schedule_changes' => {
      'schedule_id': 'sip',
      'effective_month': '2024-01',
      'amount_paise': 500000,
    },
    'expected_entries' => {
      'id': 'row-${nextId++}',
      'schedule_id': 'sip',
      'month': '2024-02',
      'status': 'skipped',
      'created_at': _stamp,
    },
    'ledger_entries' => {
      'id': 'row-${nextId++}',
      'account_id': 'bank',
      'date': '2024-02-29',
      'amount_paise': 500000,
      'direction': 'debit',
      'kind': 'investment',
      'created_at': _stamp,
      'updated_at': _stamp,
    },
    _ => throw ArgumentError.value(table),
  };

  Future<void> reject(String table, Map<String, Object?> overrides) async {
    await expectLater(
      insert(table, {...row(table), ...overrides}),
      throwsA(_constraintFailure),
      reason: '$table must reject $overrides',
    );
  }

  Future<int> count(String table) async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle())
          .read<int>('n');

  setUp(() async {
    nextId = 0;
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (final account in const [('bank', 'bank'), ('loan', 'loan')]) {
      await insert('accounts', {
        'id': account.$1,
        'name': account.$1,
        'type': account.$2,
        'opening_date': '2024-01-01',
      });
    }
    await insert('categories', {'id': 'food', 'name': 'Food'});
    await insert('income_sources', {
      'id': 'pay',
      'name': 'Employer',
      'type': 'salary',
    });
    await insert('recurring_schedules', {
      ...row('recurring_schedules'),
      'id': 'sip',
    });
  });

  group('recurring_schedules', () {
    test('defaults: own profile, zero tolerance, active', () async {
      final sip = await db.select(db.recurringSchedules).getSingle();
      expect(sip.ownerId, defaultProfileId);
      expect(sip.amountToleranceBp, 0);
      expect(sip.active, isTrue);
      expect(sip.endMonth, isNull);
      expect(sip.matchKey, isNull);
      expect(sip.counterAccountId, isNull);
    });

    test('type, name, day and tolerance are checked', () async {
      for (final bad in <Map<String, Object?>>[
        {'type': 'loan'},
        {'type': 'SIP'},
        {'name': ''},
        {'name': '   '},
        {'day_of_month': 0},
        {'day_of_month': 32},
        {'amount_tolerance_bp': 10001},
        {'amount_tolerance_bp': -1},
        {'match_key': ''},
        {'match_key': '  '},
      ]) {
        await reject('recurring_schedules', bad);
      }
      for (final ok in <Map<String, Object?>>[
        {'day_of_month': 1},
        {'day_of_month': 31},
        {'amount_tolerance_bp': 10000},
        {'match_key': 'fund house'},
        {'category_id': 'food'},
        {'active': 0},
      ]) {
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          ...ok,
        });
      }
    });

    test('every type is accepted with the fields it needs', () async {
      for (final type in [
        'sip',
        'rent',
        'insurance',
        'subscription',
        'other',
      ]) {
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          'type': type,
        });
      }
      for (final type in ['salary', 'income']) {
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          'type': type,
          'match_key': 'employer',
          'income_source_id': 'pay',
        });
      }
      await insert('recurring_schedules', {
        ...row('recurring_schedules'),
        'type': 'emi',
        'counter_account_id': 'loan',
      });
    });

    test(
      'start_month and end_month must be YYYY-MM, end not before start',
      () async {
        for (final month in _badMonths) {
          await reject('recurring_schedules', {'start_month': month});
          await reject('recurring_schedules', {'end_month': month});
        }
        await reject('recurring_schedules', {'end_month': '2023-12'});
        await reject('recurring_schedules', {
          'start_month': '2024-12',
          'end_month': '2024-11',
        });
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          'end_month': '2024-01',
        });
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          'start_month': '2024-12',
          'end_month': '2025-01',
        });
      },
    );

    test('salary and income need a match_key', () async {
      await reject('recurring_schedules', {'type': 'salary'});
      await reject('recurring_schedules', {'type': 'income'});
    });

    test('a counter account belongs to emi schedules only', () async {
      await reject('recurring_schedules', {'type': 'emi'});
      await reject('recurring_schedules', {'counter_account_id': 'loan'});
      await reject('recurring_schedules', {
        'type': 'rent',
        'counter_account_id': 'loan',
      });
      // The counter account is never the schedule's own account.
      await reject('recurring_schedules', {
        'type': 'emi',
        'counter_account_id': 'bank',
      });
    });

    test(
      'an income source belongs to salary and income schedules only',
      () async {
        await reject('recurring_schedules', {'income_source_id': 'pay'});
        await reject('recurring_schedules', {
          'type': 'emi',
          'counter_account_id': 'loan',
          'income_source_id': 'pay',
        });
      },
    );

    test('every foreign key rejects a dangling reference', () async {
      await reject('recurring_schedules', {'owner_id': 'missing'});
      await reject('recurring_schedules', {'account_id': 'missing'});
      await reject('recurring_schedules', {'category_id': 'missing'});
      await reject('recurring_schedules', {
        'type': 'emi',
        'counter_account_id': 'missing',
      });
      await reject('recurring_schedules', {
        'type': 'salary',
        'match_key': 'employer',
        'income_source_id': 'missing',
      });
    });

    test('a referenced account, category or income source cannot go', () async {
      await insert('recurring_schedules', {
        ...row('recurring_schedules'),
        'type': 'emi',
        'counter_account_id': 'loan',
        'category_id': 'food',
      });
      await insert('recurring_schedules', {
        ...row('recurring_schedules'),
        'type': 'salary',
        'match_key': 'employer',
        'income_source_id': 'pay',
      });
      for (final statement in [
        "DELETE FROM accounts WHERE id = 'bank'",
        "DELETE FROM accounts WHERE id = 'loan'",
        "DELETE FROM categories WHERE id = 'food'",
        "DELETE FROM income_sources WHERE id = 'pay'",
      ]) {
        await expectLater(
          db.customStatement(statement),
          throwsA(_constraintFailure),
          reason: statement,
        );
      }
      expect(await count('recurring_schedules'), 3);
    });

    group('holding_id (TASK-087)', () {
      setUp(() async {
        await insert('instrument_categories', {
          'id': 'icat',
          'name': 'Funds',
          'asset_class': 'equity',
        });
        await insert('instruments', {
          'id': 'ins',
          'category_id': 'icat',
          'name': 'Synthetic fund',
          'valuation_method': 'nav',
        });
        await insert('holdings', {
          'id': 'hold',
          'instrument_id': 'ins',
          'account_ref': '',
          'opened_on': '2024-01-01',
        });
      });

      test('only a sip schedule can name a holding', () async {
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          'holding_id': 'hold',
        });
        await reject('recurring_schedules', {
          'type': 'salary',
          'match_key': 'employer',
          'holding_id': 'hold',
        });
        await reject('recurring_schedules', {
          'type': 'rent',
          'holding_id': 'hold',
        });
        await expectLater(
          db.customStatement(
            "UPDATE recurring_schedules SET type = 'rent' "
            "WHERE holding_id = 'hold'",
          ),
          throwsA(_constraintFailure),
        );
      });

      test('a dangling holding is rejected', () async {
        await reject('recurring_schedules', {'holding_id': 'missing'});
      });

      test(
        'deleting the holding clears the hint and keeps the schedule',
        () async {
          await insert('recurring_schedules', {
            ...row('recurring_schedules'),
            'id': 'sip-hold',
            'holding_id': 'hold',
          });
          await db.customStatement("DELETE FROM holdings WHERE id = 'hold'");
          final kept = await (db.select(
            db.recurringSchedules,
          )..where((t) => t.id.equals('sip-hold'))).getSingle();
          expect(kept.holdingId, isNull);
          expect(await count('recurring_schedules'), 2);
        },
      );

      test('index schedule_holding covers holding_id', () async {
        final info = await db
            .customSelect('PRAGMA index_info(schedule_holding)')
            .get();
        expect(info.map((r) => r.read<String>('name')), ['holding_id']);
      });
    });

    test('the schedule row has no amount, total or pending column', () async {
      final columns = await db
          .customSelect('PRAGMA table_info(recurring_schedules)')
          .get();
      expect(columns.map((r) => r.read<String>('name')), [
        'id',
        'owner_id',
        'type',
        'name',
        'day_of_month',
        'account_id',
        'counter_account_id',
        'category_id',
        'income_source_id',
        'holding_id',
        'match_key',
        'amount_tolerance_bp',
        'start_month',
        'end_month',
        'active',
        'created_at',
        'updated_at',
      ]);
    });
  });

  group('schedule_changes', () {
    test('amount must be a positive integer of paise', () async {
      for (final amount in <Object>[0, -1, -500000, 1.5]) {
        await reject('schedule_changes', {'amount_paise': amount});
      }
      await insert('schedule_changes', {
        ...row('schedule_changes'),
        'amount_paise': 1,
      });
    });

    test('effective_month must be YYYY-MM', () async {
      for (final month in _badMonths) {
        await reject('schedule_changes', {'effective_month': month});
      }
    });

    test(
      'one change per schedule and month; the schedule must exist',
      () async {
        await insert('schedule_changes', row('schedule_changes'));
        await reject('schedule_changes', {'amount_paise': 600000});
        await reject('schedule_changes', {'schedule_id': 'missing'});
        await insert('schedule_changes', {
          ...row('schedule_changes'),
          'effective_month': '2024-04',
          'amount_paise': 600000,
        });
        // The same month on another schedule is a different change.
        await insert('recurring_schedules', {
          ...row('recurring_schedules'),
          'id': 'other',
        });
        await insert('schedule_changes', {
          ...row('schedule_changes'),
          'schedule_id': 'other',
        });
        expect(await count('schedule_changes'), 3);
        final columns = await db
            .customSelect('PRAGMA table_info(schedule_changes)')
            .get();
        expect(columns.map((r) => r.read<String>('name')), [
          'schedule_id',
          'effective_month',
          'amount_paise',
        ]);
      },
    );
  });

  group('expected_entries', () {
    setUp(() async {
      await insert('ledger_entries', {...row('ledger_entries'), 'id': 'paid'});
    });

    test('status and month are checked', () async {
      await reject('expected_entries', {'status': 'pending'});
      await reject('expected_entries', {'status': 'Matched'});
      for (final month in _badMonths) {
        await reject('expected_entries', {'month': month});
      }
    });

    test('matched needs an entry and skipped must not have one', () async {
      await reject('expected_entries', {'status': 'matched'});
      await reject('expected_entries', {'ledger_entry_id': 'paid'});
      await insert('expected_entries', {
        ...row('expected_entries'),
        'status': 'matched',
        'ledger_entry_id': 'paid',
      });
      await insert('expected_entries', {
        ...row('expected_entries'),
        'month': '2024-03',
      });
    });

    test('one outcome per schedule-month', () async {
      await insert('expected_entries', row('expected_entries'));
      await reject('expected_entries', {});
      await reject('expected_entries', {
        'status': 'matched',
        'ledger_entry_id': 'paid',
      });
      // Skipped months have no entry and never collide on the entry index.
      await insert('expected_entries', {
        ...row('expected_entries'),
        'month': '2024-03',
      });
      await insert('recurring_schedules', {
        ...row('recurring_schedules'),
        'id': 'other',
      });
      await insert('expected_entries', {
        ...row('expected_entries'),
        'schedule_id': 'other',
      });
      expect(await count('expected_entries'), 3);
    });

    test('one entry is matched by at most one schedule-month', () async {
      await insert('expected_entries', {
        ...row('expected_entries'),
        'status': 'matched',
        'ledger_entry_id': 'paid',
      });
      // Another month of the same schedule.
      await reject('expected_entries', {
        'month': '2024-03',
        'status': 'matched',
        'ledger_entry_id': 'paid',
      });
      // The same month of another schedule.
      await insert('recurring_schedules', {
        ...row('recurring_schedules'),
        'id': 'other',
      });
      await reject('expected_entries', {
        'schedule_id': 'other',
        'status': 'matched',
        'ledger_entry_id': 'paid',
      });
      expect(await count('expected_entries'), 1);
      final index = await db
          .customSelect(
            "SELECT sql FROM sqlite_master WHERE type = 'index' "
            "AND name = 'expected_one_per_entry'",
          )
          .getSingle();
      expect(index.read<String>('sql'), contains('UNIQUE'));
      expect(
        index.read<String>('sql'),
        contains('WHERE ledger_entry_id IS NOT NULL'),
      );
    });

    test('the schedule and the entry must exist', () async {
      await reject('expected_entries', {'schedule_id': 'missing'});
      await reject('expected_entries', {
        'status': 'matched',
        'ledger_entry_id': 'missing',
      });
    });

    test('only outcomes are stored: no pending or total column', () async {
      final columns = await db
          .customSelect('PRAGMA table_info(expected_entries)')
          .get();
      expect(columns.map((r) => r.read<String>('name')), [
        'id',
        'schedule_id',
        'month',
        'status',
        'ledger_entry_id',
        'created_at',
      ]);
    });

    test('a matched ledger entry cannot be deleted until unmatched', () async {
      await insert('expected_entries', {
        ...row('expected_entries'),
        'id': 'outcome',
        'status': 'matched',
        'ledger_entry_id': 'paid',
      });
      await expectLater(
        db.customStatement("DELETE FROM ledger_entries WHERE id = 'paid'"),
        throwsA(_constraintFailure),
      );
      expect(await count('ledger_entries'), 1);
      expect(await count('expected_entries'), 1);
      await db.customStatement(
        "DELETE FROM expected_entries WHERE id = 'outcome'",
      );
      await db.customStatement("DELETE FROM ledger_entries WHERE id = 'paid'");
      expect(await count('ledger_entries'), 0);
    });
  });

  group('deleting a schedule', () {
    setUp(() async {
      await insert('schedule_changes', row('schedule_changes'));
      await insert('schedule_changes', {
        ...row('schedule_changes'),
        'effective_month': '2024-06',
      });
      await insert('recurring_schedules', {
        ...row('recurring_schedules'),
        'id': 'kept',
      });
      await insert('schedule_changes', {
        ...row('schedule_changes'),
        'schedule_id': 'kept',
      });
    });

    test('without outcomes removes its changes and nothing else', () async {
      await db.customStatement(
        "DELETE FROM recurring_schedules WHERE id = 'sip'",
      );
      final left = await db.select(db.scheduleChanges).get();
      expect(left.map((c) => c.scheduleId), ['kept']);
      expect(await count('recurring_schedules'), 1);
    });

    test(
      'with a skipped or matched outcome fails and keeps everything',
      () async {
        await insert('expected_entries', {
          ...row('expected_entries'),
          'id': 'outcome',
        });
        await expectLater(
          db.customStatement(
            "DELETE FROM recurring_schedules WHERE id = 'sip'",
          ),
          throwsA(_constraintFailure),
        );
        expect(await count('recurring_schedules'), 2);
        expect(await count('schedule_changes'), 3);
        expect(await count('expected_entries'), 1);
        await db.customStatement(
          "DELETE FROM expected_entries WHERE id = 'outcome'",
        );
        await insert('ledger_entries', {
          ...row('ledger_entries'),
          'id': 'paid',
        });
        await insert('expected_entries', {
          ...row('expected_entries'),
          'status': 'matched',
          'ledger_entry_id': 'paid',
        });
        await expectLater(
          db.customStatement(
            "DELETE FROM recurring_schedules WHERE id = 'sip'",
          ),
          throwsA(_constraintFailure),
        );
        expect(await count('schedule_changes'), 3);
      },
    );
  });
}
