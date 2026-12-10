/// AI tier 1 (TASK-035): the schema Gemini answers with, and the pure
/// validation of a proposed PDF layout against the real document.
///
/// Only column ranges, flags and labels come from the model's answer. Every
/// number and date in an accepted statement comes from [parseWithLayout] over
/// the real [ExtractedDocument].
library;

import '../../ai/domain/masking_service.dart';
import '../parsing/layout_table_parser.dart';
import '../parsing/statement_values.dart';
import '../parsing/table_start.dart';
import 'extracted_document.dart';
import 'pdf_layout.dart';
import 'statement_models.dart';

part 'ai_extraction_checks.dart';
part 'ai_extraction_prompt.dart';

/// Why a layout proposal was refused; the first failing check decides.
enum LayoutRejection {
  schema,
  headerLine,
  layout,
  labelNotFound,
  noRows,
  misaligned,
  uncoveredLine,
}

/// Outcome of [validateLayoutProposal].
sealed class LayoutProposal {
  const LayoutProposal();
}

/// A proposal that passed every check, with the locally parsed statement.
final class LayoutAccepted extends LayoutProposal {
  /// Creates an accepted proposal.
  const LayoutAccepted({
    required this.layout,
    required this.statement,
    required this.headerPageNumber,
    required this.headerLineIndex,
  });

  final PdfLayout layout;

  /// Parsed from the real document; no value in it comes from the answer.
  final ParsedStatement statement;

  /// Page of the header line ([ExtractedPage.pageNumber]).
  final int headerPageNumber;

  /// 0-based index into the header page's lines (`n - 1` from the id
  /// `p<page>l<n>`).
  final int headerLineIndex;
}

/// A proposal refused for [reason].
final class LayoutRejected extends LayoutProposal {
  /// Creates a rejected proposal.
  const LayoutRejected(this.reason);

  final LayoutRejection reason;
}

/// Provenance of an AI-assisted import, stored in the batch evidence.
final class AiEvidence {
  /// Creates evidence; throws [FormatException] for blank fields or a hash
  /// that is not 64 lower-case hex characters.
  AiEvidence({
    required this.route,
    required this.promptVersion,
    required this.model,
    required this.payloadSha256,
  }) {
    if (route.trim().isEmpty ||
        promptVersion.trim().isEmpty ||
        model.trim().isEmpty) {
      throw const FormatException('ai evidence fields must not be blank.');
    }
    if (!_sha256Hex.hasMatch(payloadSha256)) {
      throw const FormatException(
        'ai.payloadSha256 must be 64 lower-case hex characters.',
      );
    }
  }

  /// Strict decoder: exactly the four keys, all non-blank strings.
  factory AiEvidence.fromJson(Map<String, Object?> json) {
    if (json.length != _evidenceKeys.length ||
        !json.keys.every(_evidenceKeys.contains)) {
      throw const FormatException(
        'ai must have exactly route, promptVersion, model and payloadSha256.',
      );
    }
    String read(String key) {
      final value = json[key];
      if (value is! String) {
        throw FormatException('ai.$key must be a string.');
      }
      return value;
    }

    return AiEvidence(
      route: read('route'),
      promptVersion: read('promptVersion'),
      model: read('model'),
      payloadSha256: read('payloadSha256'),
    );
  }

  final String route;
  final String promptVersion;
  final String model;
  final String payloadSha256;

  /// Encodes the four fields.
  Map<String, Object?> toJson() => {
    'route': route,
    'promptVersion': promptVersion,
    'model': model,
    'payloadSha256': payloadSha256,
  };
}

final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

const _evidenceKeys = {'route', 'promptVersion', 'model', 'payloadSha256'};

/// Checks [answer] (untrusted model output) against [sent] and the real
/// [doc]. Never throws for any [answer].
LayoutProposal validateLayoutProposal(
  Map<String, Object?> answer, {
  required ExtractedDocument doc,
  required MaskedDocument sent,
}) {
  // 1. schema
  final parsed = _readAnswer(answer);
  if (parsed == null) return const LayoutRejected(LayoutRejection.schema);

  // 2. headerLine
  final header = _headerLineIndex(parsed.headerLineId, sent);
  if (header == null ||
      !_headerIsAboveFirstDatedLine(
        header.pageNumber,
        header.lineIndex,
        parsed,
        doc,
      ) ||
      !_hasTwoKeptWords(parsed.headerLineId, sent)) {
    return const LayoutRejected(LayoutRejection.headerLine);
  }

  // 3. labelNotFound (duplicate labels count as a schema failure)
  final seenLabels = <String>{};
  for (final label in parsed.labels) {
    if (!seenLabels.add(_normalise(label.text))) {
      return const LayoutRejected(LayoutRejection.schema);
    }
  }
  final sentTexts = [for (final line in sent.lines) _normalise(line.text)];
  for (final label in parsed.labels) {
    final needle = _normalise(label.text);
    if (!sentTexts.any((text) => text.contains(needle))) {
      return const LayoutRejected(LayoutRejection.labelNotFound);
    }
    for (final run in _letterRun.allMatches(label.text)) {
      if (!MaskingService.isKeptWord(run[0]!)) {
        return const LayoutRejected(LayoutRejection.labelNotFound);
      }
    }
  }

  // 4. layout
  final PdfLayout layout;
  try {
    final columns = [
      for (final c in parsed.columns)
        LayoutColumn(field: c.field, left: c.left, right: c.right),
    ]..sort((a, b) => a.left.compareTo(b.left));
    layout = PdfLayout(
      version: 1,
      statementType: parsed.statementType,
      headerSynonyms: const {},
      columns: columns,
      dateOrder: DateOrder.dayFirst,
      twoDigitYearCentury: parsed.twoDigitYear ? 2000 : null,
      dateHasTime: parsed.dateHasTime,
      newestFirst: parsed.newestFirst,
      unsignedAmountMeans: parsed.unsignedAmountMeans == 'none'
          ? null
          : parsed.unsignedAmountMeans,
      summaryLabels: {for (final l in parsed.labels) l.text: l.field},
    );
  } on FormatException {
    return const LayoutRejected(LayoutRejection.layout);
  }

  // 5. local parse of the real, whole document from the header line on, so
  // cover pages above it can neither add rows nor misaligned rows.
  final statement = parseWithLayout(
    doc,
    layout,
    parserId: 'pdf-layout-ai/v1',
    tableStart: TableStart(
      pageNumber: header.pageNumber,
      lineIndex: header.lineIndex,
    ),
  );
  if (statement.rows.isEmpty) {
    return const LayoutRejected(LayoutRejection.noRows);
  }
  final misaligned =
      statement.issues.any((i) => i.code == _misalignedCode) ||
      statement.rows.any((r) => r.issues.any((i) => i.code == _misalignedCode));
  if (misaligned) return const LayoutRejected(LayoutRejection.misaligned);
  if (_hasUncoveredLine(doc, statement)) {
    return const LayoutRejected(LayoutRejection.uncoveredLine);
  }

  // 6. accepted
  return LayoutAccepted(
    layout: layout,
    statement: statement,
    headerPageNumber: header.pageNumber,
    headerLineIndex: header.lineIndex,
  );
}

