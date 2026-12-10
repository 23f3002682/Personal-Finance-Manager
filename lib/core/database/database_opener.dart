import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';

import '../security/key_store.dart';
import 'app_database.dart';
import 'cipher_config.dart';

export 'cipher_config.dart' show DatabaseOpenException;

/// Own one connection per application, initialized in the main isolate.
/// Native setup always verifies the cipher, including in release builds.
abstract final class AppDatabaseOpener {
  static Future<AppDatabase> open({
    required File file,
    required KeyStore keyStore,
  }) async {
    final existing =
        await file.exists() ||
        await File('${file.path}-wal').exists() ||
        await File('${file.path}-shm').exists();
    var key = await keyStore.read(KeyNames.database);
    if (key == null && existing) {
      throw const DatabaseOpenException(
        'The database key is missing. Restore an encrypted backup; existing data was not changed.',
      );
    }
    key ??= await keyStore.getOrCreate(KeyNames.database);
    if (key.length != 32) {
      throw const DatabaseOpenException('The database key is invalid.');
    }
    await file.parent.create(recursive: true);
    final encodedKey = base64Encode(key);
    final database = AppDatabase(
      NativeDatabase(
        file,
        setup: (native) {
          applyLedgerCipher(native, encodedKey);
          native.execute('PRAGMA foreign_keys = ON');
          native.select('SELECT count(*) FROM sqlite_master');
        },
      ),
    );
    try {
      // Force lazy opening now, so callers never receive an unusable handle.
      await database.customSelect('SELECT 1').get();
      return database;
    } catch (_) {
      await database.close();
      throw const DatabaseOpenException(
        'Unable to unlock the database. No data or keys were reset.',
      );
    }
  }
}
