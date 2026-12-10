/// Masks sensitive characters while preserving layout (length, separators,
/// punctuation), so a masked dump still shows the *shape* of a statement.
///
/// * Digits become `9` (so `1,23,456.78` → `9,99,999.99`).
/// * Optionally letters become `x` / `X` (case preserved).
String maskText(String input, {bool digits = true, bool letters = false}) {
  final out = StringBuffer();
  for (final rune in input.runes) {
    final c = String.fromCharCode(rune);
    if (digits && _isDigit(rune)) {
      out.write('9');
    } else if (letters && _isLower(rune)) {
      out.write('x');
    } else if (letters && _isUpper(rune)) {
      out.write('X');
    } else {
      out.write(c);
    }
  }
  return out.toString();
}

bool _isDigit(int r) => r >= 0x30 && r <= 0x39;
bool _isLower(int r) => r >= 0x61 && r <= 0x7a;
bool _isUpper(int r) => r >= 0x41 && r <= 0x5a;
