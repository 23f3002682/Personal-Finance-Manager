import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CsvMapping new fields and validation', () {
    test('round-trips dateHasTime, unsignedAmountMeans and normalized metadataLabels', () {
      final mapping = CsvMapping.fromJson({
        'dateColumn': 'Tran Date',
        'narrationColumn': 'Particulars',
        'amountColumn': 'Amount',
        'directionColumn': 'Cr/Dr',
        'balanceColumn': 'Balance',
        'dateOrder': 'monthFirst',
        'twoDigitYearCentury': 2000,
        'dateHasTime': true,
        'newestFirst': true,
        'unsignedAmountMeans': 'debit',
        'metadataLabels': {
          '  Opening   Balance : ': 'openingBalance',
          'Closing Balance:': 'closingBalance',
          'Statement From': 'periodStart',
          'To :': 'periodEnd',
          'Total Debits': 'totalDebits',
          'Total Credits': 'totalCredits',
        },
      });

      expect(mapping.dateHasTime, isTrue);
      expect(mapping.unsignedAmountMeans, 'debit');
      expect(mapping.metadataLabels, {
        'opening balance': 'openingBalance',
        'closing balance': 'closingBalance',
        'statement from': 'periodStart',
        'to': 'periodEnd',
        'total debits': 'totalDebits',
        'total credits': 'totalCredits',
      });

      final roundTripped = CsvMapping.fromJson(mapping.toJson());
      expect(roundTripped.dateHasTime, isTrue);
      expect(roundTripped.unsignedAmountMeans, 'debit');
      expect(roundTripped.metadataLabels, mapping.metadataLabels);

      final profile = BankProfile(
        id: 'bp-1',
        name: 'Card Sheet',
        statementType: StatementType.creditCard,
        sourceFormat: SourceFormat.xlsx,
        csvMapping: mapping,
        createdAt: DateTime.utc(2025, 4, 1),
        updatedAt: DateTime.utc(2025, 4, 1),
      );
      final decodedProfile = decodeProfileConfig(
        profile.configJson,
        sourceFormat: SourceFormat.xlsx,
      );
      expect(decodedProfile.csvMapping?.dateHasTime, isTrue);
      expect(decodedProfile.csvMapping?.unsignedAmountMeans, 'debit');
      expect(decodedProfile.csvMapping?.metadataLabels, mapping.metadataLabels);
    });

    test('defaults new fields when omitted', () {
      final mapping = CsvMapping.fromJson({
        'dateColumn': 'Date',
        'narrationColumn': 'Narration',
        'amountColumn': 'Amount',
      });
      expect(mapping.dateHasTime, isFalse);
      expect(mapping.unsignedAmountMeans, isNull);
      expect(mapping.metadataLabels, isEmpty);
    });

    test(
      'rejects unsignedAmountMeans without amountColumn or invalid value',
      () {
        expect(
          () => CsvMapping.fromJson({
            'dateColumn': 'Date',
            'narrationColumn': 'Narration',
            'debitColumn': 'Debit',
            'creditColumn': 'Credit',
            'unsignedAmountMeans': 'debit',
          }),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('unsignedAmountMeans'),
            ),
          ),
        );

        for (final bad in ['other', 123]) {
          expect(
            () => CsvMapping.fromJson({
              'dateColumn': 'Date',
              'narrationColumn': 'Narration',
              'amountColumn': 'Amount',
              'unsignedAmountMeans': bad,
            }),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains('unsignedAmountMeans'),
              ),
            ),
          );
        }
      },
    );

    test('rejects invalid dateHasTime and invalid metadataLabels', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': 'Narration',
          'amountColumn': 'Amount',
          'dateHasTime': 'true',
        }),
        throwsA(isA<FormatException>()),
      );

      for (final badLabels in [
        'not-a-map',
        {'': 'openingBalance'},
        {' : ': 'openingBalance'},
        {'Opening Balance': 100},
        {'Opening Balance': 'unknownField'},
        {
          'Opening Balance': 'openingBalance',
          'opening balance:': 'closingBalance',
        },
      ]) {
        expect(
          () => CsvMapping.fromJson({
            'dateColumn': 'Date',
            'narrationColumn': 'Narration',
            'amountColumn': 'Amount',
            'metadataLabels': badLabels,
          }),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('metadataLabels'),
            ),
          ),
        );
      }
    });

    test(
      'allows duplicate normalized metadataLabels keys with identical target',
      () {
        final mapping = CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': 'Narration',
          'amountColumn': 'Amount',
          'metadataLabels': {
            'Opening Balance': 'openingBalance',
            'opening balance:': 'openingBalance',
          },
        });
        expect(mapping.metadataLabels, {'opening balance': 'openingBalance'});
      },
    );
  });
}
