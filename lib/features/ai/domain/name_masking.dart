part of 'masking_service.dart';

/// Longest input either gate looks at; longer text is rejected unread.
const int _maxNameInputLength = 200;

/// Longest name either gate lets through.
const int _maxNameLength = 60;

final RegExp _nameWhitespaceRun = RegExp(r'\s+');
final RegExp _merchantNameChars = RegExp(r"^[a-z0-9 &.'\-]+$");
final RegExp _categoryNameChars = RegExp(
  r"^[\p{L}\p{M}0-9 &.,'()+/\-]+$",
  unicode: true,
);
final RegExp _nameAsciiDigit = RegExp(r'[0-9]');
final RegExp _paymentRailWord = RegExp(
  r'\b(?:upi|imps|neft|rtgs|mmt)\b',
  caseSensitive: false,
);

MaskedText? _merchantName(String text) {
  if (text.length > _maxNameInputLength) return null;
  final folded = text.trim().toLowerCase().replaceAll(_nameWhitespaceRun, ' ');
  if (folded.length < 3 || folded.length > _maxNameLength) return null;
  if (!_merchantNameChars.hasMatch(folded)) return null;
  if (_countAsciiLetters(folded) < 3) return null;
  if (_paymentRailWord.hasMatch(folded)) return null;
  // Any personal-data pattern found (email, UPI id, PAN, long number, title
  // + name, payment-rail segment) means the name is left out, never masked
  // and sent anyway.
  if (_maskSemantic(folded, ownNames: const []) != folded) return null;
  return MaskedText._(folded.replaceAll(_nameAsciiDigit, '9'), null);
}

MaskedText? _categoryName(String text) {
  if (text.length > _maxNameInputLength) return null;
  final collapsed = text.trim().replaceAll(_nameWhitespaceRun, ' ');
  if (collapsed.isEmpty || collapsed.length > _maxNameLength) return null;
  if (!_categoryNameChars.hasMatch(collapsed)) return null;
  if (_paymentRailWord.hasMatch(collapsed)) return null;
  if (_maskSemantic(collapsed, ownNames: const []) != collapsed) return null;
  return MaskedText._(collapsed, null);
}
