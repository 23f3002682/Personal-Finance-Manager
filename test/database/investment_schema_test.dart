import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/database/investment_tables.dart';
import 'package:flutter_test/flutter_test.dart';

// Investment schema (TASK-069, D-055): categories, instruments, holdings,
// exact columns and indexes. Transactions, CAS batches, valuations and prices
// are in investment_schema_txn_test.dart.

final _constraintFailure = isA<SqliteException>().having(
  (error) => error.resultCode,
  'SQLite constraint result code',
  19,
);

const _badDates = ['2024-02-30', '2024-2-01', ''];

void main() {
  late AppDatabase db;
  var serial = 0;

  Future<void> insert(String table, Map<String, Object?> values) =>
      db.customStatement(
        'INSERT INTO $table (${values.keys.join(', ')}) '
        'VALUES (${List.filled(values.length, '?').join(', ')})',
        values.values.toList(),
      );

  Future<void> reject(String table, Map<String, Object?> values) async {
    await expectLater(
      insert(table, values),
      throwsA(_constraintFailure),
      reason: '$table must reject $values',
    );
  }

  Future<int> count(String table) async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle())
          .read<int>('n');

  Future<List<String>> columnsOf(String table) async =>
      (await db.customSelect('PRAGMA table_info($table)').get())
          .map((r) => r.read<String>('name'))
          .toList();

  Map<String, Object?> category([Map<String, Object?> o = const {}]) => {
    'id': 'cat-${serial++}',
    'name': 'Funds',
    'asset_class': 'equity',
    ...o,
  };
  Map<String, Object?> instrument([Map<String, Object?> o = const {}]) => {
    'id': 'ins-${serial++}',
    'category_id': 'cat',
    'name': 'Synthetic Fund',
    'valuation_method': 'nav',
    ...o,
  };
  Map<String, Object?> holding([Map<String, Object?> o = const {}]) => {
    'id': 'hold-${serial++}',
    'instrument_id': 'ins',
    'account_ref': 'REF-${serial++}',
    'opened_on': '2024-01-15',
    ...o,
  };
  const terms = {
    'rate_bp': 725,
    'compounding': 'quarterly',
    'payout': 'cumulative',
  };

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await insert('instrument_categories', category({'id': 'cat'}));
    await insert('instrument_categories', category({'id': 'cat2'}));
    await insert('instruments', instrument({'id': 'ins'}));
    await insert('instruments', instrument({'id': 'ins2'}));
  });

  test('exact columns of all seven tables (no stored units, value or '
      'total)', () async {
    expect(await columnsOf('instrument_categories'), [
      'id',
      'name',
      'asset_class',
      'archived',
    ]);
    expect(await columnsOf('instruments'), [
      'id',
      'category_id',
      'name',
      'isin',
      'amfi_code',
      'symbol',
      'valuation_method',
      'archived',
    ]);
    expect(await columnsOf('holdings'), [
      'id',
      'owner_id',
      'instrument_id',
      'account_ref',
      'opened_on',
      'closed_on',
      'rate_bp',
      'maturity_date',
      'compounding',
      'payout',
    ]);
    expect(await columnsOf('cas_batches'), [
      'id',
      'owner_id',
      'file_hash',
      'cas_type',
      'period_start',
      'period_end',
      'status',
      'evidence_json',
      'created_at',
      'undone_at',
    ]);
    expect(await columnsOf('investment_txns'), [
      'id',
      'holding_id',
      'date',
      'type',
      'units_micro',
      'price_micro',
      'amount_paise',
      'source',
      'cas_batch_id',
      'ledger_entry_id',
      'evidence_json',
      'note',
      'created_at',
      'updated_at',
    ]);
    expect(await columnsOf('valuations'), [
      'id',
      'holding_id',
      'date',
      'value_paise',
      'note',
    ]);
    expect(await columnsOf('prices'), [
      'instrument_id',
      'date',
      'price_micro',
      'source',
    ]);
  });

  test('the eight investment indexes: columns, uniqueness and partial '
      'WHERE', () async {
    expect(investmentIndexes, hasLength(8));
    const expected = {
      'instrument_isin': (['isin'], true, 'WHERE isin IS NOT NULL'),
      'instrument_amfi': (['amfi_code'], true, 'WHERE amfi_code IS NOT NULL'),
      'instrument_category': (['category_id'], false, null),
      'holding_instrument': (['instrument_id'], false, null),
      'cas_live_hash': (
        ['owner_id', 'file_hash'],
        true,
        "WHERE status = 'committed'",
      ),
      'investment_txn_holding_date': (
        ['holding_id', 'date', 'id'],
        false,
        null,
      ),
      'investment_txn_ledger': (['ledger_entry_id'], false, null),
      'investment_txn_cas': (['cas_batch_id'], false, null),
    };
    for (final MapEntry(key: name, value: (columns, unique, where))
        in expected.entries) {
      final info = await db.customSelect('PRAGMA index_info($name)').get();
      expect(info.map((r) => r.read<String>('name')), columns, reason: name);
      final table = (await db
          .customSelect(
            "SELECT tbl_name, sql FROM sqlite_master WHERE type = 'index' "
            "AND name = '$name'",
          )
          .getSingle());
      final list = await db
          .customSelect('PRAGMA index_list(${table.read<String>('tbl_name')})')
          .get();
      final entry = list.singleWhere((r) => r.read<String>('name') == name);
      expect(entry.read<int>('unique') == 1, unique, reason: name);
      expect(entry.read<int>('partial') == 1, where != null, reason: name);
      final sql = table.read<String>('sql');
      if (where != null) expect(sql, endsWith(where), reason: name);
    }
  });

  group('instrument_categories', () {
    test('defaults: not archived', () async {
      await insert('instrument_categories', category({'id': 'c1'}));
      final row = await (db.select(
        db.instrumentCategories,
      )..where((c) => c.id.equals('c1'))).getSingle();
      expect(row.archived, isFalse);
      expect(row.assetClass, 'equity');
    });

    test('every asset class is accepted', () async {
      for (final assetClass in [
        'equity',
        'debt',
        'hybrid',
        'gold',
        'realEstate',
        'cash',
        'other',
      ]) {
        await insert(
          'instrument_categories',
          category({'asset_class': assetClass}),
        );
      }
    });

    test('blank names and unknown asset classes are refused', () async {
      for (final bad in [
        {'name': ''},
        {'name': '   '},
        {'asset_class': 'Equity'},
        {'asset_class': 'real_estate'},
        {'asset_class': 'rd'},
      ]) {
        await reject('instrument_categories', category(bad));
      }
    });
  });

  group('instruments', () {
    test('a full row with ISIN, AMFI code and symbol is accepted', () async {
      await insert(
        'instruments',
        instrument({
          'isin': 'INF000S01011',
          'amfi_code': '1234567890',
          'symbol': 'SYNIND',
        }),
      );
      final row = await (db.select(
        db.instruments,
      )..where((i) => i.isin.equals('INF000S01011'))).getSingle();
      expect(row.archived, isFalse);
    });

    test('every valuation method is accepted', () async {
      for (final method in [
        'nav',
        'price',
        'manual',
        'fd_accrual',
        'principal',
      ]) {
        await insert('instruments', instrument({'valuation_method': method}));
      }
    });

    test(
      'bad names, ISINs, AMFI codes, symbols and methods are refused',
      () async {
        for (final bad in [
          {'name': ''},
          {'name': '  '},
          {'isin': 'INF000S0101'}, // 11 chars
          {'isin': 'INF000S010111'}, // 13 chars
          {'isin': 'inf000s01011'}, // lower case
          {'isin': 'INF000S0101X'}, // last char a letter
          {'isin': '1NF000S01011'}, // first char a digit
          {'amfi_code': ''},
          {'amfi_code': '12a'},
          {'amfi_code': '12345678901'}, // 11 digits
          {'amfi_code': ' 123'},
          {'symbol': ' X'},
          {'symbol': 'X '},
          {'symbol': ''},
          {'valuation_method': 'NAV'},
          {'valuation_method': 'fd'},
          {'category_id': 'missing'},
        ]) {
          await reject('instruments', instrument(bad));
        }
      },
    );

    test('ISIN and AMFI code are unique when present', () async {
      await insert('instruments', instrument({'isin': 'INF000S01011'}));
      await reject('instruments', instrument({'isin': 'INF000S01011'}));
      await insert('instruments', instrument({'amfi_code': '900001'}));
      await reject('instruments', instrument({'amfi_code': '900001'}));
      // NULL codes never collide.
      await insert('instruments', instrument());
      await insert('instruments', instrument());
    });

    test('a category with instruments cannot be deleted', () async {
      await expectLater(
        db.customStatement(
          "DELETE FROM instrument_categories WHERE id = 'cat'",
        ),
        throwsA(_constraintFailure),
      );
    });
  });

  group('holdings', () {
    test('defaults: own profile; a plain holding has no terms', () async {
      await insert('holdings', holding({'id': 'h1'}));
      final row = await (db.select(
        db.holdings,
      )..where((h) => h.id.equals('h1'))).getSingle();
      expect(row.ownerId, defaultProfileId);
      expect(row.rateBp, isNull);
      expect(row.maturityDate, isNull);
    });

    test('account_ref has no default', () async {
      await reject('holdings', {
        'id': 'no-ref',
        'instrument_id': 'ins',
        'opened_on': '2024-01-15',
      });
    });

    test('account_ref must be trimmed and at most 40 characters', () async {
      await reject('holdings', holding({'account_ref': ' 123'}));
      await reject('holdings', holding({'account_ref': '123 '}));
      await reject('holdings', holding({'account_ref': 'A' * 41}));
      await insert('holdings', holding({'account_ref': 'A' * 40}));
      await insert('holdings', holding({'account_ref': ''}));
    });

    test('bad dates are refused on every date column', () async {
      for (final date in _badDates) {
        await reject('holdings', holding({'opened_on': date}));
        await reject('holdings', holding({'closed_on': date}));
        await reject('holdings', holding({'maturity_date': date}));
      }
    });

    test('closing before opening and maturity on the opening day are '
        'refused', () async {
      await reject('holdings', holding({'closed_on': '2024-01-14'}));
      await insert('holdings', holding({'closed_on': '2024-01-15'}));
      await reject('holdings', holding({'maturity_date': '2024-01-15'}));
      await insert('holdings', holding({'maturity_date': '2024-01-16'}));
    });

    test(
      'rate bounds, REAL rates and unknown term codes are refused',
      () async {
        await reject('holdings', holding({...terms, 'rate_bp': 0}));
        await reject('holdings', holding({...terms, 'rate_bp': 10001}));
        await reject('holdings', holding({...terms, 'rate_bp': 7.25}));
        await insert('holdings', holding({...terms, 'rate_bp': 1}));
        await insert('holdings', holding({...terms, 'rate_bp': 10000}));
        await reject('holdings', holding({...terms, 'compounding': 'monthly'}));
        await reject('holdings', holding({...terms, 'payout': 'monthly'}));
        await insert(
          'holdings',
          holding({...terms, 'compounding': 'none', 'payout': 'payout'}),
        );
      },
    );

    test('the three FD terms are all-or-none', () async {
      for (final partial in [
        {'rate_bp': 725},
        {'compounding': 'quarterly'},
        {'payout': 'cumulative'},
        {'rate_bp': 725, 'compounding': 'quarterly'},
        {'rate_bp': 725, 'payout': 'cumulative'},
        {'compounding': 'quarterly', 'payout': 'cumulative'},
      ]) {
        await reject('holdings', holding(partial));
        await reject(
          'holdings',
          holding({...partial, 'maturity_date': '2027-01-15'}),
        );
      }
      await insert('holdings', holding(terms));
    });

    test('a holding with only maturity_date is accepted (independent of the '
        'terms)', () async {
      await insert(
        'holdings',
        holding({'id': 'loan', 'maturity_date': '2026-05-01'}),
      );
      final row = await (db.select(
        db.holdings,
      )..where((h) => h.id.equals('loan'))).getSingle();
      expect(row.maturityDate, '2026-05-01');
      expect(row.rateBp, isNull);
    });

    test('one holding per owner, instrument and account_ref', () async {
      await insert('holdings', holding({'account_ref': 'FOLIO-1'}));
      await reject('holdings', holding({'account_ref': 'FOLIO-1'}));
      await insert('holdings', holding({'account_ref': ''}));
      await reject('holdings', holding({'account_ref': ''}));
      // The same ref on another instrument is another holding.
      await insert(
        'holdings',
        holding({'account_ref': 'FOLIO-1', 'instrument_id': 'ins2'}),
      );
      await insert(
        'holdings',
        holding({'account_ref': '', 'instrument_id': 'ins2'}),
      );
      await insert('profiles', {'id': 'other', 'name': 'Other'});
      await insert(
        'holdings',
        holding({'account_ref': 'FOLIO-1', 'owner_id': 'other'}),
      );
      expect(await count('holdings'), 5);
    });

    test('dangling owner and instrument are refused', () async {
      await reject('holdings', holding({'owner_id': 'missing'}));
      await reject('holdings', holding({'instrument_id': 'missing'}));
    });

    test('an instrument with a holding cannot be deleted', () async {
      await insert('holdings', holding());
      await expectLater(
        db.customStatement("DELETE FROM instruments WHERE id = 'ins'"),
        throwsA(_constraintFailure),
      );
      expect(await count('instruments'), 2);
    });
  });
}
