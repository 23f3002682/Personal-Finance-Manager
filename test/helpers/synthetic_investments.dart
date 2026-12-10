import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/data/default_instrument_categories.dart';
import 'package:expense_manager/features/investments/domain/cas_evidence.dart';

typedef _Row = Map<String, Object?>;

const _stamp = '2021-04-01T12:00:00.000Z';
const _sipPaise = 2500000;

/// Synthetic investments (TASK-069). Invented names, codes and numbers only.
///
/// Deterministic (no `Random`). Covers CAS and manual rows, a committed and an
/// undone batch, switches, a bonus, a sale, charges, dividends, a cumulative
/// FD, a closed FD, an interest-payout FD, a PPF with manual valuations, a
/// loan with only a maturity date, an archived category and instrument, and
/// a price cache (not backed up).
Map<String, List<Map<String, Object?>>> syntheticInvestments() {
  final categories = <_Row>[
    for (final category in defaultInstrumentCategories)
      {
        'id': category.id,
        'name': category.name,
        'asset_class': category.assetClass.wire,
      },
    {
      'id': 'syn-icat-archived',
      'name': 'Synthetic archived class',
      'asset_class': 'other',
      'archived': 1,
    },
  ];

  _Row instrument(
    String id,
    String category,
    String name,
    String method, {
    String? isin,
    String? amfi,
    String? symbol,
    bool archived = false,
  }) => {
    'id': id,
    'category_id': category,
    'name': name,
    'isin': isin,
    'amfi_code': amfi,
    'symbol': symbol,
    'valuation_method': method,
    'archived': archived ? 1 : 0,
  };
  final instruments = <_Row>[
    instrument(
      'syn-ins-flexi',
      'equity_mf',
      'Synthetic Flexi Cap Fund Direct Growth',
      'nav',
      isin: 'INF000S01011',
      amfi: '900001',
    ),
    instrument(
      'syn-ins-large',
      'equity_mf',
      'Synthetic Large Cap Fund Direct Growth',
      'nav',
      isin: 'INF000S01029',
      amfi: '900002',
    ),
    instrument(
      'syn-ins-stock',
      'stocks',
      'Synthetic Industries Ltd',
      'price',
      isin: 'INE000S01015',
      symbol: 'SYNIND',
    ),
    instrument('syn-ins-fd', 'fd', 'Synthetic Bank FD', 'fd_accrual'),
    instrument(
      'syn-ins-fd-payout',
      'fd',
      'Synthetic Bank FD (interest payout)',
      'principal',
    ),
    instrument('syn-ins-ppf', 'ppf', 'Synthetic PPF', 'manual'),
    instrument(
      'syn-ins-loan',
      'loans_given',
      'Synthetic loan to a company',
      'principal',
    ),
    instrument(
      'syn-ins-gold-old',
      'gold',
      'Synthetic Gold Fund (closed)',
      'nav',
      isin: 'INF000S01037',
      archived: true,
    ),
  ];

  final batches = <_Row>[
    {
      'id': 'syn-cas-2021',
      'file_hash': 'a' * 64,
      'cas_type': 'rta',
      'period_start': '2021-04-01',
      'period_end': '2023-03-31',
      'status': 'committed',
      'created_at': '2023-04-05T10:00:00.000Z',
    },
    {
      'id': 'syn-cas-undone',
      'file_hash': 'b' * 64,
      'cas_type': 'rta',
      'period_start': '2023-04-01',
      'period_end': '2023-09-30',
      'status': 'undone',
      'created_at': '2023-10-05T10:00:00.000Z',
      'undone_at': '2023-10-05T10:05:00.000Z',
    },
  ];

  _Row holding(
    String id,
    String instrumentId,
    String accountRef,
    String openedOn, {
    String? closedOn,
    int? rateBp,
    String? maturityDate,
    String? compounding,
    String? payout,
  }) => {
    'id': id,
    'instrument_id': instrumentId,
    'account_ref': accountRef,
    'opened_on': openedOn,
    'closed_on': closedOn,
    'rate_bp': rateBp,
    'maturity_date': maturityDate,
    'compounding': compounding,
    'payout': payout,
  };
  final holdings = <_Row>[
    holding(
      'syn-hold-flexi',
      'syn-ins-flexi',
      'SYN-FOLIO-0001234',
      '2021-04-10',
    ),
    holding(
      'syn-hold-large',
      'syn-ins-large',
      'SYN-FOLIO-0001234',
      '2023-10-16',
    ),
    holding(
      'syn-hold-stock',
      'syn-ins-stock',
      'SYN-DEMAT-12345678',
      '2022-01-03',
    ),
    holding(
      'syn-hold-fd',
      'syn-ins-fd',
      'SYN-FD-0001',
      '2023-04-01',
      rateBp: 725,
      maturityDate: '2026-04-01',
      compounding: 'quarterly',
      payout: 'cumulative',
    ),
    holding(
      'syn-hold-fd-old',
      'syn-ins-fd',
      'SYN-FD-0000',
      '2021-05-01',
      closedOn: '2022-05-01',
      rateBp: 650,
      maturityDate: '2022-05-01',
      compounding: 'quarterly',
      payout: 'cumulative',
    ),
    holding(
      'syn-hold-fd-payout',
      'syn-ins-fd-payout',
      'SYN-FD-0002',
      '2024-01-15',
      rateBp: 700,
      maturityDate: '2027-01-15',
      compounding: 'none',
      payout: 'payout',
    ),
    holding(
      'syn-hold-ppf',
      'syn-ins-ppf',
      'SYN-PPF-001',
      '2021-04-05',
      maturityDate: '2036-04-01',
    ),
    holding(
      'syn-hold-loan',
      'syn-ins-loan',
      '',
      '2021-06-01',
      maturityDate: '2026-05-01',
    ),
  ];

  final txns = <_Row>[];
  // CAS file rows are numbered 1, 2, 3… per batch, as the commit writes them.
  final casLines = <String, int>{};
  String? casEvidence(String? casBatch, String type) {
    if (casBatch == null) return null;
    if (type == 'opening') return jsonEncode(const {'derived': 'opening'});
    final n = casLines[casBatch] = (casLines[casBatch] ?? 0) + 1;
    return jsonEncode({'line': n, 'raw': 'SYNTH CAS ROW $n'});
  }

  void txn(
    String holdingId,
    String date,
    String type, {
    int? units,
    int? price,
    int? amount,
    String? casBatch,
  }) => txns.add({
    'id': 'syn-itx-${txns.length + 1}',
    'holding_id': holdingId,
    'date': date,
    'type': type,
    'units_micro': units,
    'price_micro': price,
    'amount_paise': amount,
    'source': casBatch == null ? 'manual' : 'cas',
    'cas_batch_id': casBatch,
    'evidence_json': ?casEvidence(casBatch, type),
    'created_at': _stamp,
    'updated_at': _stamp,
  });
  int value(int units, int price) =>
      valueOf(Units(units), UnitPrice(price)).paise;

  final prices = <_Row>[];
  for (var m = 0; m < 60; m++) {
    final year = 2021 + (3 + m) ~/ 12;
    final month = (3 + m) % 12 + 1;
    final price = 50000000 + m * 250000;
    // Cash paid is fixed; units are truncated to 3 decimals as a registrar does.
    final units = (_sipPaise * 10000000000 ~/ price) ~/ 1000 * 1000;
    final date = '$year-${_two(month)}-10';
    final batch = m < 24 ? 'syn-cas-2021' : null;
    txn(
      'syn-hold-flexi',
      date,
      'sip',
      units: units,
      price: price,
      amount: _sipPaise,
      casBatch: batch,
    );
    if (m < 24) {
      // Stamp duty on each CAS-imported purchase.
      txn('syn-hold-flexi', date, 'charge', amount: 125, casBatch: batch);
    }
    prices.add({
      'instrument_id': 'syn-ins-flexi',
      'date':
          '$year-${_two(month)}-${_two(LocalDate.daysInMonth(year, month))}',
      'price_micro': price,
      'source': 'amfi',
    });
  }
  txn(
    'syn-hold-flexi',
    '2023-10-16',
    'switch_out',
    units: 100000000,
    price: 60000000,
    amount: value(100000000, 60000000),
  );

  txn(
    'syn-hold-large',
    '2023-10-16',
    'switch_in',
    units: 75000000,
    price: 80000000,
    amount: value(75000000, 80000000),
  );
  txn(
    'syn-hold-large',
    '2024-03-15',
    'dividend_reinvest',
    units: 1234000,
    price: 81000000,
  );

  // Cost of the opening position is unknown: no price, no amount.
  txn('syn-hold-stock', '2022-01-03', 'opening', units: 100000000);
  // Bonus shares.
  txn('syn-hold-stock', '2023-06-15', 'adjust_add', units: 100000000);
  txn(
    'syn-hold-stock',
    '2024-02-01',
    'sell',
    units: 50000000,
    price: 1250000000,
    amount: value(50000000, 1250000000),
  );
  txn('syn-hold-stock', '2024-02-01', 'charge', amount: 1875);
  txn('syn-hold-stock', '2024-08-01', 'dividend_payout', amount: 150000);

  txn('syn-hold-fd', '2023-04-01', 'buy', amount: 50000000);

  txn('syn-hold-fd-old', '2021-05-01', 'buy', amount: 20000000);
  txn('syn-hold-fd-old', '2022-05-01', 'maturity', amount: 21331000);

  txn('syn-hold-fd-payout', '2024-01-15', 'buy', amount: 30000000);
  for (final date in const [
    '2024-04-15',
    '2024-07-15',
    '2024-10-15',
    '2025-01-15',
    '2025-04-15',
    '2025-07-15',
    '2025-10-15',
    '2026-01-15',
  ]) {
    txn('syn-hold-fd-payout', date, 'interest', amount: 525000);
  }

  for (var year = 2021; year <= 2025; year++) {
    txn('syn-hold-ppf', '$year-04-05', 'buy', amount: 15000000);
  }

  // A loan given: principal only, no units (D-055 j).
  txn('syn-hold-loan', '2021-06-01', 'opening', amount: 100000000);

  // The last valuation is before the 2025-04-05 deposit (carry-forward).
  final valuations = <_Row>[
    for (final (i, (date, paise)) in const [
      ('2022-03-31', 16065000),
      ('2023-03-31', 33300000),
      ('2024-03-31', 51500000),
      ('2025-03-31', 71000000),
    ].indexed)
      {
        'id': 'syn-val-${i + 1}',
        'holding_id': 'syn-hold-ppf',
        'date': date,
        'value_paise': paise,
        'note': 'Synthetic passbook',
      },
  ];

  // Invented closing prices; 2024-02-29 is a leap day.
  for (final (date, price) in const [
    ('2024-01-31', 1200000000),
    ('2024-02-29', 1250000000),
    ('2024-03-28', 1275000000),
  ]) {
    prices.add({
      'instrument_id': 'syn-ins-stock',
      'date': date,
      'price_micro': price,
      'source': 'nse',
    });
  }
  prices.add({
    'instrument_id': 'syn-ins-large',
    'date': '2024-03-15',
    'price_micro': 81000000,
    'source': 'cas',
  });

  // Each batch carries the v1 evidence its commit writes (TASK-090); undo
  // never rewrites it.
  for (final batch in batches) {
    batch['evidence_json'] = CasBatchEvidence(
      parserVersion: 'synthetic-v1',
      ready: 1,
      nothingToDo: 0,
      blocked: 0,
      blockedSchemes: const [],
      txnsCreated: txns.where((t) => t['cas_batch_id'] == batch['id']).length,
      duplicatesSkipped: 0,
      ignoredLines: 0,
      createdInstrumentIds: const [],
      createdHoldingIds: const [],
      insertedPrices: const [],
    ).toJsonString();
  }

  return {
    'instrument_categories': categories,
    'instruments': instruments,
    'holdings': holdings,
    'cas_batches': batches,
    'investment_txns': txns,
    'valuations': valuations,
    'prices': prices,
  };
}

String _two(int value) => value.toString().padLeft(2, '0');
