import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart';

/// Bank balances are signed account balances; card balances here are signed
/// outstanding debt (positive means money owed), not the ledger's negative debt.
enum StatementType { bank, creditCard }

final class ImportIssue {
  const ImportIssue(
    this.code,
    this.message, {
    this.rowOrdinal,
    this.blocking = true,
  });
  final String code;
  final String message;
  final int? rowOrdinal;
  final bool blocking;
  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    'rowOrdinal': rowOrdinal,
    'blocking': blocking,
  };
  factory ImportIssue.fromJson(Map<String, Object?> json) => ImportIssue(
    json['code']! as String,
    json['message']! as String,
    rowOrdinal: json['rowOrdinal'] as int?,
    blocking: json['blocking']! as bool,
  );
}

final class StatementMetadata {
  const StatementMetadata({
    this.type = StatementType.bank,
    this.openingBalance,
    this.closingBalance,
    this.totalDebits,
    this.totalCredits,
    this.periodStart,
    this.periodEnd,
  });
  final StatementType type;
  final Money? openingBalance, closingBalance, totalDebits, totalCredits;
  final LocalDate? periodStart, periodEnd;
  Map<String, Object?> toJson() => {
    'type': type.name,
    'openingBalance': openingBalance?.paise,
    'closingBalance': closingBalance?.paise,
    'totalDebits': totalDebits?.paise,
    'totalCredits': totalCredits?.paise,
    'periodStart': periodStart?.toIso(),
    'periodEnd': periodEnd?.toIso(),
  };
  factory StatementMetadata.fromJson(Map<String, Object?> json) =>
      StatementMetadata(
        type: StatementType.values.byName(json['type']! as String),
        openingBalance: _money(json['openingBalance']),
        closingBalance: _money(json['closingBalance']),
        totalDebits: _money(json['totalDebits']),
        totalCredits: _money(json['totalCredits']),
        periodStart: _date(json['periodStart']),
        periodEnd: _date(json['periodEnd']),
      );
}

/// Immutable extracted evidence. Unreadable cells stay null with a blocking
/// issue, rather than becoming zero or an invented date. Ordinals are unique
/// within the statement, in chronological processing order, starting at zero.
final class ParsedRow {
  ParsedRow({
    required this.ordinal,
    required this.narration,
    this.date,
    this.amount,
    this.direction,
    this.reference,
    this.runningBalance,
    this.sourcePage,
    this.sourceLine,
    Map<String, String> raw = const {},
    List<ImportIssue> issues = const [],
  }) : raw = Map.unmodifiable(raw),
       issues = List.unmodifiable(issues) {
    if (ordinal < 0) throw ArgumentError('Row ordinal must be nonnegative.');
  }
  final int ordinal;
  final String narration;
  final LocalDate? date;
  final Money? amount;
  final EntryDirection? direction;
  final String? reference;
  final Money? runningBalance;
  final int? sourcePage, sourceLine;
  final Map<String, String> raw;
  final List<ImportIssue> issues;
  bool get isValid =>
      date != null &&
      amount != null &&
      amount!.isPositive &&
      direction != null &&
      !issues.any((i) => i.blocking);
  Map<String, Object?> toJson() => {
    'ordinal': ordinal,
    'narration': narration,
    'date': date?.toIso(),
    'amount': amount?.paise,
    'direction': direction?.name,
    'reference': reference,
    'runningBalance': runningBalance?.paise,
    'sourcePage': sourcePage,
    'sourceLine': sourceLine,
    'raw': raw,
    'issues': issues.map((i) => i.toJson()).toList(),
  };
  factory ParsedRow.fromJson(Map<String, Object?> json) => ParsedRow(
    ordinal: json['ordinal']! as int,
    narration: json['narration']! as String,
    date: _date(json['date']),
    amount: _money(json['amount']),
    direction: json['direction'] == null
        ? null
        : EntryDirection.values.byName(json['direction']! as String),
    reference: json['reference'] as String?,
    runningBalance: _money(json['runningBalance']),
    sourcePage: json['sourcePage'] as int?,
    sourceLine: json['sourceLine'] as int?,
    raw: (json['raw']! as Map<String, Object?>).map(
      (k, v) => MapEntry(k, v! as String),
    ),
    issues: (json['issues']! as List<Object?>)
        .map((v) => ImportIssue.fromJson(Map<String, Object?>.from(v! as Map)))
        .toList(),
  );
}

/// Due amounts and payment due date extracted from a credit card statement.
final class CardDueInfo {
  /// Creates a [CardDueInfo] value.
  const CardDueInfo({this.totalDue, this.minimumDue, this.dueDate});

  final Money? totalDue;
  final Money? minimumDue;
  final LocalDate? dueDate;

  /// Encodes card due details to JSON.
  Map<String, Object?> toJson() => {
    'totalDue': totalDue?.paise,
    'minimumDue': minimumDue?.paise,
    'dueDate': dueDate?.toIso(),
  };

  /// Decodes card due details from JSON.
  factory CardDueInfo.fromJson(Map<String, Object?> json) => CardDueInfo(
    totalDue: _money(json['totalDue']),
    minimumDue: _money(json['minimumDue']),
    dueDate: _date(json['dueDate']),
  );
}

final class ParsedStatement {
  ParsedStatement({
    required this.parserId,
    required this.metadata,
    required List<ParsedRow> rows,
    List<ImportIssue> issues = const [],
    this.cardDue,
  }) : rows = List.unmodifiable(rows),
       issues = List.unmodifiable(issues) {
    if (parserId.trim().isEmpty ||
        rows.map((r) => r.ordinal).toSet().length != rows.length) {
      throw ArgumentError(
        'A versioned parser ID and unique row ordinals are required.',
      );
    }
  }
  final String parserId;
  final StatementMetadata metadata;
  final List<ParsedRow> rows;
  final List<ImportIssue> issues;
  final CardDueInfo? cardDue;
}

Money? _money(Object? value) => value == null ? null : Money(value as int);
LocalDate? _date(Object? value) =>
    value == null ? null : LocalDate.parse(value as String);
