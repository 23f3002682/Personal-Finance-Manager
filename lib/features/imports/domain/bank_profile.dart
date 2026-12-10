import 'dart:convert';

import 'csv_mapping.dart';
import 'pdf_layout.dart';
import 'statement_models.dart';

export 'csv_mapping.dart';
export 'pdf_layout.dart';
export 'statement_models.dart' show StatementType;

/// Wire/database string representation for [StatementType].
extension StatementTypeWire on StatementType {
  /// Database wire value (`bank` or `creditCard`).
  String get wire => name;
}

/// Supported source file formats for bank profiles.
enum SourceFormat {
  csv('csv'),
  xlsx('xlsx'),
  pdf('pdf');

  const SourceFormat(this.wire);

  /// Database wire value (`csv`, `xlsx`, or `pdf`).
  final String wire;
}

/// How a bank profile configuration was created.
enum ProfileOrigin {
  manual('manual'),
  ai('ai');

  const ProfileOrigin(this.wire);

  /// Database wire value (`manual` or `ai`).
  final String wire;
}

/// Reusable import profile for one institution's export format.
final class BankProfile {
  /// Creates a validated [BankProfile].
  BankProfile({
    required this.id,
    required String name,
    this.institution = '',
    required this.statementType,
    required this.sourceFormat,
    this.csvMapping,
    this.pdfLayout,
    this.signature = '',
    this.origin = ProfileOrigin.manual,
    this.archived = false,
    required DateTime createdAt,
    required DateTime updatedAt,
  }) : name = name.trim(),
       createdAt = createdAt.toUtc(),
       updatedAt = updatedAt.toUtc() {
    if (this.name.isEmpty) {
      throw ArgumentError('Profile name must not be blank.');
    }
    final isSheet =
        sourceFormat == SourceFormat.csv || sourceFormat == SourceFormat.xlsx;
    if (isSheet && (csvMapping == null || pdfLayout != null)) {
      throw ArgumentError(
        'CSV and XLSX profiles require csvMapping and must not have pdfLayout.',
      );
    }
    if (!isSheet && (pdfLayout == null || csvMapping != null)) {
      throw ArgumentError(
        'PDF profiles require pdfLayout and must not have csvMapping.',
      );
    }
    if (pdfLayout != null && pdfLayout!.statementType != statementType) {
      throw ArgumentError(
        'PDF layout statement type must match the profile statement type.',
      );
    }
  }

  final String id;
  final String name;
  final String institution;
  final StatementType statementType;
  final SourceFormat sourceFormat;
  final CsvMapping? csvMapping;
  final PdfLayout? pdfLayout;
  final String signature;
  final ProfileOrigin origin;
  final bool archived;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Serialized JSON payload stored in `bank_profiles.config_json`.
  String get configJson => jsonEncode({
    'kind': pdfLayout != null ? 'pdf' : 'csv',
    'config': pdfLayout != null ? pdfLayout!.toJson() : csvMapping!.toJson(),
  });
}

/// Decodes and validates a stored `config_json` string for [sourceFormat].
({CsvMapping? csvMapping, PdfLayout? pdfLayout}) decodeProfileConfig(
  String configJson, {
  required SourceFormat sourceFormat,
}) {
  final decoded = jsonDecode(configJson);
  final map = _asStringObjectMap(decoded, 'configJson');
  _rejectUnknownKeys(map, const {'kind', 'config'}, 'configJson');
  final kind = map['kind'];
  final config = _asStringObjectMap(map['config'], 'config');
  if (sourceFormat == SourceFormat.pdf) {
    if (kind != 'pdf') {
      throw const FormatException('PDF profile config must have kind "pdf".');
    }
    return (csvMapping: null, pdfLayout: PdfLayout.fromJson(config));
  }
  if (kind != 'csv') {
    throw const FormatException('Sheet profile config must have kind "csv".');
  }
  return (csvMapping: CsvMapping.fromJson(config), pdfLayout: null);
}

/// Normalizes header cells into a canonical `|`-joined signature.
String normalizeSignature(Iterable<String> headerCells) {
  final normalized = <String>[];
  for (final cell in headerCells) {
    final cleaned = _collapseLower(cell);
    if (cleaned.isNotEmpty) normalized.add(cleaned);
  }
  return normalized.join('|');
}

/// Result of matching a file header signature against saved profiles.
sealed class ProfileMatch {
  const ProfileMatch();

  /// Exactly one active profile matched.
  const factory ProfileMatch.single(BankProfile profile) = ProfileMatchSingle;

  /// Multiple active profiles matched; caller must prompt the user.
  factory ProfileMatch.ambiguous(List<BankProfile> profiles) =
      ProfileMatchAmbiguous;

  /// No active profile matched.
  const factory ProfileMatch.none() = ProfileMatchNone;
}

/// A unique active profile match.
final class ProfileMatchSingle extends ProfileMatch {
  const ProfileMatchSingle(this.profile);
  final BankProfile profile;
}

/// Multiple active profiles shared the same signature.
final class ProfileMatchAmbiguous extends ProfileMatch {
  ProfileMatchAmbiguous(List<BankProfile> profiles)
    : profiles = List<BankProfile>.unmodifiable(profiles);
  final List<BankProfile> profiles;
}

/// No active profile matched the signature.
final class ProfileMatchNone extends ProfileMatch {
  const ProfileMatchNone();
}

/// Matches [signature] against non-archived [profiles]; never guesses on ties.
ProfileMatch matchProfiles(String signature, Iterable<BankProfile> profiles) {
  if (signature.isEmpty) return const ProfileMatch.none();
  final matches = <BankProfile>[
    for (final profile in profiles)
      if (!profile.archived && profile.signature == signature) profile,
  ];
  return switch (matches.length) {
    0 => const ProfileMatch.none(),
    1 => ProfileMatch.single(matches.single),
    _ => ProfileMatch.ambiguous(matches),
  };
}

String _collapseLower(String value) =>
    value.trim().replaceAll(_whitespaceRun, ' ').toLowerCase();

final _whitespaceRun = RegExp(r'\s+');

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
