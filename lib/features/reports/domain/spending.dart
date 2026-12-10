import '../../../core/money/money.dart';
import '../../personal/domain/ledger_calculator.dart';
import 'facts.dart';
import 'flags.dart';
import 'period.dart';
import 'report_errors.dart';
import 'spend_view.dart';

/// Net spending on one child category.
final class ChildSpend {
  /// Creates a child amount.
  ChildSpend({required this.categoryId, required this.amount});

  /// The child category.
  final String categoryId;

  /// Its net spending (negative when refunds exceed spending).
  final Money amount;
}

/// Net spending on one top-level category, its own entries kept apart from
/// its children's.
final class CategorySpend {
  /// Creates a line; [children] is copied unmodifiable.
  CategorySpend({
    required this.categoryId,
    required this.own,
    required List<ChildSpend> children,
    required this.childrenTotal,
    required this.total,
  }) : children = List.unmodifiable(children);

  /// The top-level category, or null for "Uncategorized".
  final String? categoryId;

  /// Entries on the top-level category itself.
  final Money own;

  /// Each child's amount.
  final List<ChildSpend> children;

  /// Sum of [children].
  final Money childrenTotal;

  /// [own] + [childrenTotal].
  final Money total;
}

/// Net spending of one period (purchases view) by top-level category.
final class SpendingByCategory {
  /// Creates the result; [lines] is copied unmodifiable.
  SpendingByCategory({
    required this.period,
    required this.tagId,
    required List<CategorySpend> lines,
    required this.total,
    required this.flags,
  }) : lines = List.unmodifiable(lines);

  /// The period covered.
  final ReportPeriod period;

  /// The tag the entries were limited to, if any.
  final String? tagId;

  /// The lines, largest first, Uncategorized last.
  final List<CategorySpend> lines;

  /// Every qualifying entry counted once.
  final Money total;

  /// The period-level flags (never filtered by tag).
  final ReportFlags flags;
}

/// Rolls [facts] up by the current parent in [parentOf] (every category id →
/// its parent, null = top level); throws [StateError] on an unknown category
/// or a third level.
SpendingByCategory buildSpendingByCategory({
  required FactSet facts,
  required Map<String, String?> parentOf,
  required ReportFlags flags,
  String? tagId,
}) {
  final own = <String?, List<Money>>{};
  final children = <String?, Map<String, List<Money>>>{};
  final all = <Money>[];
  for (final fact in facts.facts) {
    final sign = spendSign(
      LedgerView.purchases,
      fact.kind,
      fact.accountType,
      fact.direction,
    );
    if (sign == 0) continue;
    final amount = fact.amount * sign;
    all.add(amount);
    final categoryId = fact.categoryId;
    final parentId = categoryId == null
        ? null
        : _parentOf(categoryId, parentOf);
    if (categoryId == null || parentId == null) {
      own.putIfAbsent(categoryId, () => []).add(amount);
      children.putIfAbsent(categoryId, () => {});
    } else {
      own.putIfAbsent(parentId, () => []);
      children
          .putIfAbsent(parentId, () => {})
          .putIfAbsent(categoryId, () => [])
          .add(amount);
    }
  }
  final lines = [
    for (final MapEntry(key: id, value: kids) in children.entries)
      _line(id, reportSum(own[id]!), kids),
  ]..sort(_compareLines);
  return SpendingByCategory(
    period: facts.period,
    tagId: tagId,
    lines: lines,
    total: reportSum(all),
    flags: flags,
  );
}

/// Growth from [previous] to [current] in basis points, half away from zero;
/// null when [previous] ≤ 0. Throws [ReportException] on 64-bit overflow.
int? growthBp(Money current, Money previous) {
  if (!previous.isPositive) return null;
  final base = BigInt.from(previous.paise);
  final change = (BigInt.from(current.paise) - base) * BigInt.from(10000);
  var result = change ~/ base;
  // `~/` truncates; the remainder carries the numerator's sign.
  final remainder = change.remainder(base);
  if (remainder.abs() * BigInt.two >= base) {
    result += change.isNegative ? -BigInt.one : BigInt.one;
  }
  if (!result.isValidInt) {
    throw const ReportException(ReportErrorCode.overflow);
  }
  return result.toInt();
}

