import 'dart:convert';

import '../../../core/database/app_database.dart';
import '../../../core/dates/local_date.dart';

final class SettingsRepository {
  SettingsRepository(this.database);
  final AppDatabase database;

  /// India's April–March financial year (D-011).
  static const int defaultFinancialYearStartMonth = 4;

  Future<int> financialYearStartMonth() async {
    final row = await (database.select(
      database.appSettings,
    )..where((t) => t.key.equals('financialYearStartMonth'))).getSingleOrNull();
    if (row == null) return defaultFinancialYearStartMonth;
    final value = jsonDecode(row.valueJson);
    if (value is! int || value < 1 || value > 12) {
      throw StateError('Invalid financial-year setting.');
    }
    return value;
  }

  Future<void> setFinancialYearStartMonth(int month) async {
    RangeError.checkValueInInterval(month, 1, 12, 'month');
    await write('financialYearStartMonth', month);
  }

  /// Whether the user has enabled optional Gemini AI features (defaults to `false`).
  Future<bool> aiEnabled() async {
    final row = await (database.select(
      database.appSettings,
    )..where((t) => t.key.equals('aiEnabled'))).getSingleOrNull();
    if (row == null) return false;
    final value = jsonDecode(row.valueJson);
    if (value is! bool) {
      throw StateError('Invalid AI setting.');
    }
    return value;
  }

  /// Persists whether optional Gemini AI features are enabled.
  Future<void> setAiEnabled(bool enabled) => write('aiEnabled', enabled);

  /// The selected Gemini model id, or `null` when none is chosen.
  Future<String?> aiModel() async {
    final value = await read('aiModel');
    if (value == null) return null;
    if (value is! String) {
      throw StateError('Invalid AI setting.');
    }
    return value;
  }

  /// Persists the selected Gemini model id, or clears it when [model] is `null`.
  Future<void> setAiModel(String? model) => write('aiModel', model);

  static const String _aiCallCountKey = 'aiCallCount';
  static final RegExp _aiCallMonthPattern = RegExp(r'^\d{4}-\d{2}$');

  /// AI generate calls sent in [today]'s calendar month (0 when none or another month).
  Future<int> aiCallsThisMonth(LocalDate today) async {
    final stored = _parseAiCallCount(await read(_aiCallCountKey));
    if (stored == null || stored.month != _aiCallMonth(today)) return 0;
    return stored.count;
  }

  /// Counts one AI generate call in [today]'s month (a new month restarts at 1).
  Future<void> recordAiCall(LocalDate today) => database.transaction(() async {
    final stored = _parseAiCallCount(await read(_aiCallCountKey));
    final month = _aiCallMonth(today);
    final count = stored != null && stored.month == month
        ? stored.count + 1
        : 1;
    await write(_aiCallCountKey, {'month': month, 'count': count});
  });

  static String _aiCallMonth(LocalDate date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}';

  /// The stored `{"month", "count"}` pair, `null` when no row exists.
  static ({String month, int count})? _parseAiCallCount(Object? value) {
    if (value == null) return null;
    if (value is! Map<String, Object?> ||
        value.length != 2 ||
        !value.containsKey('month') ||
        !value.containsKey('count')) {
      throw StateError('Invalid AI setting.');
    }
    final month = value['month'];
    final count = value['count'];
    if (month is! String ||
        !_aiCallMonthPattern.hasMatch(month) ||
        count is! int ||
        count < 1) {
      throw StateError('Invalid AI setting.');
    }
    final monthNumber = int.parse(month.substring(5));
    if (monthNumber < 1 || monthNumber > 12) {
      throw StateError('Invalid AI setting.');
    }
    return (month: month, count: count);
  }

  Future<Object?> read(String key) async {
    final row = await (database.select(
      database.appSettings,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row == null ? null : jsonDecode(row.valueJson);
  }

  Future<void> write(String key, Object? value) async {
    if (key.trim().isEmpty) throw ArgumentError('A setting key is required.');
    if (key == 'financialYearStartMonth' &&
        (value is! int || value < 1 || value > 12)) {
      throw ArgumentError('Financial-year start month must be 1–12.');
    }
    await database
        .into(database.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion.insert(key: key, valueJson: jsonEncode(value)),
        );
  }
}
