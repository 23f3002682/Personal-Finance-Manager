/// Longest tag name, in Unicode scalar values (Dart runes; SQLite length()).
const int maxTagNameRunes = 40;

final _whitespaceRun = RegExp(r'\s+');

/// The one stored spelling of a tag name.
/// Steps, in this order:
///  1. replace every run of whitespace (Dart RegExp `\s`) with one ASCII
///     space, then `trim()`;
///  2. empty → ArgumentError('Tag name must not be blank.');
///  3. any rune in U+0000–U+001F or U+007F–U+009F →
///     ArgumentError('Tag name must not contain control characters.');
///  4. more than [maxTagNameRunes] runes → ArgumentError('Tag name is too long.').
String normalizeTagName(String raw) {
  final name = raw.replaceAll(_whitespaceRun, ' ').trim();
  if (name.isEmpty) {
    throw ArgumentError('Tag name must not be blank.');
  }
  var runeCount = 0;
  for (final rune in name.runes) {
    if (rune <= 0x1F || (rune >= 0x7F && rune <= 0x9F)) {
      throw ArgumentError('Tag name must not contain control characters.');
    }
    runeCount++;
  }
  if (runeCount > maxTagNameRunes) {
    throw ArgumentError('Tag name is too long.');
  }
  return name;
}

/// Identity of a name for uniqueness: ASCII `A`–`Z` folded to `a`–`z`, every
/// other character unchanged (exactly SQLite `NOCASE`). "Goa Trip" and
/// "goa trip" are the same tag; "Éclair" and "éclair" are not (documented limit).
String tagNameKey(String name) {
  final units = name.codeUnits.map(
    (unit) => unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit,
  );
  return String.fromCharCodes(units);
}

/// A user label (D-040).
final class Tag {
  Tag({required this.id, required String name, this.archived = false})
    : name = normalizeTagName(name) {
    if (id.trim().isEmpty) {
      throw ArgumentError('Tag id must not be blank.');
    }
  }

  final String id;

  /// Normalised by [normalizeTagName].
  final String name;
  final bool archived;
}
