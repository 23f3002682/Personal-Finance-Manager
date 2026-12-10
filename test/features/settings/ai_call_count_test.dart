import 'package:drift/native.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/settings/data/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settings;

  final nov = LocalDate(2026, 11, 24);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    settings = SettingsRepository(db);
  });

  test('no row counts as 0', () async {
    expect(await settings.aiCallsThisMonth(nov), 0);
    expect(await settings.read('aiCallCount'), isNull);
  });

  test('same month increments 1, 2, 3', () async {
    for (final expected in [1, 2, 3]) {
      await settings.recordAiCall(LocalDate(2026, 11, expected));
      expect(await settings.aiCallsThisMonth(nov), expected);
    }
    expect(await settings.read('aiCallCount'), {
      'month': '2026-11',
      'count': 3,
    });
  });

  test('a new month restarts at 1; the old month then reads 0', () async {
    await settings.recordAiCall(LocalDate(2026, 11, 30));
    await settings.recordAiCall(LocalDate(2026, 11, 30));

    await settings.recordAiCall(LocalDate(2026, 12, 1));

    expect(await settings.aiCallsThisMonth(LocalDate(2026, 12, 15)), 1);
    expect(await settings.aiCallsThisMonth(nov), 0);
    expect(await settings.read('aiCallCount'), {
      'month': '2026-12',
      'count': 1,
    });
  });

  test('31 Dec to 1 Jan changes the year', () async {
    await settings.recordAiCall(LocalDate(2026, 12, 31));
    await settings.recordAiCall(LocalDate(2026, 12, 31));
    expect(await settings.aiCallsThisMonth(LocalDate(2026, 12, 31)), 2);

    await settings.recordAiCall(LocalDate(2027, 1, 1));

    expect(await settings.aiCallsThisMonth(LocalDate(2027, 1, 1)), 1);
    expect(await settings.aiCallsThisMonth(LocalDate(2026, 12, 31)), 0);
    expect(await settings.read('aiCallCount'), {
      'month': '2027-01',
      'count': 1,
    });
  });

  test('the same month of another year is another month', () async {
    await settings.recordAiCall(LocalDate(2025, 11, 5));
    expect(await settings.aiCallsThisMonth(nov), 0);
  });

  group('malformed rows are errors from both methods', () {
    final bad = <String, Object?>{
      'list': <Object?>[],
      'missing count': {'month': '2026-11'},
      'count 0': {'month': '2026-11', 'count': 0},
      'negative count': {'month': '2026-11', 'count': -1},
      'slash month': {'month': '2026/11', 'count': 2},
      'extra key': {'month': '2026-11', 'count': 2, 'extra': true},
      'count as text': {'month': '2026-11', 'count': '2'},
      'count as decimal': {'month': '2026-11', 'count': 2.5},
      'month 13': {'month': '2026-13', 'count': 2},
      'short month': {'month': '2026-1', 'count': 2},
      'number': 3,
      'text': '2026-11',
    };
    for (final MapEntry(key: name, value: value) in bad.entries) {
      test(name, () async {
        await settings.write('aiCallCount', value);
        final invalid = throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Invalid AI setting.',
          ),
        );
        await expectLater(settings.aiCallsThisMonth(nov), invalid);
        await expectLater(settings.recordAiCall(nov), invalid);
        expect(
          await settings.read('aiCallCount'),
          value,
          reason: 'a failed record leaves the row as it was',
        );
      });
    }
  });
}
