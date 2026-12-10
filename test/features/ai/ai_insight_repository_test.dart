import 'dart:convert';

import 'package:drift/native.dart';
import 'package:expense_manager/core/common/clock.dart';
import 'package:expense_manager/core/common/id_generator.dart';
import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/features/ai/data/ai_insight_repository.dart';
import 'package:flutter_test/flutter_test.dart';

final _hashA = 'a' * 64;
final _hashB = '0123456789abcdef' * 4;

void main() {
  late AppDatabase db;
  late FixedClock clock;
  late AiInsightRepository repo;
  final mar = YearMonth(2025, 3);
  final apr = YearMonth(2025, 4);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedClock(DateTime.utc(2025, 4, 2, 10, 30));
    repo = AiInsightRepository(db, clock: clock, ids: SequentialIdGenerator());
  });

  Future<AiInsightRecord> put(
    YearMonth month, {
    String? hash,
    String promptVersion = 'review-v1',
    String model = 'gemini-test',
    String text = '{"v":1}',
  }) => repo.replace(
    kind: AiInsightKind.monthlyReview,
    month: month,
    inputHash: hash ?? _hashA,
    promptVersion: promptVersion,
    model: model,
    textOrJson: text,
  );

  Future<String> rows() async => jsonEncode([
    for (final row
        in await db.customSelect('SELECT * FROM ai_insights ORDER BY id').get())
      row.data,
  ]);

  test('replace stores a row that find returns', () async {
    final stored = await put(mar, hash: _hashB, text: 'review text');
    expect(stored.id, 'id-1');
    expect(stored.createdAt, DateTime.utc(2025, 4, 2, 10, 30));
    final found = (await repo.find(AiInsightKind.monthlyReview, mar))!;
    expect(found.id, 'id-1');
    expect(found.kind, AiInsightKind.monthlyReview);
    expect(found.month, mar);
    expect(found.inputHash, _hashB);
    expect(found.promptVersion, 'review-v1');
    expect(found.model, 'gemini-test');
    expect(found.textOrJson, 'review text');
    expect(found.createdAt, DateTime.utc(2025, 4, 2, 10, 30));
    expect(found.createdAt.isUtc, isTrue);
    final row = await db.select(db.aiInsights).getSingle();
    expect(row.ownerId, defaultProfileId);
    expect(row.month, '2025-03');
    expect(row.createdAt, '2025-04-02T10:30:00.000Z');
  });

  test('replace twice for one month keeps one row, the second', () async {
    await put(mar, text: 'first');
    clock.advance(const Duration(minutes: 5));
    await put(mar, hash: _hashB, text: 'second', model: 'other-model');
    final all = await db.select(db.aiInsights).get();
    expect(all, hasLength(1));
    final found = (await repo.find(AiInsightKind.monthlyReview, mar))!;
    expect(found.id, 'id-2');
    expect(found.textOrJson, 'second');
    expect(found.inputHash, _hashB);
    expect(found.model, 'other-model');
    expect(found.createdAt, DateTime.utc(2025, 4, 2, 10, 35));
  });

  test('different months keep two rows', () async {
    await put(mar, text: 'march');
    await put(apr, text: 'april');
    expect(await db.select(db.aiInsights).get(), hasLength(2));
    expect(
      (await repo.find(AiInsightKind.monthlyReview, mar))!.textOrJson,
      'march',
    );
    expect(
      (await repo.find(AiInsightKind.monthlyReview, apr))!.textOrJson,
      'april',
    );
  });

  test('find of a missing month is null', () async {
    await put(mar);
    expect(await repo.find(AiInsightKind.monthlyReview, apr), isNull);
  });

  test('another profile\'s row is never read or replaced (F16-2)', () async {
    await db.customStatement(
      "INSERT INTO profiles (id, name) VALUES ('other', 'Other')",
    );
    await db.customStatement(
      'INSERT INTO ai_insights (id, owner_id, month, kind, input_hash, '
      'prompt_version, model, text_or_json, created_at) VALUES '
      "('o1', 'other', '2025-03', 'monthlyReview', ?, 'review-v1', 'm', "
      "'theirs', '2025-04-01T00:00:00.000Z')",
      [_hashA],
    );
    expect(await repo.find(AiInsightKind.monthlyReview, mar), isNull);
    await put(mar, text: 'mine');
    final all = await db.select(db.aiInsights).get();
    expect(all, hasLength(2));
    final theirs = all.singleWhere((r) => r.ownerId == 'other');
    expect(theirs.id, 'o1');
    expect(theirs.textOrJson, 'theirs');
    final mine = all.singleWhere((r) => r.ownerId == defaultProfileId);
    expect(mine.textOrJson, 'mine');
    expect(
      (await repo.find(AiInsightKind.monthlyReview, mar))!.textOrJson,
      'mine',
    );
  });

  group('replace checks before any write', () {
    final cases = <String, Future<void> Function()>{
      'short hash': () => put(apr, hash: 'a' * 63),
      'long hash': () => put(apr, hash: 'a' * 65),
      'upper-case hash': () => put(apr, hash: 'A' * 64),
      'non-hex hash': () => put(apr, hash: 'g' * 64),
      'blank prompt version': () => put(apr, promptVersion: ' \t'),
      'empty prompt version': () => put(apr, promptVersion: ''),
      'blank model': () => put(apr, model: '  '),
      'empty text': () => put(apr, text: ''),
      'text over 16000': () => put(apr, text: 'x' * 16001),
    };
    for (final entry in cases.entries) {
      test(entry.key, () async {
        await put(mar);
        final before = await rows();
        await expectLater(entry.value(), throwsArgumentError);
        expect(await rows(), before);
      });
    }

    test('text of exactly 16000 is stored', () async {
      await put(mar, text: 'x' * 16000);
      expect(
        (await repo.find(AiInsightKind.monthlyReview, mar))!.textOrJson,
        hasLength(16000),
      );
    });

    test('a bad hash does not remove the existing row', () async {
      await put(mar, text: 'kept');
      await expectLater(put(mar, hash: 'bad'), throwsArgumentError);
      expect(
        (await repo.find(AiInsightKind.monthlyReview, mar))!.textOrJson,
        'kept',
      );
    });
  });

  group('SQL CHECKs reject direct inserts', () {
    Future<void> insert({
      String kind = 'monthlyReview',
      String? month = '2025-03',
      String? hash,
      String promptVersion = 'v',
      String model = 'm',
      String text = 't',
      String id = 'x',
    }) => db.customStatement(
      'INSERT INTO ai_insights (id, month, kind, input_hash, prompt_version, '
      'model, text_or_json, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [id, month, kind, hash ?? _hashA, promptVersion, model, text, 'now'],
    );

    test('a valid row is accepted', () async {
      await insert();
      expect(await db.select(db.aiInsights).get(), hasLength(1));
    });

    final bad = <String, Future<void> Function()>{
      'bad hash': () => insert(hash: 'A' * 64),
      'short hash': () => insert(hash: 'a' * 63),
      'non-hex hash': () => insert(hash: 'z' * 64),
      'unknown kind': () => insert(kind: 'question'),
      'monthlyReview without month': () => insert(month: null),
      'bad month text': () => insert(month: '2025-3'),
      'month 13': () => insert(month: '2025-13'),
      'month 00': () => insert(month: '2025-00'),
      'year 0000': () => insert(month: '0000-01'),
      'month with letters': () => insert(month: '20a5-01'),
      'blank prompt version': () => insert(promptVersion: ' '),
      'blank model': () => insert(model: ''),
      'empty text': () => insert(text: ''),
      'text over 16000': () => insert(text: 'x' * 16001),
    };
    for (final entry in bad.entries) {
      test(entry.key, () async {
        await expectLater(entry.value(), throwsA(isA<Exception>()));
        expect(await db.select(db.aiInsights).get(), isEmpty);
      });
    }

    test('a second row for the same owner, kind and month', () async {
      await insert(id: 'a');
      await expectLater(insert(id: 'b'), throwsA(isA<Exception>()));
      expect(await db.select(db.aiInsights).get(), hasLength(1));
    });
  });
}
