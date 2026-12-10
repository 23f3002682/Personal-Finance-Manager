import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:expense_manager/core/database/app_database.dart';
import 'package:expense_manager/core/database/database_opener.dart';
import 'package:expense_manager/core/security/key_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late File file;
  late _RecordingKeyStore keys;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('app_database_opener_');
    file = File('${directory.path}/ledger.db');
    keys = _RecordingKeyStore(42);
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  Future<AppDatabase> open(KeyStore store) =>
      AppDatabaseOpener.open(file: file, keyStore: store);

  Future<void> writeSecret() async {
    final db = await open(keys);
    try {
      await db
          .into(db.accounts)
          .insert(
            AccountsCompanion.insert(
              id: 'bank',
              name: 'Private account',
              type: 'bank',
              openingDate: '2024-02-29',
            ),
          );
      await db
          .into(db.appSettings)
          .insert(
            AppSettingsCompanion.insert(
              key: 'secret',
              valueJson: '"private-value"',
            ),
          );
    } finally {
      await db.close();
    }
  }

  Future<Map<String, List<int>>> filesSnapshot() async => {
    for (final entity in await directory.list(recursive: true).toList())
      if (entity is File) entity.path: await entity.readAsBytes(),
  };

  test(
    'encrypted opener creates one key and round-trips the full schema',
    () async {
      await writeSecret();
      final originalKey = await keys.read(KeyNames.database);
      expect(originalKey, hasLength(32));
      expect(keys.creates, 1);
      final bytes = await file.readAsBytes();
      expect(bytes.take(16), isNot(utf8.encode('SQLite format 3\u0000')));
      expect(latin1.decode(bytes), isNot(contains('private-value')));
      expect(latin1.decode(bytes), isNot(contains('Private account')));

      final reopened = await open(keys);
      try {
        expect(
          (await reopened.select(reopened.accounts).getSingle()).name,
          'Private account',
        );
        expect(
          (await reopened.select(reopened.appSettings).getSingle()).valueJson,
          '"private-value"',
        );
        expect(await reopened.customSelect('PRAGMA cipher').get(), isNotEmpty);
        expect(
          (await reopened.customSelect('PRAGMA foreign_keys').getSingle())
              .read<int>('foreign_keys'),
          1,
        );
      } finally {
        await reopened.close();
      }
      expect(await keys.read(KeyNames.database), originalKey);
      expect(keys.creates, 1);
      expect(keys.deletes, 0);

      final unkeyed = sqlite3.open(file.path);
      try {
        expect(
          () => unkeyed.select('SELECT * FROM app_settings'),
          throwsA(isA<SqliteException>()),
        );
      } finally {
        unkeyed.close();
      }
    },
  );

  test(
    'wrong key fails closed without changing database or either key',
    () async {
      await writeSecret();
      final originalKey = await keys.read(KeyNames.database);
      final wrongKeys = _RecordingKeyStore(99);
      final wrongKey = await wrongKeys.create(KeyNames.database);
      expect(wrongKey, isNot(originalKey));
      final before = await filesSnapshot();

      await expectLater(open(wrongKeys), throwsA(isA<DatabaseOpenException>()));

      expect(await filesSnapshot(), before);
      expect(await keys.read(KeyNames.database), originalKey);
      expect(await wrongKeys.read(KeyNames.database), wrongKey);
      expect(wrongKeys.creates, 1);
      expect(wrongKeys.deletes, 0);
      final recovered = await open(keys);
      try {
        expect(
          (await recovered.select(recovered.appSettings).getSingle()).key,
          'secret',
        );
      } finally {
        await recovered.close();
      }
    },
  );

  test(
    'missing key refuses existing data without creating a replacement',
    () async {
      await writeSecret();
      final originalKey = await keys.read(KeyNames.database);
      final missingKeys = _RecordingKeyStore(1);
      final before = await filesSnapshot();

      await expectLater(
        open(missingKeys),
        throwsA(isA<DatabaseOpenException>()),
      );

      expect(await filesSnapshot(), before);
      expect(await missingKeys.read(KeyNames.database), isNull);
      expect(missingKeys.creates, 0);
      expect(missingKeys.deletes, 0);
      expect(await keys.read(KeyNames.database), originalKey);
      final recovered = await open(keys);
      try {
        expect(await recovered.select(recovered.accounts).get(), hasLength(1));
      } finally {
        await recovered.close();
      }
    },
  );

  for (final suffix in ['', '-wal', '-shm']) {
    test(
      'missing key treats an existing $suffix file as retained data',
      () async {
        await File('${file.path}$suffix').writeAsBytes([1, 2, 3, 4]);
        final before = await filesSnapshot();
        await expectLater(open(keys), throwsA(isA<DatabaseOpenException>()));
        expect(await filesSnapshot(), before);
        expect(keys.creates, 0);
        expect(keys.deletes, 0);
        expect(await keys.read(KeyNames.database), isNull);
      },
    );
  }

  test(
    'invalid key lengths are rejected without overwriting keys or files',
    () async {
      await writeSecret();
      final before = await filesSnapshot();
      for (final length in [1, 16, 31, 33, 64]) {
        final invalid = _RecordingKeyStore(length);
        final key = await invalid.create(KeyNames.database, length: length);
        await expectLater(open(invalid), throwsA(isA<DatabaseOpenException>()));
        expect(await invalid.read(KeyNames.database), key);
        expect(invalid.creates, 1);
        expect(invalid.deletes, 0);
        expect(await filesSnapshot(), before);
      }
    },
  );

  test(
    'plaintext database is not silently converted, reset or accepted',
    () async {
      final plain = sqlite3.open(file.path);
      plain.execute('CREATE TABLE retained (value TEXT)');
      plain.execute("INSERT INTO retained VALUES ('do not erase')");
      plain.close();
      final originalKey = await keys.create(KeyNames.database);
      final before = await filesSnapshot();

      await expectLater(open(keys), throwsA(isA<DatabaseOpenException>()));

      expect(await filesSnapshot(), before);
      expect(await keys.read(KeyNames.database), originalKey);
      expect(keys.creates, 1);
      expect(keys.deletes, 0);
    },
  );

  test(
    'secure-storage read errors propagate before touching retained data',
    () async {
      await writeSecret();
      final before = await filesSnapshot();
      final broken = _RecordingKeyStore(1)
        ..readFailure = StateError('storage locked');
      await expectLater(open(broken), throwsA(same(broken.readFailure)));
      expect(await filesSnapshot(), before);
      expect(broken.creates, 0);
      expect(broken.deletes, 0);
    },
  );
}

class _RecordingKeyStore extends InMemoryKeyStore {
  _RecordingKeyStore(int seed) : super(random: Random(seed));

  int creates = 0;
  int deletes = 0;
  Object? readFailure;

  @override
  Future<Uint8List?> read(String name) async {
    if (readFailure case final failure?) throw failure;
    return super.read(name);
  }

  @override
  Future<Uint8List> create(String name, {int length = 32}) {
    creates++;
    return super.create(name, length: length);
  }

  @override
  Future<void> delete(String name) {
    deletes++;
    return super.delete(name);
  }
}
