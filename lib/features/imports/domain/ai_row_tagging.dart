/// AI tier 2 (C-16, D-047): Gemini points at the transaction rows of a whole
/// statement; the app checks every pointer and builds the statement itself.
///
/// The answer contributes only line ids and word positions. Every date and
/// amount is parsed from the real words of the [ExtractedDocument], and every
/// direction is decided locally (marker, balance chain or one-sided
/// reconciliation). The statement type and date order come from the user.
library;

import '../../../core/dates/local_date.dart';
import '../../../core/money/money.dart';
import '../../ai/domain/masking_service.dart';
import '../../personal/domain/models.dart';
import '../parsing/layout_table_parser.dart';
import '../parsing/statement_values.dart';
import '../parsing/table_start.dart';
import 'extracted_document.dart';
import 'statement_models.dart';

part 'ai_row_tagging_build.dart';
part 'ai_row_tagging_checks.dart';
part 'ai_row_tagging_read.dart';

/// Parser id of every statement built from a tier-2 answer.
const String aiRowsParserId = 'pdf-ai-rows/v1';

/// Why a row-tagging answer was refused; the first failing rule decides.
enum RowsRejection {
  schema,
  unknownLine,
  lineReused,
  badRowShape,
  badPointer,
  pointerToMasked,
  unparseable,
  uncoveredLine,
  noRows,
}

/// Outcome of [validateRowTagging].
sealed class RowsProposal {
  const RowsProposal();
}

/// An answer that passed every rule, with the locally built statement.
final class RowsAccepted extends RowsProposal {
  /// Creates an accepted answer.
  const RowsAccepted(this.statement);

  /// Built from the real document; no value in it comes from the answer.
  final ParsedStatement statement;
}

/// An answer refused for [reason].
final class RowsRejected extends RowsProposal {
  /// Creates a refused answer.
  const RowsRejected(this.reason);

  final RowsRejection reason;
}

/// Checks [answer] (untrusted) against [sent] and the real [doc]; never
/// throws for any [answer]. [statementType] and [dateOrder] are chosen by the
/// user, never by the model.
RowsProposal validateRowTagging(
  Map<String, Object?> answer, {
  required ExtractedDocument doc,
  required MaskedDocument sent,
  required StatementType statementType,
  required DateOrder dateOrder,
}) {
  // 1. schema
  final typed = _readRowsAnswer(answer);
  if (typed == null) return const RowsRejected(RowsRejection.schema);

  // 2. unknownLine
  final refs = _resolveLineIds(typed, doc, sent);
  if (refs == null) return const RowsRejected(RowsRejection.unknownLine);

  // 3. lineReused
  if (_reusesLine(typed)) return const RowsRejected(RowsRejection.lineReused);

  // 4. badRowShape
  if (_hasBadRowShape(typed, refs)) {
    return const RowsRejected(RowsRejection.badRowShape);
  }

  // 5. badPointer
  if (_hasBadPointer(typed, refs)) {
    return const RowsRejected(RowsRejection.badPointer);
  }

  // 6. pointerToMasked
  if (_pointsAtMasked(typed, refs)) {
    return const RowsRejected(RowsRejection.pointerToMasked);
  }

  // 7. unparseable
  final values = _parseValues(
    typed,
    refs,
    statementType: statementType,
    dateOrder: dateOrder,
  );
  if (values == null) return const RowsRejected(RowsRejection.unparseable);

  // 8. uncoveredLine
  if (_leavesLineUncovered(typed, refs, doc, dateOrder)) {
    return const RowsRejected(RowsRejection.uncoveredLine);
  }

  // 9. noRows
  if (typed.rows.isEmpty) return const RowsRejected(RowsRejection.noRows);

  return RowsAccepted(_buildStatement(typed, refs, values, statementType));
}
