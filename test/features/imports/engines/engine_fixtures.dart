import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/personal/domain/models.dart';

ParsedRow parsedRow({
  int ordinal = 0,
  String? date = '2026-09-10',
  int? amount = 100,
  EntryDirection? direction = EntryDirection.debit,
  String narration = 'Corner shop',
  String? reference,
  int? balance,
  List<ImportIssue> issues = const [],
}) => ParsedRow(
  ordinal: ordinal,
  date: date == null ? null : LocalDate.parse(date),
  amount: amount == null ? null : Money(amount),
  direction: direction,
  narration: narration,
  reference: reference,
  runningBalance: balance == null ? null : Money(balance),
  issues: issues,
);

ParsedStatement statement({
  List<ParsedRow> rows = const [],
  StatementType type = StatementType.bank,
  int? opening = 1000,
  int? closing = 900,
  int? debits,
  int? credits,
  String? start = '2026-09-01',
  String? end = '2026-09-30',
  List<ImportIssue> issues = const [],
}) => ParsedStatement(
  parserId: 'test/v1',
  metadata: StatementMetadata(
    type: type,
    openingBalance: opening == null ? null : Money(opening),
    closingBalance: closing == null ? null : Money(closing),
    totalDebits: debits == null ? null : Money(debits),
    totalCredits: credits == null ? null : Money(credits),
    periodStart: start == null ? null : LocalDate.parse(start),
    periodEnd: end == null ? null : LocalDate.parse(end),
  ),
  rows: rows,
  issues: issues,
);

LedgerTransaction ledgerEntry({
  String id = 'existing',
  String accountId = 'bank',
  String date = '2026-09-10',
  int amount = 100,
  EntryDirection direction = EntryDirection.debit,
  TransactionKind kind = TransactionKind.unclassified,
  String source = 'statement',
  String? batch = 'batch-1',
  String? link,
  String? original,
  String narration = 'User edited narration',
}) => LedgerTransaction(
  id: id,
  accountId: accountId,
  date: LocalDate.parse(date),
  amount: Money(amount),
  direction: direction,
  kind: kind,
  source: source,
  importBatchId: batch,
  linkGroupId: link,
  originalTransactionId: original,
  narration: narration,
  createdAt: DateTime.utc(2026, 9, 10),
  updatedAt: DateTime.utc(2026, 9, 11),
);

Account account(String id, AccountType type) =>
    Account(id: id, name: id, type: type, openingDate: LocalDate(2026, 1, 1));
