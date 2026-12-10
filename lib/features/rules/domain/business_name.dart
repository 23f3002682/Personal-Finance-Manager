/// "Looks like a business" filter for G-01 AI category suggestions.
///
/// Only payees with positive business evidence are ever sent to the AI, as a
/// cleaned name that passed [MaskingService.merchantName]. Person-to-person
/// payees fail the evidence check and are never sent (D-049).
library;

import '../../ai/domain/masking_service.dart';
import '../../personal/domain/models.dart';
import 'learning.dart';

/// Words that mark a payee name as a business for G-01 (whole words, lower-case).
const Set<String> businessMarkerWords = {
  // corporate
  'pvt', 'private', 'ltd', 'limited', 'llp', 'inc', 'corp', 'corporation',
  'co', 'company', 'companies', 'india', 'international', 'industries',
  'enterprises', 'enterprise', 'group', 'holdings', 'ventures', 'solutions',
  'services', 'technologies', 'technology', 'tech', 'infotech', 'systems',
  'retail', 'retails', 'digital', 'online', 'networks', 'communications',
  'telecom', 'broadband',
  // shops
  'store', 'stores', 'mart', 'supermarket', 'hypermarket', 'bazaar', 'bazar',
  'traders', 'trading', 'agency', 'agencies', 'emporium', 'kirana',
  'provisions', 'provision', 'general', 'departmental', 'mall', 'shop',
  'shoppe', 'outlet',
  // food
  'restaurant', 'restaurants', 'cafe', 'hotel', 'hotels', 'dhaba', 'bakery',
  'bakers', 'sweets', 'foods', 'food', 'kitchen', 'canteen', 'caterers',
  'juice', 'pizza', 'biryani', 'dairy',
  // health
  'pharmacy', 'pharma', 'chemist', 'chemists', 'medical', 'medicals',
  'medicos', 'hospital', 'hospitals', 'clinic', 'clinics', 'diagnostics',
  'diagnostic', 'labs', 'lab', 'healthcare', 'dental', 'opticals', 'optical',
  // fuel and travel
  'petrol', 'petroleum', 'fuels', 'fuel', 'filling', 'station', 'motors',
  'automobiles', 'auto', 'travels', 'tours', 'transport', 'transports',
  'logistics', 'cabs', 'airlines', 'airways', 'railways', 'parking', 'toll',
  // other
  'textiles', 'garments', 'fashion', 'fashions', 'footwear', 'jewellers',
  'jewelers', 'electricals', 'electronics', 'mobiles', 'hardware', 'paints',
  'furniture', 'furnishings', 'stationery', 'books', 'salon', 'parlour', 'spa',
  'gym', 'fitness', 'school', 'academy', 'college', 'institute', 'university',
  'tutorials', 'classes', 'studio', 'studios', 'insurance', 'finance',
  'finserv', 'securities', 'broking', 'laundry', 'cinemas', 'cinema',
  'multiplex', 'entertainment', 'club', 'resort', 'resorts', 'lodge',
};

final RegExp _upiLongDigits = RegExp(r'\d{6,}');
final RegExp _upiFieldSeparator = RegExp(r'[/-]');
final RegExp _wordSeparator = RegExp(r'[^a-z0-9]+');

/// The cleaned, masked business name to send for [payeeKey], or `null` when
/// it does not look like a business and must never be sent.
/// [cardSpend] is true when the entry is on a `creditCard` account.
MaskedText? businessNameFor(String payeeKey, {required bool cardSpend}) {
  final proposal = proposeRule(
    narration: payeeKey,
    direction: EntryDirection.debit,
    kind: TransactionKind.expense,
  );
  if (proposal is! RuleProposal || proposal.payeeKey != payeeKey) return null;

  final upiShaped = payeeKey.contains('@') || _upiLongDigits.hasMatch(payeeKey);
  final name =
      (upiShaped
              ? payeeKey.split(_upiFieldSeparator).first
              : payeeKey.split('/').first)
          .trim();

  final hasEvidence =
      cardSpend ||
      name
          .split(_wordSeparator)
          .where((word) => word.isNotEmpty)
          .any(businessMarkerWords.contains);
  if (!hasEvidence) return null;

  return MaskingService.merchantName(name);
}
