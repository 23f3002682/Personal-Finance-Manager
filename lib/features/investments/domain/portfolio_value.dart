/// Portfolio totals by instrument category with completeness flags
/// (design §6.5). A total with an unknown member is never complete. Pure Dart.
library;

import 'dart:collection';

import '../../../core/money/money.dart';
import 'valuation.dart';

/// Known totals of several holdings, with flags for what they leave out.
final class PortfolioValue {
  const PortfolioValue({
    required this.knownTotal,
    required this.byCategory,
    required this.categoriesWithUnknown,
    required this.unknownCount,
    required this.hasStale,
    required this.hasEstimate,
  });

  /// Sum of the known values.
  final Money knownTotal;

  /// Known sum per instrument category id, keys in ascending id order (a category whose members are all unknown has 0).
  final Map<String, Money> byCategory;

  /// Category ids with at least one unknown member, ascending.
  final List<String> categoriesWithUnknown;

  /// Members whose value is unknown.
  final int unknownCount;

  /// Whether any member's value is unknown (the total is then incomplete).
  bool get hasUnknown => unknownCount > 0;

  /// Whether any known member is stale.
  final bool hasStale;

  /// Whether any known member is an estimate.
  final bool hasEstimate;
}

/// Sums [items] by category; unknown members are counted and flagged, never added as 0.
PortfolioValue totalOf(
  Iterable<({String categoryId, HoldingValue value})> items,
) {
  final known = <Money>[];
  final byCategory = SplayTreeMap<String, List<Money>>();
  final withUnknown = SplayTreeSet<String>();
  var unknownCount = 0;
  var hasStale = false;
  var hasEstimate = false;
  for (final item in items) {
    final members = byCategory[item.categoryId] ??= [];
    final value = item.value.value;
    if (value == null) {
      unknownCount++;
      withUnknown.add(item.categoryId);
      continue;
    }
    known.add(value);
    members.add(value);
    // notHeld members add 0 and no flags.
    if (item.value.basis == ValueBasis.notHeld) continue;
    hasStale = hasStale || item.value.stale;
    hasEstimate = hasEstimate || item.value.estimate;
  }
  return PortfolioValue(
    knownTotal: known.total,
    byCategory: Map.unmodifiable({
      for (final entry in byCategory.entries) entry.key: entry.value.total,
    }),
    categoriesWithUnknown: List.unmodifiable(withUnknown),
    unknownCount: unknownCount,
    hasStale: hasStale,
    hasEstimate: hasEstimate,
  );
}
