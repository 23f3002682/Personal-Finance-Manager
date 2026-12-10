import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/domain/import_draft.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/data/default_categories.dart';
import 'package:expense_manager/features/personal/domain/models.dart';
import 'package:expense_manager/features/rules/domain/rule.dart';
import 'package:expense_manager/features/rules/domain/rule_codec.dart';

import 'synthetic_budgets.dart';
import 'synthetic_close.dart';
import 'synthetic_investments.dart';
import 'synthetic_tags.dart';

typedef _Row = Map<String, Object?>;

const _firstYear = 2021;
const _firstMonthIndex = 3; // April, zero-based.
const _expensesPerMonth = 240;
const _bankExpenses = 150;
const _cardExpenses = 60; // The remaining 30 are cash.
const _refundsPerMonth = 3;
const _changeLogCount = 20;

// All amounts are integer paise.
const _openingBankPaise = 10000000;
const _openingLoanPaise = -200000000;
const _salaryPaise = 15000000;
const _emiPaise = 4500000;
const _sipPaise = 2500000;
const _loanInterestPaise = 1200000;
const _cardBillPaise = 10000000;
const _bankInterestPaise = 25000;
const _seedStamp = '2021-04-01T12:00:00.000Z';
// Realistic mode: a loan the EMI does not pay off within the demo's 68 months.
const _realisticLoanPaise = -300000000;

/// Demo Kit account names (realistic mode only).
const _realisticAccountNames = {
  'syn-bank': 'Primary Savings (Demo)',
  'syn-cash': 'Cash Wallet (Demo)',
  'syn-card': 'Everyday Credit Card (Demo)',
  'syn-loan': 'Home Loan (Demo)',
};

