import 'package:sqlite3/common.dart';

/// Cipher settings of the ledger database (D-037). Changing any value makes
/// every existing database unreadable; it needs a re-key migration.
abstract final class LedgerCipher {
  static const String name = 'chacha20';
  static const int kdfIter = 64007;
  static const int legacy = 0;
}

/// Selects the pinned cipher and applies [base64Key]. Must run before any
/// other statement on a freshly opened connection.
void applyLedgerCipher(CommonDatabase db, String base64Key) {
  if (db.select('PRAGMA cipher').isEmpty) {
    throw const DatabaseOpenException('Encrypted SQLite is unavailable.');
  }
  db.execute("PRAGMA cipher = '${LedgerCipher.name}'");
  db.execute('PRAGMA kdf_iter = ${LedgerCipher.kdfIter}');
  db.execute('PRAGMA legacy = ${LedgerCipher.legacy}');
  // Base64 is a restricted alphabet, not user-controlled SQL.
  db.execute("PRAGMA key = '$base64Key'");
  final selected = db.select('PRAGMA cipher');
  if (selected.rows.isEmpty ||
      selected.rows.first.isEmpty ||
      selected.rows.first.first != LedgerCipher.name) {
    throw StateError('Ledger cipher could not be selected.');
  }
}

final class DatabaseOpenException implements Exception {
  const DatabaseOpenException(this.message);
  final String message;
  @override
  String toString() => message;
}
