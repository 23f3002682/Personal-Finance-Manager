import 'dart:convert';

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../personal/domain/models.dart' show AccountType;
import '../../reports/domain/balance_sheet.dart';
import '../../reports/domain/facts.dart' show negatedSummands, reportSum;
import '../../reports/domain/flags.dart';

/// The figures of one closed month's balance sheet, `totals_json` version 1
/// (D-068 a). Collections are unmodifiable and their keys sorted.
final class CloseTotals {
  /// Creates totals; nothing is validated here (see [tryParse]).
  CloseTotals({
    required this.date,
    required this.accountAssets,
    required this.liabilities,
    required this.investments,
    required this.totalAssets,
    required this.netWorth,
    required Map<AccountType, Money> assetsByAccountType,
    required Map<AccountType, Money> liabilitiesByAccountType,
    required Map<String, Money> investmentsByCategory,
    required List<String> categoriesWithUnknown,
    required this.investmentsAsOf,
    required this.flags,
  }) : assetsByAccountType = _sorted(assetsByAccountType, (t) => t.name),
       liabilitiesByAccountType = _sorted(
         liabilitiesByAccountType,
         (t) => t.name,
       ),
       investmentsByCategory = _sorted(investmentsByCategory, (id) => id),
       categoriesWithUnknown = List.unmodifiable(categoriesWithUnknown);

  /// Copies [sheet]; account lines are summed per type (liabilities positive).
  /// Throws `ReportException(overflow)` when a sum leaves 64 bits.
  factory CloseTotals.fromSheet(BalanceSheet sheet) {
    final assets = <AccountType, List<Money>>{};
    for (final line in sheet.assetAccounts) {
      (assets[line.accountType] ??= []).add(line.balance);
    }
    final owed = <AccountType, List<Money>>{};
    for (final line in sheet.liabilityAccounts) {
      (owed[line.accountType] ??= []).addAll(negatedSummands(line.balance));
    }
    final unknownSet = sheet.categoriesWithUnknown.toSet();
    return CloseTotals(
      date: sheet.date,
      accountAssets: sheet.accountAssets,
      liabilities: sheet.liabilities,
      investments: sheet.investments,
      totalAssets: sheet.totalAssets,
      netWorth: sheet.netWorth,
      assetsByAccountType: assets.map((t, v) => MapEntry(t, reportSum(v))),
      liabilitiesByAccountType: owed.map((t, v) => MapEntry(t, reportSum(v))),
      // A zero category is kept only when it has an unknown value: a
      // holding opened later (notHeld here) must not change a closed month
      // (CL-1).
      investmentsByCategory: {
        for (final entry in sheet.investmentsByCategory.entries)
          if (!entry.value.isZero || unknownSet.contains(entry.key))
            entry.key: entry.value,
      },
      categoriesWithUnknown: unknownSet.toList()..sort(),
      investmentsAsOf: sheet.investmentsAsOf,
      flags: sheet.flags,
    );
  }

  /// The sheet date (the month's last day for a closed month).
  final LocalDate date;

  /// Sum of the positive account balances.
  final Money accountAssets;

  /// What the negative accounts owe, positive.
  final Money liabilities;

  /// Known investment value.
  final Money investments;

  /// [accountAssets] + [investments].
  final Money totalAssets;

  /// [totalAssets] − [liabilities].
  final Money netWorth;

  /// Positive account balances per account type.
  final Map<AccountType, Money> assetsByAccountType;

  /// Amounts owed per account type, positive.
  final Map<AccountType, Money> liabilitiesByAccountType;

  /// Known investment value per instrument category id.
  final Map<String, Money> investmentsByCategory;

  /// Category ids with a holding of unknown value, ascending.
  final List<String> categoriesWithUnknown;

  /// Earliest as-of date of a known holding value, if any.
  final LocalDate? investmentsAsOf;

  /// The sheet's flags.
  final ReportFlags flags;