/// One top-level category in both periods.
final class CategoryComparison {
  /// Creates a comparison line.
  CategoryComparison({
    required this.categoryId,
    required this.current,
    required this.previous,
    required this.growthBp,
  });

  /// The top-level category, or null for "Uncategorized".
  final String? categoryId;

  /// This period's line total (zero when absent).
  final Money current;

  /// The comparison period's line total (zero when absent); null when there
  /// is no comparison period.
  final Money? previous;

  /// Growth in basis points; null when not available.
  final int? growthBp;
}

/// Spending of a period beside a like period.
final class SpendingComparison {
  /// Creates a comparison; [categories] is copied unmodifiable.
  SpendingComparison({
    required this.current,
    required this.previous,
    required this.previousTotal,
    required this.totalGrowthBp,
    required List<CategoryComparison> categories,
  }) : categories = List.unmodifiable(categories);

  /// This period.
  final SpendingByCategory current;

  /// The comparison period, or null when there is none.
  final SpendingByCategory? previous;

  /// The comparison period's total; null when there is none.
  final Money? previousTotal;

  /// Growth of the total in basis points; null when not available.
  final int? totalGrowthBp;

  /// Every top-level category of either side, by id, Uncategorized last.
  final List<CategoryComparison> categories;
}

/// Compares [current] with [previous] (null = no comparable period); throws
/// [ArgumentError] when the two have different tags.
SpendingComparison compareSpending(
  SpendingByCategory current,
  SpendingByCategory? previous,
) {
  if (previous != null && previous.tagId != current.tagId) {
    throw ArgumentError('Different tags');
  }
  final now = {for (final line in current.lines) line.categoryId: line.total};
  final before = {
    for (final line in previous?.lines ?? const <CategorySpend>[])
      line.categoryId: line.total,
  };
  final ids = {...now.keys, ...before.keys}.toList()..sort(_compareNullLast);
  return SpendingComparison(
    current: current,
    previous: previous,
    previousTotal: previous?.total,
    totalGrowthBp: previous == null
        ? null
        : growthBp(current.total, previous.total),
    categories: [
      for (final id in ids)
        _comparison(id, now[id] ?? Money.zero, previous, before[id]),
    ],
  );
}

CategoryComparison _comparison(
  String? id,
  Money current,
  SpendingByCategory? previousSide,
  Money? previousLine,
) {
  final previous = previousSide == null ? null : previousLine ?? Money.zero;
  return CategoryComparison(
    categoryId: id,
    current: current,
    previous: previous,
    growthBp: previous == null ? null : growthBp(current, previous),
  );
}

/// The current parent of [categoryId]; null when it is top level.
String? _parentOf(String categoryId, Map<String, String?> parentOf) {
  if (!parentOf.containsKey(categoryId)) _invalid();
  final parentId = parentOf[categoryId];
  if (parentId == null) return null;
  if (!parentOf.containsKey(parentId) || parentOf[parentId] != null) {
    _invalid();
  }
  return parentId;
}

Never _invalid() => throw StateError('Invalid report row');

CategorySpend _line(String? id, Money own, Map<String, List<Money>> kids) {
  final children = [
    for (final MapEntry(key: childId, value: parts) in kids.entries)
      ChildSpend(categoryId: childId, amount: reportSum(parts)),
  ]..sort(_compareChildren);
  final childrenTotal = reportSum(children.map((child) => child.amount));
  return CategorySpend(
    categoryId: id,
    own: own,
    children: children,
    childrenTotal: childrenTotal,
    total: reportSum([own, childrenTotal]),
  );
}

int _compareLines(CategorySpend a, CategorySpend b) {
  // Uncategorized is always last, whatever its amount.
  if (a.categoryId == null || b.categoryId == null) {
    return _compareNullLast(a.categoryId, b.categoryId);
  }
  final c = b.total.compareTo(a.total);
  return c != 0 ? c : a.categoryId!.compareTo(b.categoryId!);
}

int _compareChildren(ChildSpend a, ChildSpend b) {
  final c = b.amount.compareTo(a.amount);
  return c != 0 ? c : a.categoryId.compareTo(b.categoryId);
}

int _compareNullLast(String? a, String? b) {
  if (a == null) return b == null ? 0 : 1;
  if (b == null) return -1;
  return a.compareTo(b);
}
