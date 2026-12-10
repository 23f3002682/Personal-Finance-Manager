/// Investments report (design §7, D-065 f): per holding, per instrument
/// category and for the portfolio on one date. Pure Dart; nothing is stored.
library;

import 'dart:collection';

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../investments/domain/holding_position.dart';
import '../../investments/domain/investment_codes.dart';
import '../../investments/domain/models.dart';
import '../../investments/domain/valuation.dart';
import '../../investments/domain/xirr.dart';
import 'facts.dart';
import 'flags.dart';
import 'report_errors.dart';

/// The seeded "Loans given" category (`default_instrument_categories.dart`):
/// no XIRR or return (D-055 j).
const loansGivenCategoryId = 'loans_given';

/// One holding with its instrument, its category's asset class, its value on
/// the report date and all of its transactions (the builder filters by date).
typedef HoldingInput = ({
  Holding holding,
  Instrument instrument,
  AssetClass assetClass,
  HoldingValue value,
  List<InvestmentTxn> txns,
});

/// One holding held on the report date.
final class HoldingReportLine {
  const HoldingReportLine({
    required this.holdingId,
    required this.instrumentId,
    required this.categoryId,
    required this.assetClass,
    required this.value,
    required this.costComplete,
    required this.invested,
    required this.gain,
    required this.absoluteReturnBp,
    required this.xirr,
  });

  final String holdingId;
  final String instrumentId;
  final String categoryId;
  final AssetClass assetClass;
  final HoldingValue value;
  final bool costComplete;

  /// Net invested; null when the cost is incomplete.
  final Money? invested;

  /// Value − invested; null when either is unknown.
  final Money? gain;

  /// Null when the cost is incomplete, the value unknown or for a loan given.
  final int? absoluteReturnBp;

  /// Null for a loan given.
  final XirrResult? xirr;
}

/// One instrument category's totals.
final class CategoryReportLine {
  const CategoryReportLine({
    required this.categoryId,
    required this.assetClass,
    required this.value,
    required this.hasUnknown,
    required this.invested,
    required this.gain,
    required this.xirr,
  });

  final String categoryId;
  final AssetClass assetClass;

  /// Sum of the known member values (see [hasUnknown]).
  final Money value;
  final bool hasUnknown;
  final Money? invested;
  final Money? gain;

  /// Null when every member is a loan given.
  final XirrResult? xirr;
}

/// One asset class's known value and share of the portfolio's known value.
final class AllocationLine {
  const AllocationLine({
    required this.assetClass,
    required this.value,
    required this.shareBp,
  });

  final AssetClass assetClass;
  final Money value;

  /// Basis points, half away from zero; null when the portfolio value is 0.
  final int? shareBp;
}

/// The whole report for one date.
final class InvestmentsReport {
  InvestmentsReport({
    required this.date,
    required List<HoldingReportLine> holdings,
    required List<CategoryReportLine> categories,
    required List<AllocationLine> allocation,
    required this.value,
    required this.hasUnknown,
    required this.invested,
    required this.gain,
    required this.xirr,
    required this.flags,
  }) : holdings = List.unmodifiable(holdings),
       categories = List.unmodifiable(categories),
       allocation = List.unmodifiable(allocation);

  final LocalDate date;

  /// By category id, instrument id, holding id.
  final List<HoldingReportLine> holdings;

  /// By category id.
  final List<CategoryReportLine> categories;

  /// By [AssetClass.index]; only classes with at least one line.
  final List<AllocationLine> allocation;

  /// Sum of the known values (see [hasUnknown]).
  final Money value;
  final bool hasUnknown;
  final Money? invested;
  final Money? gain;

  /// Null when every line is a loan given (or there is none).
  final XirrResult? xirr;
  final ReportFlags flags;
}

/// A line with the cash flows its group XIRR needs.
typedef _Member = ({HoldingReportLine line, List<CashFlow> flows});

/// Builds the report for [date] from [inputs] (D-065 f).
InvestmentsReport buildInvestmentsReport({
  required LocalDate date,
  required List<HoldingInput> inputs,
}) {
  final seen = <String>{};
  for (final input in inputs) {
    if (input.holding.instrumentId != input.instrument.id) {
      throw ArgumentError('Holding is for another instrument.');
    }
    if (!seen.add(input.holding.id)) {
      throw ArgumentError('Duplicate holding.');
    }
  }
  final members = [
    for (final input in inputs)
      if (input.value.basis != ValueBasis.notHeld) _member(date, input),
  ]..sort((a, b) => _compareLines(a.line, b.line));

  final byCategory = SplayTreeMap<String, List<_Member>>();
  for (final m in members) {
    (byCategory[m.line.categoryId] ??= []).add(m);
  }
  final categories = [
    for (final MapEntry(key: id, value: group) in byCategory.entries)
      _category(date, id, group),
  ];

  final portfolio = _aggregate(date, members);
  final byClass = SplayTreeMap<int, List<HoldingReportLine>>();
  for (final m in members) {
    (byClass[m.line.assetClass.index] ??= []).add(m.line);
  }
  final allocation = [
    for (final MapEntry(key: index, value: lines) in byClass.entries)
      _allocation(AssetClass.values[index], lines, portfolio.value),
  ];

  final lines = [for (final m in members) m.line];
  return InvestmentsReport(
    date: date,
    holdings: lines,
    categories: categories,
    allocation: allocation,
    value: portfolio.value,
    hasUnknown: portfolio.hasUnknown,
    invested: portfolio.invested,
    gain: portfolio.gain,
    xirr: portfolio.xirr,
    flags: ReportFlags(
      unknownValues: lines.any((l) => l.value.value == null),
      staleValues: lines.any((l) => l.value.stale),
      estimatedValues: lines.any((l) => l.value.estimate),
    ),
  );
}