  /// The canonical `totals_json` text: same totals → same bytes.
  String encode() => jsonEncode({
    'version': 1,
    'date': date.toIso(),
    'accountAssets': accountAssets.paise,
    'liabilities': liabilities.paise,
    'investments': investments.paise,
    'totalAssets': totalAssets.paise,
    'netWorth': netWorth.paise,
    'assetsByAccountType': {
      for (final e in assetsByAccountType.entries) e.key.name: e.value.paise,
    },
    'liabilitiesByAccountType': {
      for (final e in liabilitiesByAccountType.entries)
        e.key.name: e.value.paise,
    },
    'investmentsByCategory': {
      for (final e in investmentsByCategory.entries) e.key: e.value.paise,
    },
    'categoriesWithUnknown': categoriesWithUnknown,
    'investmentsAsOf': investmentsAsOf?.toIso(),
    'flags': {
      'unclassifiedCount': flags.unclassifiedCount,
      'incompleteStatementMonths': flags.incompleteStatementMonths,
      'missingStatementMonths': flags.missingStatementMonths,
      'unknownValues': flags.unknownValues,
      'staleValues': flags.staleValues,
      'estimatedValues': flags.estimatedValues,
      'inTransit': flags.inTransit,
    },
  });

  /// Parses strict version-1 [raw]; null when anything is off. Never throws.
  static CloseTotals? tryParse(String raw) {
    try {
      return _parse(jsonDecode(raw));
    } on Object {
      return null;
    }
  }

  /// True when the figures match; [date], [investmentsAsOf] and [flags] are
  /// not compared (D-068 c).
  bool sameFigures(CloseTotals other) =>
      accountAssets == other.accountAssets &&
      liabilities == other.liabilities &&
      investments == other.investments &&
      totalAssets == other.totalAssets &&
      netWorth == other.netWorth &&
      _sameMap(assetsByAccountType, other.assetsByAccountType) &&
      _sameMap(liabilitiesByAccountType, other.liabilitiesByAccountType) &&
      _sameMap(investmentsByCategory, other.investmentsByCategory) &&
      _sameList(categoriesWithUnknown, other.categoriesWithUnknown);

  // [encode] is canonical and covers every field.
  @override
  bool operator ==(Object other) =>
      other is CloseTotals && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// A closed month: its totals and when it was closed (UTC).
final class CloseRecord {
  /// Creates a record; the repository checks [closedAt] and the date.
  const CloseRecord({
    required this.month,
    required this.totals,
    required this.closedAt,
  });

  /// The closed month.
  final YearMonth month;

  /// The month-end figures.
  final CloseTotals totals;

  /// When the month was closed or last rebuilt (UTC).
  final DateTime closedAt;

  @override
  bool operator ==(Object other) =>
      other is CloseRecord &&
      other.month == month &&
      other.totals == totals &&
      other.closedAt == closedAt;

