import 'package:expense_manager/core/database/app_database.dart';

/// Extra synthetic rows covering every entry kind, account type and boundary
/// the 5-year history lacks (TASK-093). Run after `seedSyntheticHistory(db)`.
///
/// Synthetic only (no real data). Amounts are paise.
Future<void> seedReportExtras(AppDatabase db) async {
  // dart format off
  final entries = <_Entry>[
    ('rx-reimb-1', 'syn-bank', '2022-07-14', 'credit', 'reimbursement', 350000, 'travel', null, null),
    ('rx-reimb-2', 'syn-cash', '2024-03-31', 'credit', 'reimbursement', 12000, null, null, null),
    ('rx-adj-1', 'syn-bank', '2022-09-30', 'credit', 'adjustment', 1234, null, null, null),
    ('rx-adj-2', 'syn-card', '2023-01-01', 'debit', 'adjustment', 999, null, null, null),
    ('rx-uncl-1', 'syn-bank', '2023-03-31', 'debit', 'unclassified', 45000, null, null, null),
    ('rx-uncl-2', 'rx-wallet', '2023-06-15', 'credit', 'unclassified', 7000, null, null, null),
    ('rx-inv-redeem', 'syn-bank', '2024-11-20', 'credit', 'investment', 2000000, null, null, null),
    ('rx-wallet-exp', 'rx-wallet', '2023-07-01', 'debit', 'expense', 25000, 'food_delivery', null, null),
    ('rx-wallet-exp-uncat', 'rx-wallet', '2023-07-02', 'debit', 'expense', 1500, null, null, null),
    ('rx-card-refund-uncat', 'syn-card', '2023-08-05', 'credit', 'refund', 4000, null, null, null),
    ('rx-wallet-reimb', 'rx-wallet', '2023-08-10', 'credit', 'reimbursement', 2500, null, null, null),
    ('rx-income-nosrc', 'syn-cash', '2022-12-25', 'credit', 'income', 100000, 'gifts_received', null, null),
    ('rx-leap', 'syn-cash', '2024-02-29', 'debit', 'expense', 2900, 'groceries', null, null),
    ('rx-last', 'syn-bank', '2026-03-31', 'debit', 'expense', 100, 'other', null, null),
    ('rx-bank2-inc', 'rx-bank2', '2024-04-01', 'credit', 'income', 500000, 'salary', null, 'syn-income-salary'),
    ('rx-bank2-exp', 'rx-bank2', '2024-04-30', 'debit', 'expense', 20000, 'fees_charges', null, null),
    ('rx-tr1-debit', 'syn-bank', '2022-01-30', 'debit', 'transfer', 300000, null, 'rx-link-tr1', null),
    ('rx-tr1-credit', 'syn-cash', '2022-02-02', 'credit', 'transfer', 300000, null, 'rx-link-tr1', null),
    ('rx-cp1-debit', 'syn-bank', '2023-03-29', 'debit', 'cardPayment', 150000, null, 'rx-link-cp1', null),
    ('rx-cp1-credit', 'syn-card', '2023-04-03', 'credit', 'cardPayment', 150000, null, 'rx-link-cp1', null),
    ('rx-tr2-debit', 'syn-bank', '2023-06-20', 'debit', 'transfer', 100000, null, 'rx-link-tr2', null),
    ('rx-tr2-credit', 'rx-wallet', '2023-06-20', 'credit', 'transfer', 100000, null, 'rx-link-tr2', null),
  ];
  // dart format on
  await db.batch((batch) {
    for (final account in const [
      ('rx-wallet', 'wallet', 50000, '2023-06-15'),
      ('rx-bank2', 'bank', -30000, '2024-04-01'),
    ]) {
      batch.customStatement(
        'INSERT INTO accounts (id, name, type, opening_paise, opening_date) '
        'VALUES (?, ?, ?, ?, ?)',
        [
          account.$1,
          'Synthetic ${account.$1}',
          account.$2,
          account.$3,
          account.$4,
        ],
      );
    }
    for (final link in const [
      ('rx-link-tr1', 'transfer'),
      ('rx-link-cp1', 'cardPayment'),
      ('rx-link-tr2', 'transfer'),
    ]) {
      batch.customStatement(
        'INSERT INTO movement_links (id, kind) VALUES (?, ?)',
        [link.$1, link.$2],
      );
    }
    for (final e in entries) {
      final stamp = '${e.$3}T12:00:00.000Z';
      batch.customStatement(
        'INSERT INTO ledger_entries (id, account_id, date, direction, kind, '
        'amount_paise, category_id, link_group_id, income_source_id, '
        'owner_id, source, created_at, updated_at) '
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'default', 'manual', ?, ?)",
        [e.$1, e.$2, e.$3, e.$4, e.$5, e.$6, e.$7, e.$8, e.$9, stamp, stamp],
      );
    }
  });
}

/// (id, account, date, direction, kind, paise, category, link, income source)
typedef _Entry = (
  String,
  String,
  String,
  String,
  String,
  int,
  String?,
  String?,
  String?,
);
