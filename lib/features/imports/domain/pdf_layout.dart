import '../parsing/statement_values.dart';
import 'statement_models.dart';

/// Target field for a column in a [PdfLayout].
enum LayoutField {
  date,
  valueDate,
  narration,
  reference,
  debit,
  credit,
  amount,
  direction,
  balance,
  ignore,
}

/// Horizontal coordinate range (in PDF points) assigned to a [LayoutField].
final class LayoutColumn {
  /// Creates a validated PDF layout column range.
  LayoutColumn({required this.field, required this.left, required this.right}) {
    if (!left.isFinite ||
        !right.isFinite ||
        left < 0 ||
        left >= right ||
        right > 14400) {
      throw const FormatException(
        'columns bounds must satisfy 0 <= left < right <= 14400.',
      );
    }
  }

  /// Decodes and validates a [LayoutColumn] from JSON.
  factory LayoutColumn.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(json, _columnKeys, 'columns');
    final field = _requireEnum(json, 'field', LayoutField.values);
    final left = json['left'];
    final right = json['right'];
    if (left is! num || right is! num) {
      throw const FormatException('columns left and right must be numbers.');
    }
    return LayoutColumn(
      field: field,
      left: left.toDouble(),
      right: right.toDouble(),
    );
  }

  final LayoutField field;
  final double left;
  final double right;

  /// Encodes this column range to JSON.
  Map<String, Object?> toJson() => {
    'field': field.name,
    'left': left,
    'right': right,
  };
}

/// Versioned layout configuration for deterministic PDF table parsing.
final class PdfLayout {
  /// Creates and validates a [PdfLayout].
  PdfLayout({
    this.version = 1,
    required this.statementType,
    Map<String, LayoutField> headerSynonyms = const {},
    required List<LayoutColumn> columns,
    this.dateOrder = DateOrder.dayFirst,
    this.twoDigitYearCentury,
    this.dateHasTime = false,
    this.newestFirst = false,
    this.unsignedAmountMeans,
    Map<String, String> summaryLabels = const {},
  }) : headerSynonyms = _normalizeSynonyms(headerSynonyms),
       columns = List<LayoutColumn>.unmodifiable(columns),
       summaryLabels = _validateSummaryLabels(summaryLabels) {
    if (version != 1) {
      throw const FormatException('version must be 1.');
    }
    _validateCentury(twoDigitYearCentury);
    _validateColumns(this.columns);
    if (unsignedAmountMeans != null) {
      if (unsignedAmountMeans != 'debit' && unsignedAmountMeans != 'credit') {
        throw const FormatException(
          'unsignedAmountMeans must be debit or credit.',
        );
      }
      if (!this.columns.any((c) => c.field == LayoutField.amount)) {
        throw const FormatException(
          'unsignedAmountMeans requires an amount column.',
        );
      }
    }
  }

  /// Decodes and validates a [PdfLayout] from JSON.
  factory PdfLayout.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(json, _pdfKeys, 'PdfLayout');
    final version = json['version'];
    if (version is! int) {
      throw const FormatException('version must be an integer.');
    }
    final statementType = _requireEnum(
      json,
      'statementType',
      StatementType.values,
    );
    final rawSynonyms = _optionalMap(json, 'headerSynonyms');
    final headerSynonyms = <String, LayoutField>{};
    for (final entry in rawSynonyms.entries) {
      final value = entry.value;
      if (value is! String) {
        throw const FormatException('headerSynonyms values must be strings.');
      }
      headerSynonyms[entry.key] = _parseEnum(
        value,
        LayoutField.values,
        'headerSynonyms',
      );
    }

    final rawColumns = json['columns'];
    if (rawColumns is! List) {
      throw const FormatException('columns must be a list.');
    }
    final columns = <LayoutColumn>[];
    for (final item in rawColumns) {
      columns.add(LayoutColumn.fromJson(_asStringObjectMap(item, 'columns')));
    }

    final dateOrder = _optionalEnum(
      json,
      'dateOrder',
      DateOrder.values,
      defaultValue: DateOrder.dayFirst,
    );
    final twoDigitYearCentury = _optionalCentury(json);
    final dateHasTime = _optionalBool(json, 'dateHasTime', defaultValue: false);
    final newestFirst = _optionalBool(json, 'newestFirst', defaultValue: false);
    final unsigned = json['unsignedAmountMeans'];
    if (unsigned != null && unsigned is! String) {
      throw const FormatException(
        'unsignedAmountMeans must be a string or null.',
      );
    }

    final rawSummary = _optionalMap(json, 'summaryLabels');
    final summaryLabels = <String, String>{};
    for (final entry in rawSummary.entries) {
      final value = entry.value;
      if (value is! String) {
        throw const FormatException('summaryLabels values must be strings.');
      }
      summaryLabels[entry.key] = value;
    }

    return PdfLayout(
      version: version,
      statementType: statementType,
      headerSynonyms: headerSynonyms,
      columns: columns,
      dateOrder: dateOrder,
      twoDigitYearCentury: twoDigitYearCentury,
      dateHasTime: dateHasTime,
      newestFirst: newestFirst,
      unsignedAmountMeans: unsigned as String?,
      summaryLabels: summaryLabels,
    );
  }

  final int version;
  final StatementType statementType;
  final Map<String, LayoutField> headerSynonyms;
  final List<LayoutColumn> columns;
  final DateOrder dateOrder;
  final int? twoDigitYearCentury;
  final bool dateHasTime;
  final bool newestFirst;
  final String? unsignedAmountMeans;
  final Map<String, String> summaryLabels;

  /// Encodes this layout to JSON.
  Map<String, Object?> toJson() => {
    'version': version,
    'statementType': statementType.name,
    'headerSynonyms': headerSynonyms.map((k, v) => MapEntry(k, v.name)),
    'columns': [for (final c in columns) c.toJson()],
    'dateOrder': dateOrder.name,
    'twoDigitYearCentury': twoDigitYearCentury,
    'dateHasTime': dateHasTime,
    'newestFirst': newestFirst,
    'unsignedAmountMeans': unsignedAmountMeans,
    'summaryLabels': summaryLabels,
  };
}

