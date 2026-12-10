/// Why a report could not be produced.
enum ReportErrorCode { overflow }

/// A report failure; carries only a code, never amounts, ids or text.
final class ReportException implements Exception {
  /// Creates an exception for [code].
  const ReportException(this.code);

  /// The reason the report failed.
  final ReportErrorCode code;

  @override
  String toString() => 'ReportException(${code.name})';
}
