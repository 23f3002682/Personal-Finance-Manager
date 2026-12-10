/// Quality flags that travel with every report figure.
///
/// Statement-month counts count (account, month) cells.
final class ReportFlags {
  /// Creates flags; every value defaults to clean. Negative counts throw.
  ReportFlags({
    this.unclassifiedCount = 0,
    this.incompleteStatementMonths = 0,
    this.missingStatementMonths = 0,
    this.unknownValues = false,
    this.staleValues = false,
    this.estimatedValues = false,
    this.inTransit = false,
  }) {
    _requireNonNegative(unclassifiedCount, 'unclassifiedCount');
    _requireNonNegative(incompleteStatementMonths, 'incompleteStatementMonths');
    _requireNonNegative(missingStatementMonths, 'missingStatementMonths');
  }

  /// Clean flags: nothing to warn about.
  static final ReportFlags none = ReportFlags();

  /// Number of unclassified entries behind the figure.
  final int unclassifiedCount;

  /// Number of (account, month) cells whose statement is incomplete.
  final int incompleteStatementMonths;

  /// Number of (account, month) cells with no statement.
  final int missingStatementMonths;

  /// Some holding has no known value.
  final bool unknownValues;

  /// Some value is older than expected.
  final bool staleValues;

  /// Some value is an estimate.
  final bool estimatedValues;

  /// Some movement has a leg outside the period.
  final bool inTransit;

  /// True when unclassified entries make the figure provisional.
  bool get provisional => unclassifiedCount > 0;

  /// True when at least one statement month is incomplete.
  bool get incompleteStatements => incompleteStatementMonths > 0;

  /// True when at least one statement month is missing.
  bool get missingStatements => missingStatementMonths > 0;

  /// True when no flag is set and every count is zero.
  bool get isClean =>
      unclassifiedCount == 0 &&
      incompleteStatementMonths == 0 &&
      missingStatementMonths == 0 &&
      !unknownValues &&
      !staleValues &&
      !estimatedValues &&
      !inTransit;

  /// Combines two flag sets: counts add, booleans OR.
  ReportFlags merge(ReportFlags other) => ReportFlags(
    unclassifiedCount: unclassifiedCount + other.unclassifiedCount,
    incompleteStatementMonths:
        incompleteStatementMonths + other.incompleteStatementMonths,
    missingStatementMonths:
        missingStatementMonths + other.missingStatementMonths,
    unknownValues: unknownValues || other.unknownValues,
    staleValues: staleValues || other.staleValues,
    estimatedValues: estimatedValues || other.estimatedValues,
    inTransit: inTransit || other.inTransit,
  );

  @override
  bool operator ==(Object other) =>
      other is ReportFlags &&
      other.unclassifiedCount == unclassifiedCount &&
      other.incompleteStatementMonths == incompleteStatementMonths &&
      other.missingStatementMonths == missingStatementMonths &&
      other.unknownValues == unknownValues &&
      other.staleValues == staleValues &&
      other.estimatedValues == estimatedValues &&
      other.inTransit == inTransit;

  @override
  int get hashCode => Object.hash(
    unclassifiedCount,
    incompleteStatementMonths,
    missingStatementMonths,
    unknownValues,
    staleValues,
    estimatedValues,
    inTransit,
  );
}

void _requireNonNegative(int value, String name) {
  if (value < 0) {
    throw ArgumentError.value(value, name, 'Must not be negative');
  }
}
