import '../../../core/dates/local_date.dart';
import '../../ai/data/ai_insight_repository.dart';
import '../../ai/domain/ai_client.dart';
import '../domain/insights.dart';
import '../domain/monthly_review.dart';
import '../domain/monthly_review_answer.dart';

/// A stored or freshly made monthly review (G-02).
final class MonthlyReview {
  /// Creates a review; [lines] is copied unmodifiable.
  MonthlyReview({
    required this.month,
    required this.summary,
    required List<RenderedReviewLine> lines,
    required this.model,
    required this.promptVersion,
    required this.createdAt,
    required this.inputHash,
  }) : lines = List.unmodifiable(lines);

  /// The month reviewed.
  final YearMonth month;

  /// One or two sentences about the month.
  final String summary;

  /// Rendered sentences by insight index.
  final List<RenderedReviewLine> lines;

  /// The model that wrote it.
  final String model;

  /// The prompt version used.
  final String promptVersion;

  /// When it was stored (UTC).
  final DateTime createdAt;

  /// Fingerprint of the input it was made from.
  final String inputHash;

  /// True when [request] has the same input this review was made from.
  bool isCurrentFor(MonthlyReviewRequest request) =>
      inputHash == request.inputHash;
}

/// Builds, sends, checks and caches AI monthly reviews. Only [send] talks to
/// AI; the app works fully without it.
final class AiMonthlyReviewService {
  /// Creates the service over [repository].
  AiMonthlyReviewService({required this.repository});

  /// Where reviews are cached.
  final AiInsightRepository repository;

  /// Pure; never calls AI. Null when there is nothing to phrase.
  MonthlyReviewRequest? prepare(
    MonthlyInsights insights, {
    required Map<String, String> categoryNames,
  }) => buildMonthlyReviewRequest(insights, categoryNames: categoryNames);

  /// One generateJson call; validates, renders and stores. Nothing is stored on any failure.
  Future<MonthlyReview> send(
    MonthlyReviewRequest request,
    AiClient client, {
    required String? model,
  }) async {
    if (model == null || model.trim().isEmpty) {
      throw const AiException(AiErrorCode.noModel);
    }
    final answer = await client.generateJson(
      prompt: request.prompt,
      payload: request.payload,
    );
    final rendered = renderMonthlyReview(
      validateMonthlyReview(answer, request),
      request,
    );
    // Placeholders can expand past the column limit (F16-1).
    final encoded = encodeStoredReview(rendered);
    if (encoded.length > maxAiInsightTextLength) {
      throw const AiException(AiErrorCode.malformed);
    }
    final record = await repository.replace(
      kind: AiInsightKind.monthlyReview,
      month: request.month,
      inputHash: request.inputHash,
      promptVersion: request.prompt.version,
      model: model,
      textOrJson: encoded,
    );
    return _reviewOf(record, rendered);
  }

  /// The stored review of [month], or null.
  Future<MonthlyReview?> stored(YearMonth month) async {
    final record = await repository.find(AiInsightKind.monthlyReview, month);
    if (record == null) return null;
    return _reviewOf(record, decodeStoredReview(record.textOrJson));
  }

  MonthlyReview _reviewOf(AiInsightRecord record, RenderedMonthlyReview r) =>
      MonthlyReview(
        month: record.month!,
        summary: r.summary,
        lines: r.lines,
        model: record.model,
        promptVersion: record.promptVersion,
        createdAt: record.createdAt,
        inputHash: record.inputHash,
      );
}