String _collapseLower(String value) =>
    value.trim().replaceAll(_whitespaceRun, ' ').toLowerCase();

final _whitespaceRun = RegExp(r'\s+');

const _columnKeys = {'field', 'left', 'right'};

const _pdfKeys = {
  'version',
  'statementType',
  'headerSynonyms',
  'columns',
  'dateOrder',
  'twoDigitYearCentury',
  'dateHasTime',
  'newestFirst',
  'unsignedAmountMeans',
  'summaryLabels',
};

const _summaryTargets = {
  'openingBalance',
  'closingBalance',
  'periodStart',
  'periodEnd',
  'totalDue',
  'minimumDue',
  'dueDate',
};

void _rejectUnknownKeys(
  Map<String, Object?> json,
  Set<String> allowed,
  String context,
) {
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('Unknown key in $context: $key.');
    }
  }
}

Map<String, Object?> _asStringObjectMap(Object? value, String field) {
  if (value is! Map) {
    throw FormatException('$field must be a JSON object.');
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw FormatException('$field keys must be strings.');
    }
    result[entry.key as String] = entry.value;
  }
  return result;
}

Map<String, Object?> _optionalMap(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return const {};
  return _asStringObjectMap(value, field);
}

bool _optionalBool(
  Map<String, Object?> json,
  String field, {
  required bool defaultValue,
}) {
  final value = json[field];
  if (value == null) return defaultValue;
  if (value is! bool) {
    throw FormatException('$field must be a boolean.');
  }
  return value;
}

int? _optionalCentury(Map<String, Object?> json) {
  final value = json['twoDigitYearCentury'];
  if (value == null) return null;
  if (value is! int) {
    throw const FormatException('twoDigitYearCentury must be an integer.');
  }
  _validateCentury(value);
  return value;
}

void _validateCentury(int? century) {
  if (century != null &&
      (century < 0 || century > 9900 || century % 100 != 0)) {
    throw const FormatException(
      'twoDigitYearCentury must be a multiple of 100 between 0 and 9900.',
    );
  }
}

T _requireEnum<T extends Enum>(
  Map<String, Object?> json,
  String field,
  List<T> values,
) {
  final raw = json[field];
  if (raw is! String) {
    throw FormatException('$field must be a string.');
  }
  return _parseEnum(raw, values, field);
}

T _optionalEnum<T extends Enum>(
  Map<String, Object?> json,
  String field,
  List<T> values, {
  required T defaultValue,
}) {
  final raw = json[field];
  if (raw == null) return defaultValue;
  if (raw is! String) {
    throw FormatException('$field must be a string.');
  }
  return _parseEnum(raw, values, field);
}

T _parseEnum<T extends Enum>(String raw, List<T> values, String field) {
  for (final value in values) {
    if (value.name == raw) return value;
  }
  throw FormatException('Invalid $field.');
}

Map<String, LayoutField> _normalizeSynonyms(Map<String, LayoutField> input) {
  final result = <String, LayoutField>{};
  for (final entry in input.entries) {
    final key = _collapseLower(entry.key);
    if (key.isEmpty) {
      throw const FormatException('headerSynonyms keys must not be blank.');
    }
    if (result.containsKey(key) && result[key] != entry.value) {
      throw const FormatException(
        'headerSynonyms contains conflicting normalized keys.',
      );
    }
    result[key] = entry.value;
  }
  return Map<String, LayoutField>.unmodifiable(result);
}

Map<String, String> _validateSummaryLabels(Map<String, String> input) {
  final result = <String, String>{};
  for (final entry in input.entries) {
    if (entry.key.trim().isEmpty) {
      throw const FormatException('summaryLabels keys must not be blank.');
    }
    if (!_summaryTargets.contains(entry.value)) {
      throw const FormatException(
        'summaryLabels values must be a valid summary field.',
      );
    }
    result[entry.key] = entry.value;
  }
  return Map<String, String>.unmodifiable(result);
}

void _validateColumns(List<LayoutColumn> columns) {
  final sorted = [...columns]..sort((a, b) => a.left.compareTo(b.left));
  for (var i = 0; i + 1 < sorted.length; i++) {
    if (sorted[i + 1].left < sorted[i].right) {
      throw const FormatException('columns must not overlap.');
    }
  }
  final seen = <LayoutField>{};
  for (final column in columns) {
    if (column.field != LayoutField.ignore && !seen.add(column.field)) {
      throw FormatException(
        'columns must contain at most one ${column.field.name} column.',
      );
    }
  }
  if (!seen.contains(LayoutField.date)) {
    throw const FormatException('columns must contain a date column.');
  }
  if (!seen.contains(LayoutField.narration)) {
    throw const FormatException('columns must contain a narration column.');
  }
  final hasAmount = seen.contains(LayoutField.amount);
  final hasDebitOrCredit =
      seen.contains(LayoutField.debit) || seen.contains(LayoutField.credit);
  if (hasAmount == hasDebitOrCredit) {
    throw const FormatException(
      'columns must contain either amount or debit/credit.',
    );
  }
}
