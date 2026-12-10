import '../../../core/money/money.dart';
import '../../personal/domain/ledger_calculator.dart';
import '../../personal/domain/models.dart';
import 'facts.dart';
import 'flags.dart';
import 'period.dart';
import 'spend_view.dart';

/// Entries grouped by merchant text, account type, kind and direction.
final class MerchantFact {
  /// Creates a fact; throws [ArgumentError] on a blank (non-null) merchant, a
  /// non-positive amount or a count below one.
  MerchantFact({
    required this.merchant,
    required this.accountType,
    required this.kind,
    required this.direction,
    required this.amount,
    required this.count,
  }) {
    _requireNullOrNonblank(merchant, 'merchant');
    _requireAmountAndCount(amount, count);
  }

  /// The merchant text exactly as stored; null when the entries have none.
  final String? merchant;

  /// The type of the entries' account.
  final AccountType accountType;

  /// The entry kind.
  final TransactionKind kind;

  /// Debit or credit.
  final EntryDirection direction;

  /// The group's sum (always positive).
  final Money amount;

  /// The group's number of entries.
  final int count;
}

/// Entries grouped by tag, account type, kind and direction.
final class TagFact {
  /// Creates a fact; throws [ArgumentError] on a blank tag id, a non-positive
  /// amount or a count below one.
  TagFact({
    required this.tagId,
    required this.accountType,
    required this.kind,
    required this.direction,
    required this.amount,
    required this.count,
  }) {
    if (tagId.trim().isEmpty) {
      throw ArgumentError('tagId must not be blank');
    }
    _requireAmountAndCount(amount, count);
  }

  /// The tag.
  final String tagId;

  /// The type of the entries' account.
  final AccountType accountType;

  /// The entry kind.
  final TransactionKind kind;

  /// Debit or credit.
  final EntryDirection direction;

  /// The group's sum (always positive).
  final Money amount;

  /// The group's number of entries.
  final int count;
}

/// Net spending at one merchant.
final class MerchantSpend {
  /// Creates a line.
  MerchantSpend({
    required this.merchant,
    required this.amount,
    required this.count,
  });

  /// The merchant text; null means "(no merchant)" (the label is the UI's).
  final String? merchant;

  /// Net spending (negative when refunds exceed spending).
  final Money amount;

  /// Entries that count for spending.
  final int count;
}

/// Net spending of one period (purchases view) by merchant.
final class MerchantSpending {
  /// Creates the result; [lines] is copied unmodifiable.
  MerchantSpending({
    required this.period,
    required this.tagId,
    required List<MerchantSpend> lines,
    required this.total,
    required this.flags,
  }) : lines = List.unmodifiable(lines);

  /// The period covered.
  final ReportPeriod period;

  /// The tag the entries were limited to, if any.
  final String? tagId;

  /// The lines, largest first, "(no merchant)" last.
  final List<MerchantSpend> lines;

  /// Every qualifying entry counted once.
  final Money total;

  /// The period-level flags (never filtered by tag).
  final ReportFlags flags;
}

/// Net spending under one tag.
final class TagSpend {
  /// Creates a line.
  TagSpend({required this.tagId, required this.amount, required this.count});

  /// The tag.
  final String tagId;

  /// Net spending (negative when refunds exceed spending).
  final Money amount;

  /// Entries that count for spending.
  final int count;
}

/// Net spending of one period (purchases view) per tag.
///
/// Tags overlap (an entry with two tags is in both), so there is no total.
final class TagSpending {
  /// Creates the result; [lines] is copied unmodifiable.
  TagSpending({
    required this.period,
    required List<TagSpend> lines,
    required this.flags,
  }) : lines = List.unmodifiable(lines);

  /// The period covered.
  final ReportPeriod period;

  /// The lines, largest first.
  final List<TagSpend> lines;

  /// The period-level flags.
  final ReportFlags flags;
}

/// Groups [facts] by exact merchant text; [tagId] only labels the result (the
/// facts are already limited to it).
MerchantSpending buildMerchantSpending({
  required ReportPeriod period,
  required Iterable<MerchantFact> facts,
  required ReportFlags flags,
  String? tagId,
}) {
  final groups = <String?, _Group>{};
  final all = <Money>[];
  for (final fact in facts) {
    final sign = _purchasesSign(fact.kind, fact.accountType, fact.direction);
    if (sign == 0) continue;
    final amount = fact.amount * sign;
    groups.putIfAbsent(fact.merchant, _Group.new).add(amount, fact.count);
    all.add(amount);
  }
  final lines = [
    for (final MapEntry(key: merchant, value: group) in groups.entries)
      MerchantSpend(
        merchant: merchant,
        amount: group.amount,
        count: group.count,
      ),
  ]..sort(_compareMerchants);
  return MerchantSpending(
    period: period,
    tagId: tagId,
    lines: lines,
    total: reportSum(all),
    flags: flags,
  );
}

/// Groups [facts] by tag; the same entry counts under each of its tags.
TagSpending buildTagSpending({
  required ReportPeriod period,
  required Iterable<TagFact> facts,
  required ReportFlags flags,
}) {
  final groups = <String, _Group>{};
  for (final fact in facts) {
    final sign = _purchasesSign(fact.kind, fact.accountType, fact.direction);
    if (sign == 0) continue;
    groups
        .putIfAbsent(fact.tagId, _Group.new)
        .add(fact.amount * sign, fact.count);
  }
  final lines = [
    for (final MapEntry(key: tagId, value: group) in groups.entries)
      TagSpend(tagId: tagId, amount: group.amount, count: group.count),
  ]..sort(_compareTags);
  return TagSpending(period: period, lines: lines, flags: flags);
}

final class _Group {
  final _amounts = <Money>[];
  int count = 0;

  void add(Money amount, int entries) {
    _amounts.add(amount);
    count += entries;
  }

  Money get amount => reportSum(_amounts);
}

int _purchasesSign(
  TransactionKind kind,
  AccountType accountType,
  EntryDirection direction,
) => spendSign(LedgerView.purchases, kind, accountType, direction);

int _compareMerchants(MerchantSpend a, MerchantSpend b) {
  final aNone = a.merchant == null;
  final bNone = b.merchant == null;
  if (aNone != bNone) return aNone ? 1 : -1;
  final c = b.amount.paise.compareTo(a.amount.paise);
  if (c != 0) return c;
  return aNone ? 0 : a.merchant!.compareTo(b.merchant!);
}

int _compareTags(TagSpend a, TagSpend b) {
  final c = b.amount.paise.compareTo(a.amount.paise);
  return c != 0 ? c : a.tagId.compareTo(b.tagId);
}

void _requireNullOrNonblank(String? value, String name) {
  if (value != null && value.trim().isEmpty) {
    throw ArgumentError('$name must not be blank');
  }
}

void _requireAmountAndCount(Money amount, int count) {
  if (!amount.isPositive) throw ArgumentError('amount must be positive');
  if (count < 1) throw ArgumentError('count must be at least 1');
}