/// Deterministic multi-year ledger for scale tests. Synthetic only (no real data).
///
/// [realistic] is for the Demo Kit only (Tab S8+ walkthrough DEMO-1): the same
/// rows and random draws, but believable balances (spending an eighth as
/// large, the card bill paying the card in full, a month-end ATM top-up
/// covering cash spending, a loan that is never overpaid). The default keeps
/// every scale and identity test's data exactly as it was.
///
/// Uses raw batched inserts for speed. Returns the row count of every table.
Future<Map<String, int>> seedSyntheticHistory(
  AppDatabase db, {
  int months = 60,
  int seed = 42,
  bool realistic = false,
}) async {
  final random = Random(seed);
  final tables = <String, List<_Row>>{
    for (final name in _insertOrder) name: <_Row>[],
  };

  for (final category in defaultCategories) {
    tables['categories']!.add({
      'id': category.id,
      'name': category.name,
      'type': category.type.name,
      'parent_id': category.parentId,
    });
  }
  final expenseCategories = [
    for (final c in defaultCategories)
      if (c.type == CategoryType.expense) c.id,
  ];
  // An archived category, so one rule points at a target that is archived.
  tables['categories']!.add({
    'id': 'syn-cat-archived',
    'name': 'Synthetic archived',
    'type': 'expense',
    'parent_id': null,
    'archived': 1,
  });
  for (final source in const [
    ('syn-income-salary', 'Synthetic Employer', 'salary', 0),
    ('syn-income-interest', 'Synthetic Bank interest', 'interest', 0),
    // Archived, but the first month's salary still uses it.
    ('syn-income-old-employer', 'Synthetic Old Employer', 'salary', 1),
  ]) {
    tables['income_sources']!.add({
      'id': source.$1,
      'name': source.$2,
      'type': source.$3,
      'archived': source.$4,
    });
  }
  tables['rules']!.addAll([
    _ruleRow(
      'syn-rule-manual',
      'Synthetic shop groceries',
      RuleSource.manual,
      [
        NarrationContains('SYNTH SHOP'),
        const DirectionIs(EntryDirection.debit),
      ],
      RuleActions(kind: TransactionKind.expense, categoryId: 'groceries'),
      priority: 10,
    ),
    _ruleRow(
      'syn-rule-learned',
      'Synthetic shop',
      RuleSource.learned,
      [PayeeEquals('synth shop')],
      RuleActions(
        kind: TransactionKind.expense,
        categoryId: 'shopping',
        merchant: 'Synthetic shop',
      ),
    ),
    _ruleRow(
      'syn-rule-interest',
      'Synthetic bank interest',
      RuleSource.learned,
      [
        NarrationContains('SYNTH INTEREST CREDIT'),
        const DirectionIs(EntryDirection.credit),
      ],
      RuleActions(
        kind: TransactionKind.income,
        categoryId: 'interest_income',
        incomeSourceId: 'syn-income-interest',
      ),
    ),
    _ruleRow(
      'builtin.test_swiggy',
      'Swiggy',
      RuleSource.builtin,
      [PayeeEquals('swiggy')],
      RuleActions(kind: TransactionKind.expense, categoryId: 'food_delivery'),
      priority: -10,
    ),
    _ruleRow(
      'syn-rule-disabled',
      'Synthetic loan interest (off)',
      RuleSource.manual,
      [NarrationStartsWith('SYNTH LOAN')],
      RuleActions(kind: TransactionKind.expense, categoryId: 'loan_interest'),
      enabled: false,
    ),
    _ruleRow(
      'syn-rule-archived-category',
      'Synthetic archived target',
      RuleSource.manual,
      [NarrationContains('SYNTH ARCHIVED')],
      RuleActions(
        kind: TransactionKind.expense,
        categoryId: 'syn-cat-archived',
      ),
    ),
  ]);
  for (final account in [
    ('syn-bank', 'bank', _openingBankPaise),
    ('syn-cash', 'cash', 0),
    ('syn-card', 'creditCard', 0),
    ('syn-loan', 'loan', realistic ? _realisticLoanPaise : _openingLoanPaise),
  ]) {
    tables['accounts']!.add({
      'id': account.$1,
      // Realistic mode shows clean, readable names in the Demo Kit.
      'name': realistic
          ? _realisticAccountNames[account.$1]!
          : 'Synthetic ${account.$2}',
      'type': account.$2,
      'opening_paise': account.$3,
      'opening_date': '2021-04-01',
      // The bank and card accounts hold the synthetic imports, so they are
      // tracked by statement like real ones (D-044).
      if (account.$1 == 'syn-bank' || account.$1 == 'syn-card')
        'tracking': 'statement',
      if (account.$1 == 'syn-bank') 'number_last4': '4321',
    });
  }

  for (final profile in [
    (
      'syn-profile-bank-csv',
      'Synthetic Bank CSV',
      'Synthetic Bank',
      'bank',
      'csv',
      _csvConfig(balance: true),
      'date,narration,debit,credit,balance',
      'manual',
    ),
    (
      'syn-profile-bank-xlsx',
      'Synthetic Bank XLSX',
      'Synthetic Bank',
      'bank',
      'xlsx',
      _csvConfig(balance: true),
      'date|narration|debit|credit|balance',
      'manual',
    ),
    (
      'syn-profile-card-csv',
      'Synthetic Card CSV',
      'Synthetic Card',
      'creditCard',
      'csv',
      _csvConfig(balance: false),
      'date,narration,debit,credit',
      'ai',
    ),
    (
      'syn-profile-card-pdf',
      'Synthetic Card PDF',
      'Synthetic Card',
      'creditCard',
      'pdf',
      _cardPdfConfig(),
      'pdf-v1-card',
      'manual',
    ),
  ]) {
    tables['bank_profiles']!.add({
      'id': profile.$1,
      'name': profile.$2,
      'institution': profile.$3,
      'statement_type': profile.$4,
      'source_format': profile.$5,
      'config_json': profile.$6,
      'signature': profile.$7,
      'origin': profile.$8,
      'archived': 0,
      'created_at': '2021-04-01T12:00:00.000Z',
      'updated_at': '2021-04-01T12:00:00.000Z',
    });
  }

  // Recurring schedules of several types. Amounts live only in the changes.
  void schedule(
    String id,
    String type,
    String name, {
    int day = 1,
    String account = 'syn-bank',
    String? counterAccount,
    String? category,
    String? incomeSource,
    String? holding,
    String? matchKey,
    int toleranceBp = 0,
    String start = '2021-04',
    String? end,
    bool active = true,
    required Map<String, int> amounts,
  }) {
    tables['recurring_schedules']!.add({
      'id': id,
      'type': type,
      'name': name,
      'day_of_month': day,
      'account_id': account,
      'counter_account_id': counterAccount,
      'category_id': category,
      'income_source_id': incomeSource,
      'holding_id': holding,
      'match_key': matchKey,
      'amount_tolerance_bp': toleranceBp,
      'start_month': start,
      'end_month': end,
      'active': active ? 1 : 0,
      'created_at': _seedStamp,
      'updated_at': _seedStamp,
    });
    for (final amount in amounts.entries) {
      tables['schedule_changes']!.add({
        'schedule_id': id,
        'effective_month': amount.key,
        'amount_paise': amount.value,
      });
    }
  }

  // Two later amount changes: from 2022-04 the schedule expects more than the
  // ledger's SIP entries pay, so those matched months differ in amount.
  schedule(
    'syn-sched-sip',
    'sip',
    'Synthetic SIP',
    day: 10,
    holding: 'syn-hold-flexi',
    amounts: {
      '2021-04': _sipPaise,
      '2022-04': _sipPaise + 500000,
      '2023-04': _sipPaise + 1000000,
    },
  );
  schedule(
    'syn-sched-salary',
    'salary',
    'Synthetic salary',
    category: 'salary',
    incomeSource: 'syn-income-salary',
    matchKey: 'synth salary',
    amounts: {'2021-04': _salaryPaise},
  );
  schedule(
    'syn-sched-emi',
    'emi',
    'Synthetic loan EMI',
    day: 5,
    counterAccount: 'syn-loan',
    amounts: {'2021-04': _emiPaise},
  );
  // Never matched: every month stays pending (computed, not stored).
  schedule(
    'syn-sched-subscription',
    'subscription',
    'Synthetic streaming',
    day: 31,
    account: 'syn-card',
    toleranceBp: 1500,
    amounts: {'2021-04': 49900},
  );
  schedule(
    'syn-sched-income',
    'income',
    'Synthetic bank interest',
    day: 28,
    category: 'interest_income',
    incomeSource: 'syn-income-interest',
    matchKey: 'synth interest credit',
    amounts: {'2021-04': _bankInterestPaise},
  );
  schedule(
    'syn-sched-ended',
    'rent',
    'Synthetic old rent',
    day: 3,
    end: '2022-03',
    amounts: {'2021-04': 2000000},
  );
  schedule(
    'syn-sched-inactive',
    'insurance',
    'Synthetic paused insurance',
    day: 15,
    start: '2022-01',
    active: false,
    amounts: {'2022-01': 1500000},
  );

  final ledger = tables['ledger_entries']!;
  final entryIds = <String>[];
  var shop = 0;
  // Realistic mode: card and cash spending not yet paid or topped up.
  var cardDue = 0;
  var cashDue = 0;

  for (var m = 0; m < months; m++) {
    final monthStart = ledger.length;
    final year = _firstYear + (_firstMonthIndex + m) ~/ 12;
    final month = (_firstMonthIndex + m) % 12 + 1;
    final tag = '$year${_two(month)}';
    final daysInMonth = DateTime.utc(year, month + 1, 0).day;
    String date(int day) => '$year-${_two(month)}-${_two(day)}';
    String stamp(String day) => '${day}T12:00:00.000Z';

    _Row entry(
      String id, {
      required String account,
      required String day,
      required int paise,
      required String direction,
      required String kind,
      String? category,
      String? link,
      String? original,
      String? batch,
      String? source,
      String narration = '',
      String? merchant,
      String? rule,
      String? incomeSource,
      bool reviewed = false,
    }) {
      entryIds.add(id);
      return {
        'id': id,
        'account_id': account,
        'date': day,
        'amount_paise': paise,
        'direction': direction,
        'kind': kind,
        'category_id': category,
        'link_group_id': link,
        'original_transaction_id': original,
        'import_batch_id': batch,
        'narration': narration,
        'source': source ?? (batch == null ? 'manual' : 'import'),
        'created_at': stamp(day),
        'updated_at': stamp(day),
        'merchant': merchant,
        'note': '',
        'reviewed': reviewed ? 1 : 0,
        'rule_id': rule,
        'income_source_id': incomeSource,
      };
    }

    ledger
      ..add(
        // Manual income with a source; the first month still uses the
        // archived old employer.
        entry(
          'syn-salary-$tag',
          account: 'syn-bank',
          day: date(1),
          paise: _salaryPaise,
          direction: 'credit',
          kind: 'income',
          category: 'salary',
          narration: 'SYNTH SALARY',
          incomeSource: m == 0
              ? 'syn-income-old-employer'
              : 'syn-income-salary',
        ),
      )
      ..add(
        entry(
          'syn-sip-$tag',
          account: 'syn-bank',
          day: date(10),
          paise: _sipPaise,
          direction: 'debit',
          kind: 'investment',
          narration: 'SYNTH SIP',
        ),
      )
      ..add(
        entry(
          'syn-interest-$tag',
          account: 'syn-loan',
          day: date(5),
          paise: _loanInterestPaise,
          direction: 'debit',
          kind: 'expense',
          category: 'loan_interest',
          narration: 'SYNTH LOAN INTEREST',
        ),
      );
    for (final movement in [
      ('emi', 'transfer', 5, 'syn-bank', 'syn-loan', _emiPaise),
      ('card-bill', 'cardPayment', 20, 'syn-bank', 'syn-card', _cardBillPaise),
    ]) {
      final linkId = 'syn-${movement.$1}-link-$tag';
      final day = date(movement.$3);
      tables['movement_links']!.add({'id': linkId, 'kind': movement.$2});
      for (final leg in [('debit', movement.$4), ('credit', movement.$5)]) {
        ledger.add(
          entry(
            'syn-${movement.$1}-${leg.$1}-$tag',
            account: leg.$2,
            day: day,
            paise: movement.$6,
            direction: leg.$1,
            kind: movement.$2,
            link: linkId,
            narration: 'SYNTH ${movement.$1.toUpperCase()}',
          ),
        );
      }
    }

    final batches = <String, String>{};
    for (final account in const ['bank', 'card']) {
      final id = 'syn-batch-$account-$tag';
      batches[account] = id;
      tables['import_batches']!.add({
        'id': id,
        'account_id': 'syn-$account',
        'file_hash': crypto.sha256
            .convert(utf8.encode('syn-$account-$year-${_two(month)}'))
            .toString(),
        'parser_id': 'synthetic/v1',
        'status': 'committed',
        'statement_type': account == 'card' ? 'creditCard' : 'bank',
        'reconcile_status': 'reconciled',
        'period_start': date(1),
        'period_end': date(daysInMonth),
        'evidence_json': _batchEvidence(
          type: account == 'card'
              ? StatementType.creditCard
              : StatementType.bank,
          start: date(1),
          end: date(daysInMonth),
        ),
        'created_at': stamp(date(daysInMonth)),
        'committed_at': stamp(date(daysInMonth)),
      });
    }

    // Imported income classified by a learned rule, with its income source.
    final interestId = 'syn-interest-credit-$tag';
    ledger.add(
      entry(
        interestId,
        account: 'syn-bank',
        day: date(28),
        paise: _bankInterestPaise,
        direction: 'credit',
        kind: 'income',
        category: 'interest_income',
        batch: batches['bank'],
        narration: 'SYNTH INTEREST CREDIT',
        rule: 'syn-rule-interest',
        incomeSource: 'syn-income-interest',
      ),
    );
    tables['import_rows']!.add({
      'id': 'syn-row-bank-$tag-interest',
      'batch_id': batches['bank'],
      'ordinal': _expensesPerMonth + 10,
      'evidence_json': _rowEvidence(
        _expensesPerMonth + 10,
        date: date(28),
        narration: 'SYNTH INTEREST CREDIT',
        paise: _bankInterestPaise,
        direction: EntryDirection.credit,
      ),
      'decision_json': _createDecision,
      'issues_json': '[]',
      'ledger_entry_id': interestId,
    });

    // Schedule outcomes. The newest two months have no row at all: they are
    // pending, which is computed, never stored.
    void outcome(String scheduleId, {String? entryId}) {
      tables['expected_entries']!.add({
        'id': 'syn-outcome-${scheduleId.substring(10)}-$tag',
        'schedule_id': scheduleId,
        'month': '$year-${_two(month)}',
        'status': entryId == null ? 'skipped' : 'matched',
        'ledger_entry_id': entryId,
        'created_at': stamp(date(daysInMonth)),
      });
    }

    if (m < months - 2) {
      outcome('syn-sched-sip', entryId: 'syn-sip-$tag');
      // One salary month was skipped by the user.
      outcome('syn-sched-salary', entryId: m == 5 ? null : 'syn-salary-$tag');
      // The EMI outcome points at the bank leg of the transfer.
      if (m < 12) outcome('syn-sched-emi', entryId: 'syn-emi-debit-$tag');
      // Matched to an imported entry of a committed batch.
      if (m < 24) outcome('syn-sched-income', entryId: interestId);
    }
    if (m == 2) outcome('syn-sched-ended');

    final expenses = <_Row>[];
    final ordinals = {'bank': 0, 'card': 0};
    for (var i = 0; i < _expensesPerMonth; i++) {
      final account = i < _bankExpenses
          ? 'bank'
          : i < _bankExpenses + _cardExpenses
          ? 'card'
          : 'cash';
      final n = shop++;
      final drawn = 5000 + random.nextInt(495001); // 50.00 to 5,000.00
      final paise = realistic ? drawn ~/ 8 : drawn;
      final day = date(1 + random.nextInt(daysInMonth));
      final id = 'syn-exp-$tag-${i.toString().padLeft(3, '0')}';
      final batch = batches[account];
      // Every tenth bank expense carries the learned rule that classified it
      // (every twentieth already reviewed). The other imported expenses are
      // classified with no rule_id, like an entry whose rule was deleted.
      final ruleClassified = account == 'bank' && i % 10 == 0;
      final row = entry(
        id,
        account: 'syn-$account',
        day: day,
        paise: paise,
        direction: 'debit',
        kind: 'expense',
        category: expenseCategories[random.nextInt(expenseCategories.length)],
        batch: batch,
        narration: 'SYNTH SHOP $n',
        merchant: 'Shop ${n % 50}',
        rule: ruleClassified ? 'syn-rule-learned' : null,
        reviewed: ruleClassified && i % 20 == 0,
      );
      expenses.add(row);
      ledger.add(row);
      if (batch != null) {
        final ordinal = ordinals[account]!;
        ordinals[account] = ordinal + 1;
        tables['import_rows']!.add({
          'id': 'syn-row-$account-$tag-$ordinal',
          'batch_id': batch,
          'ordinal': ordinal,
          'evidence_json': _rowEvidence(
            ordinal,
            date: day,
            narration: 'SYNTH SHOP $n',
            paise: paise,
            direction: EntryDirection.debit,
            // Same random draws in the same order as before.
            balance: 1000000 + random.nextInt(90000000),
            raw: _syntheticText(random, 200),
          ),
          'decision_json': _createDecision,
          'issues_json': '[]',
          'ledger_entry_id': id,
        });
      }
    }

    // Distinct originals, so no expense can be refunded beyond its amount.
    final originals = List<int>.generate(_expensesPerMonth, (i) => i)
      ..shuffle(random);
    for (var r = 0; r < _refundsPerMonth; r++) {
      final original = expenses[originals[r]];
      final amount = original['amount_paise']! as int;
      ledger.add(
        entry(
          'syn-refund-$tag-$r',
          account: original['account_id']! as String,
          day: original['date']! as String,
          paise: 1 + random.nextInt(amount),
          direction: 'credit',
          kind: 'refund',
          category: original['category_id'] as String?,
          original: original['id']! as String,
          narration: 'SYNTH REFUND',
        ),
      );
    }

    if (m == 0) {
      // Cross-batch paired card payment (2 days apart across bank & card).
      final pairLinkId = 'syn-paired-cp-link-$tag';
      tables['movement_links']!.add({'id': pairLinkId, 'kind': 'cardPayment'});
      ledger
        ..add(
          entry(
            'syn-paired-cp-debit-$tag',
            account: 'syn-bank',
            day: date(18),
            paise: 2500000,
            direction: 'debit',
            kind: 'cardPayment',
            link: pairLinkId,
            batch: batches['bank'],
            narration: 'SYNTH PAIRED CARD BILL',
          ),
        )
        ..add(
          entry(
            'syn-paired-cp-credit-$tag',
            account: 'syn-card',
            day: date(20),
            paise: 2500000,
            direction: 'credit',
            kind: 'cardPayment',
            link: pairLinkId,
            batch: batches['card'],
            narration: 'SYNTH PAIRED CARD CREDIT',
          ),
        );
      final bankOrd = ordinals['bank']!;
      tables['import_rows']!.add({
        'id': 'syn-row-bank-$tag-$bankOrd',
        'batch_id': batches['bank'],
        'ordinal': bankOrd,
        'evidence_json': _rowEvidence(
          bankOrd,
          date: date(18),
          narration: 'SYNTH PAIRED CARD BILL',
          paise: 2500000,
          direction: EntryDirection.debit,
        ),
        'decision_json': _createDecision,
        'issues_json': '[]',
        'ledger_entry_id': 'syn-paired-cp-debit-$tag',
      });
      final cardOrd = ordinals['card']!;
      tables['import_rows']!.add({
        'id': 'syn-row-card-$tag-$cardOrd',
        'batch_id': batches['card'],
        'ordinal': cardOrd,
        'evidence_json': _rowEvidence(
          cardOrd,
          date: date(20),
          narration: 'SYNTH PAIRED CARD CREDIT',
          paise: 2500000,
          direction: EntryDirection.credit,
        ),
        'decision_json': _createDecision,
        'issues_json': '[]',
        'ledger_entry_id': 'syn-paired-cp-credit-$tag',
      });

      // Derived cash counter-leg from an imported ATM withdrawal.
      final atmLinkId = 'syn-atm-cash-link-$tag';
      tables['movement_links']!.add({'id': atmLinkId, 'kind': 'transfer'});
      ledger
        ..add(
          entry(
            'syn-atm-bank-$tag',
            account: 'syn-bank',
            day: date(12),
            paise: 500000,
            direction: 'debit',
            kind: 'transfer',
            link: atmLinkId,
            batch: batches['bank'],
            narration: 'SYNTH ATM WITHDRAWAL',
          ),
        )
        ..add(
          entry(
            'syn-atm-cash-$tag',
            account: 'syn-cash',
            day: date(12),
            paise: 500000,
            direction: 'credit',
            kind: 'transfer',
            link: atmLinkId,
            batch: batches['bank'],
            source: 'derived',
            narration: 'SYNTH ATM WITHDRAWAL',
          ),
        );
      final atmOrd = bankOrd + 1;
      tables['import_rows']!.add({
        'id': 'syn-row-bank-$tag-$atmOrd',
        'batch_id': batches['bank'],
        'ordinal': atmOrd,
        'evidence_json': _rowEvidence(
          atmOrd,
          date: date(12),
          narration: 'SYNTH ATM WITHDRAWAL',
          paise: 500000,
          direction: EntryDirection.debit,
        ),
        // The derived cash counter-leg: a transfer to the cash account.
        'decision_json': _decision(
          RowDecision(
            action: RowAction.create,
            movement: RowMovement(
              kind: TransactionKind.transfer,
              counterAccountId: 'syn-cash',
            ),
          ),
        ),
        'issues_json': '[]',
        'ledger_entry_id': 'syn-atm-bank-$tag',
      });

      // An acceptedIncomplete batch carrying matched_entry_id rows.
      final incompleteBatchId = 'syn-batch-incomplete-$tag';
      tables['import_batches']!.add({
        'id': incompleteBatchId,
        'account_id': 'syn-bank',
        'file_hash': crypto.sha256
            .convert(utf8.encode('syn-incomplete-bank-$year-${_two(month)}'))
            .toString(),
        'parser_id': 'synthetic/v1',
        'profile_id': 'syn-profile-bank-csv',
        'status': 'committed',
        'statement_type': 'bank',
        'reconcile_status': 'acceptedIncomplete',
        'period_start': date(1),
        'period_end': date(15),
        'opening_paise': _openingBankPaise,
        'closing_paise': _openingBankPaise + 100000,
        'evidence_json': _batchEvidence(
          type: StatementType.bank,
          start: date(1),
          end: date(15),
          opening: _openingBankPaise,
          closing: _openingBankPaise + 100000,
        ),
        'created_at': '${date(16)}T12:00:00.000Z',
        'committed_at': '${date(16)}T12:00:00.000Z',
      });
      tables['import_rows']!
        ..add({
          'id': 'syn-row-inc-$tag-0',
          'batch_id': incompleteBatchId,
          'ordinal': 0,
          'evidence_json': _rowEvidence(
            0,
            date: date(1),
            narration: 'SYNTH SALARY',
            paise: _salaryPaise,
            direction: EntryDirection.credit,
          ),
          'decision_json': _decision(
            RowDecision(
              action: RowAction.skipDuplicate,
              matchedEntryId: 'syn-salary-$tag',
            ),
          ),
          'issues_json': '[]',
          'matched_entry_id': 'syn-salary-$tag',
        })
        ..add({
          'id': 'syn-row-inc-$tag-1',
          'batch_id': incompleteBatchId,
          'ordinal': 1,
          'evidence_json': _rowEvidence(
            1,
            date: expenses.first['date']! as String,
            narration: expenses.first['narration']! as String,
            paise: expenses.first['amount_paise']! as int,
            direction: EntryDirection.debit,
          ),
          'decision_json': _decision(
            RowDecision(
              action: RowAction.adoptExisting,
              matchedEntryId: 'syn-exp-$tag-000',
            ),
          ),
          'issues_json': '[]',
          'matched_entry_id': 'syn-exp-$tag-000',
        });
    }

    if (realistic) {
      final due = _settleRealistically(
        ledger,
        from: monthStart,
        tag: tag,
        monthEnd: date(daysInMonth),
        entry: entry,
        links: tables['movement_links']!,
        cardDue: cardDue,
        cashDue: cashDue,
      );
      cardDue = due.card;
      cashDue = due.cash;
    }
  }

  if (entryIds.isNotEmpty) {
    final stride = max(1, entryIds.length ~/ _changeLogCount);
    for (var i = 0; i < _changeLogCount; i++) {
      final id = entryIds[(i * stride) % entryIds.length];
      tables['change_logs']!.add({
        'id': 'syn-change-$i',
        'entity_type': 'transaction',
        'entity_id': id,
        'action': 'edit',
        'previous_json': jsonEncode({'note': _syntheticText(random, 180)}),
        'created_at': '2026-03-31T12:00:00.000Z',
      });
    }
  }

  final tagged = syntheticTags(tables['ledger_entries']!);
  tables['tags']!.addAll(tagged.tags);
  tables['entry_tags']!.addAll(tagged.links);

  final budgets = syntheticBudgets(months: months);
  tables['budget_templates']!.addAll(budgets.templates);
  tables['budgets']!.addAll(budgets.budgets);
  tables['networth_snapshots']!.addAll(syntheticCloseRecords(months: months));

  for (final entry in syntheticInvestments().entries) {
    tables[entry.key]!.addAll(entry.value);
  }

  // Link each manual flexi-cap SIP to its same-day ₹25,000 bank debit: a valid
  // one-transaction group (TASK-086). The CAS months carry an extra stamp-duty
  // charge, so they stay unlinked.
  final ledgerIds = {for (final row in tables['ledger_entries']!) row['id']};
  for (final row in tables['investment_txns']!) {
    if (row['holding_id'] != 'syn-hold-flexi' ||
        row['type'] != 'sip' ||
        row['source'] != 'manual') {
      continue;
    }
    final date = row['date']! as String;
    final entryId = 'syn-sip-${date.substring(0, 4)}${date.substring(5, 7)}';
    if (ledgerIds.contains(entryId)) row['ledger_entry_id'] = entryId;
  }

  await db.batch((batch) {
    for (final name in _insertOrder) {
      for (final row in tables[name]!) {
        batch.customStatement(_insertSql(name, row.keys), row.values.toList());
      }
    }
  });

  return {
    for (final table in db.allTables)
      table.actualTableName:
          (await db
                  .customSelect(
                    'SELECT COUNT(*) AS n FROM "${table.actualTableName}"',
                  )
                  .getSingle())
              .read<int>('n'),
  };
}