  @override
  int get hashCode => Object.hash(month, totals, closedAt);
}

final _keys =
    ('version date accountAssets liabilities investments totalAssets '
            'netWorth assetsByAccountType liabilitiesByAccountType '
            'investmentsByCategory categoriesWithUnknown investmentsAsOf flags')
        .split(' ')
        .toSet();
final _flagKeys =
    ('unclassifiedCount incompleteStatementMonths '
            'missingStatementMonths unknownValues staleValues estimatedValues '
            'inTransit')
        .split(' ')
        .toSet();
final _accountTypes = {for (final t in AccountType.values) t.name: t};

/// Thrown inside [_parse] only; [CloseTotals.tryParse] turns it into null.
final class _Invalid implements Exception {
  const _Invalid();
}

void _check(bool condition) {
  if (!condition) throw const _Invalid();
}

Map<String, Object?> _object(Object? value, Set<String> keys) {
  _check(value is Map<String, Object?>);
  final map = value! as Map<String, Object?>;
  _check(map.length == keys.length && keys.every(map.containsKey));
  return map;
}

int _int(Object? value, {int min = -1 << 63}) {
  _check(value is int && value >= min);
  return value! as int;
}

LocalDate _date(Object? value) {
  _check(value is String);
  final date = LocalDate.parse(value! as String);
  _check(date.toIso() == value);
  return date;
}

/// Parses a by-key money map whose values are ≥ [min] and add up to [total].
Map<K, Money> _amounts<K>(
  Object? value,
  K Function(String key) key,
  int total,
  int min,
) {
  _check(value is Map<String, Object?>);
  final result = <K, Money>{};
  var sum = BigInt.zero;
  for (final e in (value! as Map<String, Object?>).entries) {
    final paise = _int(e.value, min: min);
    sum += BigInt.from(paise);
    result[key(e.key)] = Money(paise);
  }
  _check(sum == BigInt.from(total));
  return result;
}

CloseTotals _parse(Object? json) {
  final map = _object(json, _keys);
  _check(map['version'] is int && map['version'] == 1);
  final date = _date(map['date']);
  final asOfRaw = map['investmentsAsOf'];
  final asOf = asOfRaw == null ? null : _date(asOfRaw);
  _check(asOf == null || !asOf.isAfter(date));
  final accountAssets = _int(map['accountAssets'], min: 0);
  final liabilities = _int(map['liabilities'], min: 0);
  final investments = _int(map['investments'], min: 0);
  final totalAssets = _int(map['totalAssets']);
  final netWorth = _int(map['netWorth']);
  BigInt big(int value) => BigInt.from(value);
  _check(big(totalAssets) == big(accountAssets) + big(investments));
  _check(big(netWorth) == big(totalAssets) - big(liabilities));
  AccountType type(String name) => _accountTypes[name] ?? (throw _Invalid());
  String category(String id) => id.trim().isEmpty ? throw _Invalid() : id;
  final unknown = map['categoriesWithUnknown'];
  _check(unknown is List<Object?>);
  final ids = <String>[];
  for (final id in unknown! as List<Object?>) {
    _check(id is String && id.trim().isNotEmpty);
    _check(ids.isEmpty || ids.last.compareTo(id! as String) < 0);
    ids.add(id! as String);
  }
  final flags = _object(map['flags'], _flagKeys);
  bool flag(String key) =>
      flags[key] is bool ? flags[key]! as bool : throw _Invalid();
  return CloseTotals(
    date: date,
    accountAssets: Money(accountAssets),
    liabilities: Money(liabilities),
    investments: Money(investments),
    totalAssets: Money(totalAssets),
    netWorth: Money(netWorth),
    assetsByAccountType: _amounts(
      map['assetsByAccountType'],
      type,
      accountAssets,
      1,
    ),
    liabilitiesByAccountType: _amounts(
      map['liabilitiesByAccountType'],
      type,
      liabilities,
      1,
    ),
    investmentsByCategory: _amounts(
      map['investmentsByCategory'],
      category,
      investments,
      0,
    ),
    categoriesWithUnknown: ids,
    investmentsAsOf: asOf,
    flags: ReportFlags(
      unclassifiedCount: _int(flags['unclassifiedCount'], min: 0),
      incompleteStatementMonths: _int(
        flags['incompleteStatementMonths'],
        min: 0,
      ),
      missingStatementMonths: _int(flags['missingStatementMonths'], min: 0),
      unknownValues: flag('unknownValues'),
      staleValues: flag('staleValues'),
      estimatedValues: flag('estimatedValues'),
      inTransit: flag('inTransit'),
    ),
  );
}

Map<K, Money> _sorted<K>(Map<K, Money> map, String Function(K key) name) {
  final keys = map.keys.toList()..sort((a, b) => name(a).compareTo(name(b)));
  return Map.unmodifiable({for (final k in keys) k: map[k]});
}

bool _sameMap<K>(Map<K, Money> a, Map<K, Money> b) =>
    a.length == b.length &&
    a.entries.every((e) => b.containsKey(e.key) && b[e.key] == e.value);

bool _sameList(List<String> a, List<String> b) =>
    a.length == b.length &&
    Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
