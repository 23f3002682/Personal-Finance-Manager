import '../parsing/statement_values.dart';

/// Column mapping and parsing options for CSV and XLSX statements.
class CsvMapping {
  /// Creates a CSV/XLSX column mapping.
  const CsvMapping({
    required this.dateColumn,
    required this.narrationColumn,
    this.debitColumn,
    this.creditColumn,
    this.amountColumn,
    this.directionColumn,
    this.balanceColumn,
    this.referenceColumn,
    this.dateOrder = DateOrder.dayFirst,
    this.twoDigitYearCentury,
    this.dateHasTime = false,
    this.newestFirst = false,
    this.delimiter = ',',
    this.unsignedAmountMeans,
    this.metadataLabels = const {},
  });

  /// Decodes and validates a [CsvMapping] from JSON.
  factory CsvMapping.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(json, _csvKeys, 'CsvMapping');
    final dateColumn = _requireNonBlankString(json, 'dateColumn');
    final narrationColumn = _requireNonBlankString(json, 'narrationColumn');
    final debitColumn = _optionalNonBlankString(json, 'debitColumn');
    final creditColumn = _optionalNonBlankString(json, 'creditColumn');
    final amountColumn = _optionalNonBlankString(json, 'amountColumn');
    final directionColumn = _optionalNonBlankString(json, 'directionColumn');
    final balanceColumn = _optionalNonBlankString(json, 'balanceColumn');
    final referenceColumn = _optionalNonBlankString(json, 'referenceColumn');

    final hasAmount = amountColumn != null;
    final hasDebitOrCredit = debitColumn != null || creditColumn != null;
    if (hasAmount == hasDebitOrCredit) {
      throw const FormatException(
        'CsvMapping requires either amountColumn or debitColumn/creditColumn.',
      );
    }
    if (directionColumn != null && amountColumn == null) {
      throw const FormatException(
        'directionColumn is only allowed with amountColumn.',
      );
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
    final delimiter = json.containsKey('delimiter')
        ? _requireDelimiter(json['delimiter'])
        : ',';

    final unsigned = json['unsignedAmountMeans'];
    if (unsigned != null && unsigned is! String) {
      throw const FormatException(
        'unsignedAmountMeans must be a string or null.',
      );
    }
    final unsignedAmountMeans = unsigned as String?;
    if (unsignedAmountMeans != null) {
      if (unsignedAmountMeans != 'debit' && unsignedAmountMeans != 'credit') {
        throw const FormatException(
          'unsignedAmountMeans must be debit or credit.',
        );
      }
      if (amountColumn == null) {
        throw const FormatException(
          'unsignedAmountMeans is only allowed with amountColumn.',
        );
      }
    }

    final rawMetadata = _optionalMap(json, 'metadataLabels');
    final metadataLabels = normalizeMetadataLabels(rawMetadata);

    return CsvMapping(
      dateColumn: dateColumn,
      narrationColumn: narrationColumn,
      debitColumn: debitColumn,
      creditColumn: creditColumn,
      amountColumn: amountColumn,
      directionColumn: directionColumn,
      balanceColumn: balanceColumn,
      referenceColumn: referenceColumn,
      dateOrder: dateOrder,
      twoDigitYearCentury: twoDigitYearCentury,
      dateHasTime: dateHasTime,
      newestFirst: newestFirst,
      delimiter: delimiter,
      unsignedAmountMeans: unsignedAmountMeans,
      metadataLabels: metadataLabels,
    );
  }

  /// Normalizes a metadata label (lowercase, trimmed, whitespace collapsed,
  /// trailing `:` ignored).
  static String normalizeLabel(String label) {
    var normalized = label.trim().replaceAll(_whitespaceRun, ' ').toLowerCase();
    while (normalized.endsWith(':')) {
      normalized = normalized.substring(0, normalized.length - 1).trimRight();
    }
    return normalized;
  }

  /// Normalizes and validates a raw `metadataLabels` map, throwing
  /// [FormatException] for blank keys, invalid targets, or key collisions.
  static Map<String, String> normalizeMetadataLabels(Map<String, Object?> raw) {
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is! String) {
        throw const FormatException('metadataLabels values must be strings.');
      }
      final key = normalizeLabel(entry.key);
      if (key.isEmpty) {
        throw const FormatException('metadataLabels keys must not be blank.');
      }
      if (!metadataTargetFields.contains(value)) {
        throw const FormatException(
          'metadataLabels values must be a valid metadata field.',
        );
      }
      if (result.containsKey(key) && result[key] != value) {
        throw const FormatException(
          'metadataLabels contains conflicting normalized keys.',
        );
      }
      result[key] = value;
    }
    return Map<String, String>.unmodifiable(result);
  }

  /// Allowed target metadata fields for [metadataLabels].
  static const Set<String> metadataTargetFields = {
    'openingBalance',
    'closingBalance',
    'periodStart',
    'periodEnd',
    'totalDebits',
    'totalCredits',
  };

  final String dateColumn, narrationColumn;
  final String? debitColumn,
      creditColumn,
      amountColumn,
      directionColumn,
      balanceColumn,
      referenceColumn;
  final DateOrder dateOrder;
  final int? twoDigitYearCentury;
  final bool dateHasTime;
  final bool newestFirst;
  final String delimiter;
  final String? unsignedAmountMeans;
  final Map<String, String> metadataLabels;

  /// Encodes this mapping to JSON.
  Map<String, Object?> toJson() => {
    'dateColumn': dateColumn,
    'narrationColumn': narrationColumn,
    'debitColumn': debitColumn,
    'creditColumn': creditColumn,
    'amountColumn': amountColumn,
    'directionColumn': directionColumn,
    'balanceColumn': balanceColumn,
    'referenceColumn': referenceColumn,
    'dateOrder': dateOrder.name,
    'twoDigitYearCentury': twoDigitYearCentury,
    'dateHasTime': dateHasTime,
    'newestFirst': newestFirst,
    'delimiter': delimiter,
    'unsignedAmountMeans': unsignedAmountMeans,
    'metadataLabels': metadataLabels,
  };
}

final _whitespaceRun = RegExp(r'\s+');

const _csvKeys = {
  'dateColumn',
  'narrationColumn',
  'debitColumn',
  'creditColumn',
  'amountColumn',
  'directionColumn',
  'balanceColumn',
  'referenceColumn',
  'dateOrder',
  'twoDigitYearCentury',
  'dateHasTime',
  'newestFirst',
  'delimiter',
  'unsignedAmountMeans',
  'metadataLabels',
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

Map<String, Object?> _optionalMap(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return const {};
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

String _requireNonBlankString(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$field must be a non-blank string.');
  }
  return value;
}

String? _optionalNonBlankString(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$field must be a non-blank string when provided.');
  }
  return value;
}

String _requireDelimiter(Object? value) {
  if (value is! String ||
      value.length != 1 ||
      const ['"', '\r', '\n', '\ufeff'].contains(value)) {
    throw const FormatException('delimiter must be a single valid character.');
  }
  return value;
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
  if (value < 0 || value > 9900 || value % 100 != 0) {
    throw const FormatException(
      'twoDigitYearCentury must be a multiple of 100 between 0 and 9900.',
    );
  }
  return value;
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
  for (final value in values) {
    if (value.name == raw) return value;
  }
  throw FormatException('Invalid $field.');
}
