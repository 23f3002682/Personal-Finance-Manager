import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/personal/data/category_repository.dart';
import 'package:expense_manager/features/personal/data/personal_repository.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settings;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    settings = SettingsRepository(db);
  });

  Future<String> snapshot({bool includeSettings = true}) async {
    final result = <String, Object?>{};
    for (final table in db.allTables) {
      final name = table.actualTableName;
      if (!includeSettings && name == 'app_settings') continue;
      final order = switch (name) {
        'app_settings' => 'key',
        'schedule_changes' => 'schedule_id, effective_month',
        'prices' => 'instrument_id, date',
        'entry_tags' => '"entry_id", "tag_id"',
        'budget_templates' => '"category_id"',
        'budgets' => '"owner_id", "month", "category_id"',
        'networth_snapshots' => '"owner_id", "month"',
        _ => 'id',
      };
      result[name] =
          (await db.customSelect('SELECT * FROM $name ORDER BY $order').get())
              .map((row) => row.data)
              .toList();
    }
    return jsonEncode(result);
  }

  Future<void> rejectsUnchanged(
    Future<void> Function() action,
    Matcher error,
  ) async {
    final before = await snapshot();
    await expectLater(action(), throwsA(error));
    expect(await snapshot(), before);
  }

  Future<void> storeRaw(String valueJson) => db
      .into(db.appSettings)
      .insertOnConflictUpdate(
        AppSettingsCompanion.insert(
          key: 'financialYearStartMonth',
          valueJson: valueJson,
        ),
      );

  test('missing settings return null and financial year defaults to April without writes', () async {
    final before = await snapshot();
    expect(await settings.read('unknown'), isNull);
    expect(await settings.read('financialYearStartMonth'), isNull);
    expect(await settings.financialYearStartMonth(), 4);
    expect(await snapshot(), before);
    expect(await db.select(db.appSettings).get(), isEmpty);
  });

  test('calendar year can still be chosen explicitly', () async {
    await settings.setFinancialYearStartMonth(1);
    expect(await settings.financialYearStartMonth(), 1);
  });

  final jsonValues = <String, Object?>{
    'boolean': true,
    'integer': 123456,
    'decimal': 12.5,
    'string': 'INR ₹ — private preference',
    'null': null,
    'list': [1, false, 'monthly', null],
    'object': {
      'theme': 'dark',
      'nested': {'enabled': true},
      'months': [1, 4, 12],
    },
  };
  for (final entry in jsonValues.entries) {
    test(
      'persists JSON ${entry.key} in Drift across repository recreation',
      () async {
        await settings.write(entry.key, entry.value);
        final row = await db.select(db.appSettings).getSingle();
        expect(row.key, entry.key);
        expect(jsonDecode(row.valueJson), entry.value);
        expect(await settings.read(entry.key), entry.value);
        expect(await SettingsRepository(db).read(entry.key), entry.value);
        expect(await settings.financialYearStartMonth(), 4);
      },
    );
  }

  test(
    'overwrites one key in place without altering unrelated settings',
    () async {
      await settings.write('theme', {'mode': 'light'});
      await settings.write('unrelated', [1, 2, 3]);
      await settings.write('theme', {'mode': 'dark', 'contrast': true});
      await settings.write('theme', {'mode': 'dark', 'contrast': true});

      expect(await db.select(db.appSettings).get(), hasLength(2));
      expect(await SettingsRepository(db).read('theme'), {
        'mode': 'dark',
        'contrast': true,
      });
      expect(await settings.read('unrelated'), [1, 2, 3]);
      await settings.write('theme', null);
      expect(await settings.read('theme'), isNull);
      final rows = await db.select(db.appSettings).get();
      expect(rows, hasLength(2));
      expect(rows.singleWhere((row) => row.key == 'theme').valueJson, 'null');
      expect(await settings.read('unrelated'), [1, 2, 3]);
    },
  );

  test(
    'JSON values are detached from caller input and previous reads',
    () async {
      final input = <String, Object?>{
        'months': <int>[1, 4],
      };
      await settings.write('preferences', input);
      (input['months']! as List<int>).add(12);
      final read =
          (await settings.read('preferences'))! as Map<String, dynamic>;
      (read['months']! as List<dynamic>).clear();
      expect(await SettingsRepository(db).read('preferences'), {
        'months': [1, 4],
      });
    },
  );

  for (final key in ['', ' ', '\t\r\n']) {
    test('rejects blank key ${jsonEncode(key)} without writes', () async {
      await settings.write('existing', 'keep');
      await rejectsUnchanged(
        () => settings.write(key, true),
        isA<ArgumentError>(),
      );
    });
  }

  test(
    'non-JSON-encodable overwrite preserves the previous persisted value',
    () async {
      await settings.write('existing', {'value': 'keep'});
      await rejectsUnchanged(
        () => settings.write('existing', Object()),
        isA<JsonUnsupportedObjectError>(),
      );
      expect(await settings.read('existing'), {'value': 'keep'});
    },
  );

  for (var month = 1; month <= 12; month++) {
    final value = month;
    test(
      'accepts financial-year start month $value and persists across repositories',
      () async {
        await settings.setFinancialYearStartMonth(value);
        expect(await settings.financialYearStartMonth(), value);
        expect(await SettingsRepository(db).financialYearStartMonth(), value);
        expect(await settings.read('financialYearStartMonth'), value);
        final row = await db.select(db.appSettings).getSingle();
        expect(row.key, 'financialYearStartMonth');
        expect(row.valueJson, '$value');
      },
    );
  }

  test(
    'generic and typed financial-year writes overwrite the same row',
    () async {
      await settings.setFinancialYearStartMonth(1);
      await settings.setFinancialYearStartMonth(12);
      await settings.write('financialYearStartMonth', 4);
      expect(await SettingsRepository(db).financialYearStartMonth(), 4);
      await settings.setFinancialYearStartMonth(7);
      expect(await settings.read('financialYearStartMonth'), 7);
      expect(await db.select(db.appSettings).get(), hasLength(1));
    },
  );

  for (final month in [-100, -1, 0, 13, 100]) {
    test(
      'rejects out-of-bounds financial-year month $month without changing settings',
      () async {
        await settings.setFinancialYearStartMonth(4);
        await settings.write('unrelated', 'keep');
        await rejectsUnchanged(
          () => settings.setFinancialYearStartMonth(month),
          isA<RangeError>(),
        );
        expect(await settings.financialYearStartMonth(), 4);
      },
    );
  }

  for (final value in <Object?>[null, false, true, '4', 4.0, 0, 13, [], {}]) {
    test(
      'generic writer rejects invalid financial-year value ${jsonEncode(value)}',
      () async {
        await settings.setFinancialYearStartMonth(4);
        await rejectsUnchanged(
          () => settings.write('financialYearStartMonth', value),
          isA<ArgumentError>(),
        );
        expect(await settings.financialYearStartMonth(), 4);
      },
    );
  }

  for (final value in ['null', 'false', '"4"', '4.0', '0', '13', '[]', '{}']) {
    test('fails closed on stored invalid financial-year JSON $value', () async {
      await storeRaw(value);
      final before = await snapshot();
      await expectLater(settings.financialYearStartMonth(), throwsStateError);
      expect(
        await snapshot(),
        before,
        reason: 'Corrupt preferences must not be silently reset',
      );
      await settings.setFinancialYearStartMonth(4);
      expect(await settings.financialYearStartMonth(), 4);
    });
  }

  test(
    'malformed persisted JSON surfaces an error without rewriting storage',
    () async {
      await storeRaw('{broken');
      final before = await snapshot();
      await expectLater(
        settings.read('financialYearStartMonth'),
        throwsFormatException,
      );
      await expectLater(
        settings.financialYearStartMonth(),
        throwsFormatException,
      );
      expect(await snapshot(), before);
    },
  );

  test(
    'settings and financial-year changes never alter ledger or audit history',
    () async {
      final clock = FixedClock(DateTime.utc(2024, 4, 2, 12));
      final ids = SequentialIdGenerator();
      final personal = PersonalRepository(database: db, clock: clock, ids: ids);
      final categories = CategoryRepository(
        database: db,
        clock: clock,
        ids: ids,
      );
      final bank = await personal.createAccount(
        name: 'Bank',
        type: AccountType.bank,
        openingDate: LocalDate(2024, 1, 1),
        openingBalance: const Money(500000),
      );
      final cash = await personal.createAccount(
        name: 'Cash',
        type: AccountType.cash,
        openingDate: LocalDate(2024, 1, 1),
      );
      final category = await categories.createCategory('Groceries');
      final expense = await personal.addManual(
        accountId: bank.id,
        date: LocalDate(2024, 3, 31),
        amount: const Money(10000),
        direction: EntryDirection.debit,
        kind: TransactionKind.expense,
        categoryId: category.id,
        narration: 'Before financial-year boundary',
      );
      await personal.editManual(
        id: expense.id,
        accountId: bank.id,
        date: expense.date,
        amount: expense.amount,
        direction: expense.direction,
        kind: expense.kind,
        categoryId: category.id,
        narration: 'Audited description',
        merchant: expense.merchant,
        note: expense.note,
      );
      await personal.addManual(
        accountId: bank.id,
        date: LocalDate(2024, 4, 1),
        amount: const Money(2500),
        direction: EntryDirection.credit,
        kind: TransactionKind.refund,
        originalTransactionId: expense.id,
      );
      await personal.move(
        fromAccountId: bank.id,
        toAccountId: cash.id,
        date: LocalDate(2024, 4, 1),
        amount: const Money(20000),
      );
      expect(await db.select(db.ledgerEntries).get(), hasLength(4));
      expect(await db.select(db.changeLogs).get(), isNotEmpty);
      final before = await snapshot(includeSettings: false);

      for (final month in [1, 4, 12, 1]) {
        await settings.setFinancialYearStartMonth(month);
        expect(await SettingsRepository(db).financialYearStartMonth(), month);
        expect(await snapshot(includeSettings: false), before);
      }
      await settings.write('preferences', {'theme': 'dark', 'currency': 'INR'});
      await settings.write('preferences', null);
      await rejectsUnchanged(
        () => settings.setFinancialYearStartMonth(0),
        isA<RangeError>(),
      );
      await rejectsUnchanged(
        () => settings.write('financialYearStartMonth', 'April'),
        isA<ArgumentError>(),
      );
      expect(await snapshot(includeSettings: false), before);
    },
  );

  group('AI settings', () {
    Future<void> storeRawAi(String key, String valueJson) => db
        .into(db.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion.insert(key: key, valueJson: valueJson),
        );

    test('default to disabled and no model without writing rows', () async {
      final before = await snapshot();
      expect(await settings.aiEnabled(), isFalse);
      expect(await settings.aiModel(), isNull);
      expect(await snapshot(), before);
    });

    test(
      'round-trips aiEnabled and aiModel including clearing to JSON null',
      () async {
        await settings.setAiEnabled(true);
        expect(await settings.aiEnabled(), isTrue);
        expect(await SettingsRepository(db).aiEnabled(), isTrue);

        await settings.setAiEnabled(false);
        expect(await settings.aiEnabled(), isFalse);

        await settings.setAiModel('gemini-2.5-flash');
        expect(await settings.aiModel(), 'gemini-2.5-flash');
        expect(await SettingsRepository(db).aiModel(), 'gemini-2.5-flash');

        await settings.setAiModel(null);
        expect(await settings.aiModel(), isNull);
        final row = await (db.select(
          db.appSettings,
        )..where((t) => t.key.equals('aiModel'))).getSingle();
        expect(row.valueJson, 'null');
      },
    );

    for (final raw in ['null', '1', '"true"', '[]', '{}']) {
      test('aiEnabled fails closed with StateError on stored $raw', () async {
        await storeRawAi('aiEnabled', raw);
        final before = await snapshot();
        await expectLater(
          settings.aiEnabled(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Invalid AI setting.',
            ),
          ),
        );
        expect(await snapshot(), before);
      });
    }

    for (final raw in ['true', '1', '[]', '{}']) {
      test('aiModel fails closed with StateError on stored $raw', () async {
        await storeRawAi('aiModel', raw);
        final before = await snapshot();
        await expectLater(
          settings.aiModel(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Invalid AI setting.',
            ),
          ),
        );
        expect(await snapshot(), before);
      });
    }
  });
}