/// Realistic mode, once per month: the card bill (already in [ledger]) pays
/// the card's spending to date in full, and a month-end ATM transfer tops cash
/// up by its spending (rounded up to ₹500). Returns what is left due on the
/// card and in cash, carried into the next month.
({int card, int cash}) _settleRealistically(
  List<_Row> ledger, {
  required int from,
  required String tag,
  required String monthEnd,
  required _Row Function(
    String id, {
    required String account,
    required String day,
    required int paise,
    required String direction,
    required String kind,
    String? link,
    String narration,
  })
  entry,
  required List<_Row> links,
  required int cardDue,
  required int cashDue,
}) {
  final billIds = {'syn-card-bill-debit-$tag', 'syn-card-bill-credit-$tag'};
  for (final row in ledger.sublist(from)) {
    final paise = row['amount_paise']! as int;
    final signed = row['direction'] == 'debit' ? paise : -paise;
    if (row['account_id'] == 'syn-card' && !billIds.contains(row['id'])) {
      cardDue += signed;
    }
    if (row['account_id'] == 'syn-cash') cashDue += signed;
  }
  // amount_paise must stay positive: a ₹1 minimum bill carries any credit.
  final bill = cardDue > 100 ? cardDue : 100;
  for (final row in ledger.sublist(from)) {
    if (billIds.contains(row['id'])) row['amount_paise'] = bill;
  }
  cardDue -= bill;

  if (cashDue > 0) {
    final topUp = (cashDue + 49999) ~/ 50000 * 50000;
    final link = 'syn-demo-atm-link-$tag';
    links.add({'id': link, 'kind': 'transfer'});
    for (final (direction, account) in [
      ('debit', 'syn-bank'),
      ('credit', 'syn-cash'),
    ]) {
      ledger.add(
        entry(
          'syn-demo-atm-$direction-$tag',
          account: account,
          day: monthEnd,
          paise: topUp,
          direction: direction,
          kind: 'transfer',
          link: link,
          narration: 'SYNTH ATM TOP-UP',
        ),
      );
    }
    cashDue -= topUp;
  }
  return (card: cardDue, cash: cashDue);
}

