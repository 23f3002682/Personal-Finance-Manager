/// Why a CAS import commit or undo was refused (TASK-084 §2). Codes only:
/// never a folio, ISIN, name, figure, file name or hash. Pure Dart.
library;

import 'investment_errors.dart';

/// Why `CasImportService` refused a commit or an undo.
enum CasImportProblem {
  alreadyImported,
  reviewStale,
  nothingToCommit,
  categoryRequired,
  postConditionFailed,
  notFound,
  alreadyUndone,
  laterBatchDepends,
  undoBreaksRecords,
}

/// A CAS import commit or undo was refused for [problem].
final class CasImportException implements Exception {
  const CasImportException(this.problem, {this.recordProblem});

  final CasImportProblem problem;

  /// Set for undoBreaksRecords.
  final InvestmentProblem? recordProblem;

  // Codes only (AGENTS.md §5.1).
  @override
  String toString() => recordProblem == null
      ? 'CasImportException(${problem.name})'
      : 'CasImportException(${problem.name}, ${recordProblem!.name})';
}
