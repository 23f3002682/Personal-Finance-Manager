final _whitespaceRun = RegExp(r'\s+');
final _railPrefix = RegExp(r'^(upi)(?:\s*[/:-]\s*|\s+)|^(dr|cr)\s*[/:-]\s*');
final _referencePrefix = RegExp(
  r'^(?:ref(?:erence)?|rrn|utr)\s*[:/#=\-]\s*[a-z0-9][a-z0-9._-]*(?:\s*[/|:]\s*|\s+)',
);
final _upiNumericRef = RegExp(r'^\d{6,}\s*/\s*');

/// Folds whitespace runs to single spaces, trims, and lower-cases [value].
String foldText(String value) =>
    value.trim().toLowerCase().replaceAll(_whitespaceRun, ' ');

/// Removes only recognizable leading payment-rail/reference fields. Merchant
/// digits, punctuation and UPI IDs survive. The caller retains the original.
String normalizePayee(String narration) {
  var payee = foldText(narration);
  var sawUpi = false;
  while (payee.isNotEmpty) {
    final rail = _railPrefix.firstMatch(payee);
    if (rail != null) {
      sawUpi = sawUpi || rail.group(1) == 'upi';
      payee = payee.substring(rail.end).trim();
      continue;
    }
    final reference = _referencePrefix.firstMatch(payee);
    if (reference != null) {
      payee = payee.substring(reference.end).trim();
      continue;
    }
    // A bare long number is noise only in an explicit UPI slash field, never
    // in a merchant name such as "7 eleven" or an address such as "123456@upi".
    if (sawUpi) {
      final numericReference = _upiNumericRef.firstMatch(payee);
      if (numericReference != null) {
        payee = payee.substring(numericReference.end).trim();
        sawUpi = false;
        continue;
      }
    }
    break;
  }
  return payee;
}