// Parents before children; every foreign-key target before its referrers.
const _insertOrder = [
  'categories',
  'budget_templates',
  'budgets',
  'networth_snapshots',
  'accounts',
  'bank_profiles',
  'import_batches',
  'movement_links',
  'income_sources',
  'tags',
  'rules',
  'ledger_entries',
  'import_rows',
  'instrument_categories',
  'instruments',
  'cas_batches',
  'holdings',
  'recurring_schedules',
  'schedule_changes',
  'expected_entries',
  'entry_tags',
  'investment_txns',
  'valuations',
  'prices',
  'change_logs',
];

/// A `rules` row whose JSON and `condition_key` come from the real codec.
_Row _ruleRow(
  String id,
  String name,
  RuleSource source,
  List<RuleCondition> conditions,
  RuleActions actions, {
  int priority = 0,
  bool enabled = true,
}) {
  final rule = Rule(
    id: id,
    name: name,
    source: source,
    priority: priority,
    enabled: enabled,
    conditions: conditions,
    actions: actions,
  );
  return {
    'id': rule.id,
    'name': rule.name,
    'source': rule.source.name,
    'priority': rule.priority,
    'enabled': rule.enabled ? 1 : 0,
    'conditions_json': jsonEncode(encodeConditions(rule.conditions)),
    'actions_json': jsonEncode(encodeActions(rule.actions)),
    'condition_key': rule.conditionKey,
    'created_at': _seedStamp,
    'updated_at': _seedStamp,
  };
}

