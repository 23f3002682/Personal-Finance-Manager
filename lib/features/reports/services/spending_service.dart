import '../../../core/dates/local_date.dart';
import '../../personal/data/category_repository.dart';
import '../data/report_queries.dart';
import '../domain/period.dart';
import '../domain/spending.dart';
import '../domain/spending_breakdowns.dart';
import 'report_service.dart';

/// Spending by category, optionally for one tag, and its comparisons with
/// like periods; all three dependencies use the same database.
final class SpendingService {
  /// Creates the service.
  SpendingService({
    required ReportQueries queries,
    required ReportService reports,
    required CategoryRepository categories,
  }) : _queries = queries,
       _reports = reports,
       _categories = categories;

  final ReportQueries _queries;
  final ReportService _reports;
  final CategoryRepository _categories;

  /// Net spending of [period] by top-level category, limited to [tagId] if
  /// given; the flags are always the whole period's.
  Future<SpendingByCategory> byCategory(ReportPeriod period, {String? tagId}) =>
      _queries.snapshot(() async {
        final facts = await _queries.facts(period, tagId: tagId);
        final categories = await _categories.categories();
        final flags = await _reports.flags(period);
        return buildSpendingByCategory(
          facts: facts,
          parentOf: {
            for (final category in categories) category.id: category.parentId,
          },
          flags: flags,
          tagId: tagId,
        );
      });

  /// Net spending of [period] by merchant, limited to [tagId] if given; the
  /// flags are always the whole period's.
  Future<MerchantSpending> byMerchant(ReportPeriod period, {String? tagId}) =>
      _queries.snapshot(() async {
        final facts = await _queries.merchantFacts(period, tagId: tagId);
        final flags = await _reports.flags(period);
        return buildMerchantSpending(
          period: period,
          facts: facts,
          flags: flags,
          tagId: tagId,
        );
      });

  /// Net spending of [period] per tag; tags overlap, so there is no total.
  Future<TagSpending> byTag(ReportPeriod period) => _queries.snapshot(() async {
    final facts = await _queries.tagFacts(period);
    final flags = await _reports.flags(period);
    return buildTagSpending(period: period, facts: facts, flags: flags);
  });

  /// [period] compared with the like period immediately before. With [today],
  /// a still-running period is compared with the same elapsed span of the
  /// period before (`ReportPeriod.previousToDate`), never a whole one.
  Future<SpendingComparison> vsPrevious(
    ReportPeriod period, {
    String? tagId,
    LocalDate? today,
  }) => _compare(
    period,
    today == null ? period.previous() : period.previousToDate(today),
    tagId,
  );

  /// [period] compared with the like period one year earlier.
  Future<SpendingComparison> vsLastYear(ReportPeriod period, {String? tagId}) =>
      _compare(period, period.sameLastYear(), tagId);

  Future<SpendingComparison> _compare(
    ReportPeriod period,
    ReportPeriod? other,
    String? tagId,
  ) => _queries.snapshot(() async {
    final current = await byCategory(period, tagId: tagId);
    final previous = other == null
        ? null
        : await byCategory(other, tagId: tagId);
    return compareSpending(current, previous);
  });
}