_Member _member(LocalDate date, HoldingInput input) {
  final used = input.txns.where((t) => !t.date.isAfter(date)).toList();
  final costComplete = isCostComplete(used);
  final invested = costComplete
      ? _guard(() => netInvested(used, onOrBefore: date))
      : null;
  final value = input.value.value;
  final flows = _guard(() => cashFlows(used, onOrBefore: date));
  final isLoan = input.instrument.categoryId == loansGivenCategoryId;
  final line = HoldingReportLine(
    holdingId: input.holding.id,
    instrumentId: input.instrument.id,
    categoryId: input.instrument.categoryId,
    assetClass: input.assetClass,
    value: input.value,
    costComplete: costComplete,
    invested: invested,
    gain: value != null && invested != null ? _gain(value, invested) : null,
    absoluteReturnBp: costComplete && !isLoan
        ? _guard(
            () => absoluteReturnBp(flows: flows, finalValue: value, asOf: date),
          )
        : null,
    xirr: isLoan
        ? null
        : _guard(
            () => xirr(
              flows: flows,
              finalValue: value,
              asOf: date,
              costComplete: costComplete,
            ),
          ),
  );
  return (line: line, flows: flows);
}

CategoryReportLine _category(LocalDate date, String id, List<_Member> group) {
  final assetClass = group.first.line.assetClass;
  if (group.any((m) => m.line.assetClass != assetClass)) {
    throw ArgumentError('Category members disagree on the asset class.');
  }
  final a = _aggregate(date, group);
  return CategoryReportLine(
    categoryId: id,
    assetClass: assetClass,
    value: a.value,
    hasUnknown: a.hasUnknown,
    invested: a.invested,
    gain: a.gain,
    xirr: a.xirr,
  );
}

/// Value, invested, gain and XIRR of a group of lines (category or portfolio).
({Money value, bool hasUnknown, Money? invested, Money? gain, XirrResult? xirr})
_aggregate(LocalDate date, List<_Member> group) {
  final value = reportSum(_knownValues(group.map((m) => m.line)));
  final hasUnknown = group.any((m) => m.line.value.value == null);
  final invested = group.any((m) => m.line.invested == null)
      ? null
      : reportSum([for (final m in group) m.line.invested!]);
  // Loans given have no XIRR and are left out of the group's XIRR (D-055 j).
  final rated = [
    for (final m in group)
      if (m.line.categoryId != loansGivenCategoryId) m,
  ];
  return (
    value: value,
    hasUnknown: hasUnknown,
    invested: invested,
    gain: !hasUnknown && invested != null ? _gain(value, invested) : null,
    xirr: rated.isEmpty
        ? null
        : _guard(
            () => xirr(
              flows: [for (final m in rated) ...m.flows],
              finalValue: rated.any((m) => m.line.value.value == null)
                  ? null
                  : reportSum(_knownValues(rated.map((m) => m.line))),
              asOf: date,
              costComplete: rated.every((m) => m.line.costComplete),
            ),
          ),
  );
}

AllocationLine _allocation(
  AssetClass assetClass,
  List<HoldingReportLine> lines,
  Money total,
) {
  final value = reportSum(_knownValues(lines));
  return AllocationLine(
    assetClass: assetClass,
    value: value,
    shareBp: total.isZero ? null : _shareBp(value, total),
  );
}

/// [part] × 10,000 ÷ [total], half away from zero, in integers.
int _shareBp(Money part, Money total) {
  final n = BigInt.from(part.paise) * BigInt.from(10000);
  final d = BigInt.from(total.paise);
  final rounded = (n.abs() * BigInt.two + d.abs()) ~/ (d.abs() * BigInt.two);
  final signed = n.isNegative != d.isNegative ? -rounded : rounded;
  if (!signed.isValidInt) throw const ReportException(ReportErrorCode.overflow);
  return signed.toInt();
}

/// Runs [compute], mapping a 64-bit [RangeError] to ReportException(overflow)
/// (D-061 1, as in `NetWorthService`).
T _guard<T>(T Function() compute) {
  try {
    return compute();
  } on RangeError {
    throw const ReportException(ReportErrorCode.overflow);
  }
}

Iterable<Money> _knownValues(Iterable<HoldingReportLine> lines) => [
  for (final l in lines) ?l.value.value,
];

Money _gain(Money value, Money invested) =>
    reportSum([value, ...negatedSummands(invested)]);

int _compareLines(HoldingReportLine a, HoldingReportLine b) {
  var c = a.categoryId.compareTo(b.categoryId);
  if (c != 0) return c;
  c = a.instrumentId.compareTo(b.instrumentId);
  return c != 0 ? c : a.holdingId.compareTo(b.holdingId);
}
