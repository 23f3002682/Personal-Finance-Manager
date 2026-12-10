import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';

// Investment schema (TASK-069, D-055): CAS batches, transactions, valuations
// and the price cache. Categories, instruments, holdings, columns and indexes
// are in investment_schema_test.dart.

final _constraintFailure = isA<SqliteException>().having(
  (error) => error.resultCode,
  'SQLite constraint result code',
  19,
);

const _stamp = '2024-02-29T10:00:00.000Z';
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

  Map<String, Object?> batch([Map<String, Object?> o = const {}]) => {
    'id': 'cas-${serial++}',
    'file_hash': 'c' * 64,
    'cas_type': 'rta',
    'period_start': '2024-01-01',
    'period_end': '2024-03-31',
    'status': 'undone',
    'created_at': _stamp,
    'undone_at': _stamp,
    ...o,
  };
  Map<String, Object?> txn([Map<String, Object?> o = const {}]) => {
    'id': 'itx-${serial++}',
    'holding_id': 'hold',
    'date': '2024-02-29',
    'type': 'buy',
    'units_micro': 1000000,
    'price_micro': 50000000,
    'amount_paise': 5000,
    'source': 'manual',
    'created_at': _stamp,
    'updated_at': _stamp,
    ...o,
  };
  Map<String, Object?> valuation([Map<String, Object?> o = const {}]) => {
    'id': 'val-${serial++}',
    'holding_id': 'hold',
    'date': '2024-03-31',
    'value_paise': 100000,
    ...o,
  };
  Map<String, Object?> price([Map<String, Object?> o = const {}]) => {
    'instrument_id': 'ins',
    'date': '2024-02-${10 + serial++ % 19}',
    'price_micro': 50000000,
    'source': 'amfi',
    ...o,
  };

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await insert('instrument_categories', {
      'id': 'cat',
      'name': 'Funds',
      'asset_class': 'equity',
    });
    for (final id in ['ins', 'ins-priced']) {
      await insert('instruments', {
        'id': id,
        'category_id': 'cat',
        'name': 'Synthetic Fund',
        'valuation_method': 'nav',
      });
    }
    await insert('holdings', {
      'id': 'hold',
      'instrument_id': 'ins',
      'account_ref': 'FOLIO-1',
      'opened_on': '2024-01-15',
    });
    await insert(
      'cas_batches',
      batch({'id': 'live', 'status': 'committed', 'undone_at': null}),
    );
    await insert('accounts', {
      'id': 'bank',
      'name': 'Bank',
      'type': 'bank',
      'opening_date': '2024-01-01',
    });
    await insert('ledger_entries', {
      'id': 'entry',
      'account_id': 'bank',
      'date': '2024-02-29',
      'amount_paise': 5000,
      'direction': 'debit',
      'kind': 'investment',
      'created_at': _stamp,
      'updated_at': _stamp,
    });
  });

  group('cas_batches', () {
    test('defaults: own profile, empty evidence', () async {
      final row = await (db.select(
        db.casBatches,
      )..where((b) => b.id.equals('live'))).getSingle();
      expect(row.ownerId, defaultProfileId);
      expect(row.evidenceJson, '{}');
    });

    test('status has no default', () async {
      final row = batch()..remove('status');
      row['undone_at'] = null;
      await reject('cas_batches', row);
    });

    test('bad hashes, codes, periods and status pairs are refused', () async {
      for (final bad in [
        {'file_hash': 'C' * 64},
        {'file_hash': 'c' * 63},
        {'file_hash': 'c' * 65},
        {'file_hash': '${'c' * 63}g'},
        {'cas_type': 'nsdl'},
        {'status': 'staged'},
        {'period_end': '2023-12-31'},
        {'status': 'undone', 'undone_at': null},
        {'status': 'committed', 'file_hash': 'd' * 64},
        {'owner_id': 'missing'},
      ]) {
        await reject('cas_batches', batch(bad));
      }
      for (final date in _badDates) {
        await reject('cas_batches', batch({'period_start': date}));
        await reject('cas_batches', batch({'period_end': date}));
      }
      // A one-day period is fine.
      await insert('cas_batches', batch({'period_end': '2024-01-01'}));
    });

    test('one committed batch per owner and hash; undone ones never '
        'collide', () async {
      final committed = {'status': 'committed', 'undone_at': null};
      await reject('cas_batches', batch(committed));
      // Committed + undone with the same hash.
      await insert('cas_batches', batch());
      await insert('cas_batches', batch());
      await insert('profiles', {'id': 'other', 'name': 'Other'});
      await insert('cas_batches', batch({...committed, 'owner_id': 'other'}));
      expect(await count('cas_batches'), 4);
    });
  });

  group('investment_txns', () {
    test('defaults: empty evidence and note; no stored position', () async {
      await insert('investment_txns', txn({'id': 't1'}));
      final row = await (db.select(
        db.investmentTxns,
      )..where((t) => t.id.equals('t1'))).getSingle();
      expect(row.evidenceJson, '{}');
      expect(row.note, '');
      expect(row.ledgerEntryId, isNull);
    });

    test('every type is accepted', () async {
      for (final type in [
        'buy',
        'sip',
        'sell',
        'switch_in',
        'switch_out',
        'dividend_reinvest',
        'dividend_payout',
        'interest',
        'maturity',
        'charge',
        'opening',
        'adjust_add',
        'adjust_remove',
      ]) {
        await insert('investment_txns', txn({'type': type}));
      }
    });

    test('bad types, units, prices, amounts and sources are refused', () async {
      for (final bad in [
        {'type': 'bonus'},
        {'type': 'BUY'},
        {'units_micro': 0},
        {'units_micro': -1},
        {'units_micro': 1.5},
        {'price_micro': 0},
        {'price_micro': -1},
        {'price_micro': 1.5},
        {'amount_paise': -1},
        {'amount_paise': 1.5},
        {'units_micro': null},
        {'source': 'import'},
        {'source': 'cas'},
        {'cas_batch_id': 'live'},
      ]) {
        await reject('investment_txns', txn(bad));
      }
      for (final date in _badDates) {
        await reject('investment_txns', txn({'date': date}));
      }
    });

    test('amount 0, NULL units with NULL price, and a CAS row with its '
        'batch are accepted', () async {
      await insert('investment_txns', txn({'amount_paise': 0}));
      await insert(
        'investment_txns',
        txn({'units_micro': null, 'price_micro': null}),
      );
      await insert(
        'investment_txns',
        txn({'source': 'cas', 'cas_batch_id': 'live'}),
      );
      await insert(
        'investment_txns',
        txn({'amount_paise': null, 'price_micro': null}),
      );
      expect(await count('investment_txns'), 4);
    });

    test('dangling holding, batch and ledger entry are refused', () async {
      await reject('investment_txns', txn({'holding_id': 'missing'}));
      await reject(
        'investment_txns',
        txn({'source': 'cas', 'cas_batch_id': 'missing'}),
      );
      await reject('investment_txns', txn({'ledger_entry_id': 'missing'}));
    });

    test('a linked ledger entry, a used batch and a holding with '
        'transactions cannot be deleted', () async {
      await insert(
        'investment_txns',
        txn({
          'ledger_entry_id': 'entry',
          'source': 'cas',
          'cas_batch_id': 'live',
        }),
      );
      for (final sql in [
        "DELETE FROM ledger_entries WHERE id = 'entry'",
        "DELETE FROM cas_batches WHERE id = 'live'",
        "DELETE FROM holdings WHERE id = 'hold'",
      ]) {
        await expectLater(
          db.customStatement(sql),
          throwsA(_constraintFailure),
          reason: sql,
        );
      }
      expect(await count('investment_txns'), 1);
    });
  });

  group('valuations', () {
    test('defaults: empty note; value 0 is accepted', () async {
      await insert('valuations', valuation({'id': 'v1', 'value_paise': 0}));
      final row = await (db.select(
        db.valuations,
      )..where((v) => v.id.equals('v1'))).getSingle();
      expect(row.note, '');
    });

    test('bad values, dates, holdings and duplicates are refused', () async {
      await reject('valuations', valuation({'value_paise': -1}));
      await reject('valuations', valuation({'value_paise': 1.5}));
      await reject('valuations', valuation({'holding_id': 'missing'}));
      for (final date in _badDates) {
        await reject('valuations', valuation({'date': date}));
      }
      await insert('valuations', valuation());
      await reject('valuations', valuation());
      await insert('valuations', valuation({'date': '2024-04-30'}));
      expect(await count('valuations'), 2);
    });
  });

  group('prices', () {
    test('a valid price is accepted for every source', () async {
      for (final source in ['amfi', 'bse', 'nse', 'cas']) {
        await insert('prices', price({'source': source}));
      }
      expect(await count('prices'), 4);
    });

    test('bad prices, sources, dates, instruments and duplicates are '
        'refused', () async {
      for (final bad in [
        {'price_micro': 0},
        {'price_micro': -1},
        {'price_micro': 1.5},
        {'source': 'manual'},
        {'instrument_id': 'missing'},
      ]) {
        await reject('prices', price(bad));
      }
      for (final date in _badDates) {
        await reject('prices', price({'date': date}));
      }
      await insert('prices', price({'date': '2024-02-29'}));
      await reject('prices', price({'date': '2024-02-29'}));
      // The same date on another instrument is another price.
      await insert(
        'prices',
        price({'date': '2024-02-29', 'instrument_id': 'ins-priced'}),
      );
    });

    test('deleting an instrument removes its prices (cache)', () async {
      await insert('prices', price({'instrument_id': 'ins-priced'}));
      await insert('prices', price({'instrument_id': 'ins-priced'}));
      await insert('prices', price());
      await db.customStatement(
        "DELETE FROM instruments WHERE id = 'ins-priced'",
      );
      expect(await count('prices'), 1);
    });
  });
}
