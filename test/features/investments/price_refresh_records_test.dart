import 'dart:convert';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_records.dart';
import 'package:flutter_test/flutter_test.dart';

/// Through real JSON text, as `app_settings` stores it.
Object? viaText(Object? json) => jsonDecode(jsonEncode(json));

Map<String, Object?> without(Map<String, Object?> json, String key) =>
    Map.of(json)..remove(key);

Map<String, Object?> withValue(
  Map<String, Object?> json,
  String key,
  Object? value,
) => Map.of(json)..[key] = value;

void main() {
  final at = DateTime.utc(2026, 12, 2, 4, 30, 15, 123);

  group('keys', () {
    test('exact key texts', () {
      expect(lastAttemptKey('amfi'), 'prices.amfi.last');
      expect(lastOkKey('amfi'), 'prices.amfi.lastOk');
      expect(backfillMissesKey('amfi'), 'prices.amfi.backfillMisses');
      expect(lastOkKey('exchange'), 'prices.exchange.lastOk');
    });
    test('priceStateKeys of both feeds has the 6 keys', () {
      expect(priceStateKeys(['amfi', 'exchange']), [
        'prices.amfi.last',
        'prices.amfi.lastOk',
        'prices.amfi.backfillMisses',
        'prices.exchange.last',
        'prices.exchange.lastOk',
        'prices.exchange.backfillMisses',
      ]);
      expect(priceStateKeys(const []), isEmpty);
    });
  });

  group('FeedAttempt', () {
    final okAttempt = FeedAttempt(
      atUtc: at,
      result: 'ok',
      fileDate: LocalDate(2026, 12, 1),
      rowsWritten: 12,
    );
    final good = okAttempt.toJson();

    test('toJson shape: UTC with Z, ISO date, nulls kept', () {
      expect(good, {
        'atUtc': '2026-12-02T04:30:15.123Z',
        'result': 'ok',
        'problem': null,
        'fileDate': '2026-12-01',
        'rowsWritten': 12,
      });
    });
    test('round-trip: ok', () {
      final back = FeedAttempt.fromJson(viaText(good))!;
      expect(back.atUtc, at);
      expect(back.atUtc.isUtc, isTrue);
      expect(back.result, 'ok');
      expect(back.problem, isNull);
      expect(back.fileDate, LocalDate(2026, 12, 1));
      expect(back.rowsWritten, 12);
    });
    test('round-trip: invalid with a problem, no file date', () {
      final failed = FeedAttempt(
        atUtc: at,
        result: 'invalid',
        problem: 'tooFewRows',
        rowsWritten: 0,
      );
      final back = FeedAttempt.fromJson(viaText(failed.toJson()))!;
      expect(back.result, 'invalid');
      expect(back.problem, 'tooFewRows');
      expect(back.fileDate, isNull);
      expect(back.rowsWritten, 0);
    });
    test('round-trip: every PriceFeedError name is accepted', () {
      for (final name in [
        'offline',
        'timeout',
        'blocked',
        'tooLarge',
        'notFound',
        'server',
        'badResponse',
        'invalid',
      ]) {
        final json = withValue(good, 'result', name);
        expect(FeedAttempt.fromJson(json)?.result, name, reason: name);
      }
    });
    test('a local (non-UTC) atUtc is written as UTC', () {
      final local = DateTime.fromMillisecondsSinceEpoch(
        at.millisecondsSinceEpoch,
      );
      final json = FeedAttempt(
        atUtc: local,
        result: 'ok',
        rowsWritten: 0,
      ).toJson();
      expect(json['atUtc'], '2026-12-02T04:30:15.123Z');
    });
    test('malformed shapes → null', () {
      final bad = <String, Object?>{
        'null': null,
        'not a map': 'ok',
        'a list': [good],
        'missing key': without(good, 'problem'),
        'extra key': withValue(good, 'isin', 'x'),
        'atUtc not a string': withValue(good, 'atUtc', 1),
        'atUtc garbage': withValue(good, 'atUtc', 'yesterday'),
        'atUtc without Z': withValue(good, 'atUtc', '2026-12-02T04:30:15.123'),
        'atUtc with offset': withValue(
          good,
          'atUtc',
          '2026-12-02T10:00:15.123+05:30',
        ),
        'atUtc null': withValue(good, 'atUtc', null),
        'bad file date': withValue(good, 'fileDate', '2026-02-30'),
        'file date not a string': withValue(good, 'fileDate', 20261201),
        'negative count': withValue(good, 'rowsWritten', -1),
        'count not an int': withValue(good, 'rowsWritten', 1.5),
        'count as text': withValue(good, 'rowsWritten', '12'),
        'count null': withValue(good, 'rowsWritten', null),
        'unknown result': withValue(good, 'result', 'exploded'),
        'result null': withValue(good, 'result', null),
        'problem without invalid': withValue(good, 'problem', 'tooFewRows'),
        'unknown problem': withValue(
          withValue(good, 'result', 'invalid'),
          'problem',
          'weird',
        ),
        'problem not a string': withValue(
          withValue(good, 'result', 'invalid'),
          'problem',
          3,
        ),
      };
      bad.forEach((name, json) {
        expect(FeedAttempt.fromJson(json), isNull, reason: name);
      });
    });
    test('invalid without a problem is accepted', () {
      final json = withValue(good, 'result', 'invalid');
      expect(FeedAttempt.fromJson(json)?.problem, isNull);
    });
  });

  group('FeedSuccess', () {
    final success = FeedSuccess(
      atUtc: at,
      fileDate: LocalDate(2026, 12, 1),
      rowsWritten: 3,
      instrumentIds: const ['b', 'a', 'c'],
    );
    final good = success.toJson();

    test('toJson shape; ids sorted', () {
      expect(good, {
        'atUtc': '2026-12-02T04:30:15.123Z',
        'fileDate': '2026-12-01',
        'rowsWritten': 3,
        'instrumentIds': ['a', 'b', 'c'],
      });
    });
    test('round-trip', () {
      final back = FeedSuccess.fromJson(viaText(good))!;
      expect(back.atUtc, at);
      expect(back.atUtc.isUtc, isTrue);
      expect(back.fileDate, LocalDate(2026, 12, 1));
      expect(back.rowsWritten, 3);
      expect(back.instrumentIds, ['a', 'b', 'c']);
    });
    test('an empty id list round-trips', () {
      final json = withValue(good, 'instrumentIds', <Object?>[]);
      expect(FeedSuccess.fromJson(json)?.instrumentIds, isEmpty);
    });
    test('malformed shapes → null', () {
      final bad = <String, Object?>{
        'null': null,
        'not a map': 3,
        'missing key': without(good, 'instrumentIds'),
        'extra key': withValue(good, 'result', 'ok'),
        'atUtc without Z': withValue(good, 'atUtc', '2026-12-02T04:30:15'),
        'atUtc with offset': withValue(
          good,
          'atUtc',
          '2026-12-02T10:00:15+05:30',
        ),
        'file date null': withValue(good, 'fileDate', null),
        'bad file date': withValue(good, 'fileDate', '2026-13-01'),
        'negative count': withValue(good, 'rowsWritten', -3),
        'count not an int': withValue(good, 'rowsWritten', 'x'),
        'ids not a list': withValue(good, 'instrumentIds', 'a'),
        'ids with a non-string': withValue(good, 'instrumentIds', ['a', 1]),
        'ids null': withValue(good, 'instrumentIds', null),
      };
      bad.forEach((name, json) {
        expect(FeedSuccess.fromJson(json), isNull, reason: name);
      });
    });
  });

  group('backfill misses', () {
    final misses = {
      LocalDate(2028, 3, 31): {'c', 'a'},
      LocalDate(2028, 1, 31): {'b'},
      LocalDate(2028, 2, 29): {'z', 'y'},
    };

    test('JSON keys and ids sorted on write', () {
      final json = backfillMissesToJson(misses);
      expect(json.keys.toList(), ['2028-01-31', '2028-02-29', '2028-03-31']);
      expect(json['2028-03-31'], ['a', 'c']);
      expect(json['2028-02-29'], ['y', 'z']);
      expect(
        jsonEncode(json),
        '{"2028-01-31":["b"],"2028-02-29":["y","z"],"2028-03-31":["a","c"]}',
      );
    });
    test('round-trip', () {
      final back = backfillMissesFromJson(
        viaText(backfillMissesToJson(misses)),
      );
      expect(back, misses);
    });
    test('empty map round-trips', () {
      expect(backfillMissesToJson(const {}), isEmpty);
      expect(backfillMissesFromJson(<String, Object?>{}), isEmpty);
    });
    test('malformed shapes → empty map', () {
      final bad = <String, Object?>{
        'null': null,
        'not a map': ['2028-03-31'],
        'bad date key': {
          '2028-03-31': ['a'],
          '2028-02-30': ['b'],
        },
        'value not a list': {'2028-03-31': 'a'},
        'id not a string': {
          '2028-03-31': ['a', 2],
        },
        'non-string key': {
          1: ['a'],
        },
      };
      bad.forEach((name, json) {
        expect(backfillMissesFromJson(json), isEmpty, reason: name);
      });
    });
  });
}