const _misalignedCode = 'misaligned_row';

final _letterRun = RegExp('[A-Za-z]+');
final _whitespaceRun = RegExp(r'\s+');
final _headerId = RegExp(r'^p([1-9][0-9]*)l([1-9][0-9]*)$');

String _normalise(String text) =>
    text.toLowerCase().replaceAll(_whitespaceRun, ' ').trim();

final class _Column {
  const _Column(this.field, this.left, this.right);
  final LayoutField field;
  final double left;
  final double right;
}

final class _Label {
  const _Label(this.text, this.field);
  final String text;
  final String field;
}

final class _Answer {
  const _Answer({
    required this.statementType,
    required this.headerLineId,
    required this.columns,
    required this.dateHasTime,
    required this.twoDigitYear,
    required this.newestFirst,
    required this.unsignedAmountMeans,
    required this.labels,
  });
  final StatementType statementType;
  final String headerLineId;
  final List<_Column> columns;
  final bool dateHasTime;
  final bool twoDigitYear;
  final bool newestFirst;
  final String unsignedAmountMeans;
  final List<_Label> labels;
}

bool _hasExactKeys(Map<Object?, Object?> map, Set<String> keys) =>
    map.length == keys.length &&
    map.keys.every((k) => k is String && keys.contains(k));

T? _enumByName<T extends Enum>(Object? raw, List<T> values) {
  if (raw is! String) return null;
  for (final value in values) {
    if (value.name == raw) return value;
  }
  return null;
}

/// Returns the typed answer, or null when any schema rule fails.
_Answer? _readAnswer(Map<String, Object?> answer) {
  if (!_hasExactKeys(answer, _answerKeys)) return null;

  final statementType = _enumByName(
    answer['statementType'],
    StatementType.values,
  );
  final headerLineId = answer['headerLineId'];
  final dateHasTime = answer['dateHasTime'];
  final twoDigitYear = answer['twoDigitYear'];
  final newestFirst = answer['newestFirst'];
  final unsigned = answer['unsignedAmountMeans'];
  if (statementType == null ||
      headerLineId is! String ||
      dateHasTime is! bool ||
      twoDigitYear is! bool ||
      newestFirst is! bool ||
      unsigned is! String ||
      !_unsignedValues.contains(unsigned)) {
    return null;
  }

  final rawColumns = answer['columns'];
  if (rawColumns is! List || rawColumns.length < 2 || rawColumns.length > 12) {
    return null;
  }
  final columns = <_Column>[];
  for (final item in rawColumns) {
    if (item is! Map || !_hasExactKeys(item, _columnKeys)) return null;
    final field = _enumByName(item['field'], LayoutField.values);
    final left = item['left'];
    final right = item['right'];
    if (field == null || left is! num || right is! num) return null;
    final l = left.toDouble();
    final r = right.toDouble();
    if (!l.isFinite || !r.isFinite || l < 0 || l >= r || r > 2000) {
      return null;
    }
    columns.add(_Column(field, l, r));
  }

  final rawLabels = answer['summaryLabels'];
  if (rawLabels is! List || rawLabels.length > 12) return null;
  final labels = <_Label>[];
  for (final item in rawLabels) {
    if (item is! Map || !_hasExactKeys(item, _labelKeys)) return null;
    final text = item['label'];
    final field = item['field'];
    if (text is! String ||
        text.length < 2 ||
        text.length > 60 ||
        field is! String ||
        !_summaryFields.contains(field)) {
      return null;
    }
    labels.add(_Label(text, field));
  }

  return _Answer(
    statementType: statementType,
    headerLineId: headerLineId,
    columns: columns,
    dateHasTime: dateHasTime,
    twoDigitYear: twoDigitYear,
    newestFirst: newestFirst,
    unsignedAmountMeans: unsigned,
    labels: labels,
  );
}