String _insertSql(String table, Iterable<String> columns) =>
    'INSERT INTO "$table" (${columns.map((c) => '"$c"').join(',')}) '
    'VALUES (${List.filled(columns.length, '?').join(',')})';

String _two(int value) => value.toString().padLeft(2, '0');

// Import JSON in the shapes the app writes: restore decodes it (TASK-076).

/// `bank_profiles.config_json` of a sheet profile, by header name.
String _csvConfig({required bool balance}) => jsonEncode({
  'kind': 'csv',
  'config': CsvMapping(
    dateColumn: 'date',
    narrationColumn: 'narration',
    debitColumn: 'debit',
    creditColumn: 'credit',
    balanceColumn: balance ? 'balance' : null,
  ).toJson(),
});

/// `bank_profiles.config_json` of the credit card PDF profile.
String _cardPdfConfig() => jsonEncode({
  'kind': 'pdf',
  'config': PdfLayout(
    statementType: StatementType.creditCard,
    columns: [
      LayoutColumn(field: LayoutField.date, left: 10, right: 80),
      LayoutColumn(field: LayoutField.narration, left: 80, right: 300),
      LayoutColumn(field: LayoutField.debit, left: 300, right: 360),
      LayoutColumn(field: LayoutField.credit, left: 360, right: 420),
    ],
  ).toJson(),
});

/// A committed batch's `evidence_json`, shaped like the repository's.
String _batchEvidence({
  required StatementType type,
  required String start,
  required String end,
  int? opening,
  int? closing,
}) => jsonEncode({
  'parserId': 'synthetic/v1',
  'metadata': StatementMetadata(
    type: type,
    openingBalance: opening == null ? null : Money(opening),
    closingBalance: closing == null ? null : Money(closing),
    periodStart: LocalDate.parse(start),
    periodEnd: LocalDate.parse(end),
  ).toJson(),
  'issues': const <Object?>[],
  'summary': {'openingChange': false},
});

/// An `import_rows.evidence_json` from a real [ParsedRow].
String _rowEvidence(
  int ordinal, {
  required String date,
  required String narration,
  required int paise,
  required EntryDirection direction,
  int? balance,
  String? raw,
}) => jsonEncode(
  ParsedRow(
    ordinal: ordinal,
    narration: narration,
    date: LocalDate.parse(date),
    amount: Money(paise),
    direction: direction,
    runningBalance: balance == null ? null : Money(balance),
    raw: {'line': raw ?? narration},
  ).toJson(),
);

String _decision(RowDecision decision) => jsonEncode(decision.toJson());

/// The default decision of a row that created its entry.
final _createDecision = _decision(RowDecision(action: RowAction.create));

String _syntheticText(Random random, int length) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ';
  return String.fromCharCodes(
    List.generate(
      length,
      (_) => alphabet.codeUnitAt(random.nextInt(alphabet.length)),
    ),
  );
}
