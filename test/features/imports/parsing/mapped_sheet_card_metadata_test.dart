// P2-3 part 1: `Dr`/`Cr` on printed CSV/XLSX summary amounts follow the
// statement's polarity (D-043b) and must name a total's own side.
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/features/imports/domain/csv_mapping.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/mapped_sheet_parser.dart';
import 'package:expense_manager/features/imports/parsing/sheet_table.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:flutter_test/flutter_test.dart';

const _labels = {
  'Opening Balance': 'openingBalance',
  'Closing Balance': 'closingBalance',
  'Total Debits': 'totalDebits',
  'Total Credits': 'totalCredits',
};

const _mapping = CsvMapping(
  dateColumn: 'Date',
  narrationColumn: 'Narration',
  debitColumn: 'Debit',
  creditColumn: 'Credit',
  metadataLabels: {
    ..._labels,
    'Statement From': 'periodStart',
    'Statement To': 'periodEnd',
  },
);

/// A card or bank sheet with [summary] label rows above the table.
ParsedStatement _parse(
  StatementType type,
  List<List<String>> summary, {
  List<List<String>>? rows,
}) => parseMappedSheet(
  SheetTable([
    ...summary,
    ['Date', 'Narration', 'Debit', 'Credit'],
    ...?rows,
    if (rows == null) ['05/04/2025', 'SYNTH SHOP', '100.00', ''],
  ]),
  _mapping,
  statementType: type,
  parserId: 'sheet-mapped/v1',
);

List<String> _issueCodes(ParsedStatement s) => [
  for (final i in s.issues) i.code,
];

Money? _field(ParsedStatement s, String field) => switch (field) {
  'openingBalance' => s.metadata.openingBalance,
  'closingBalance' => s.metadata.closingBalance,
  'totalDebits' => s.metadata.totalDebits,
  'totalCredits' => s.metadata.totalCredits,
  _ => throw ArgumentError(field),
};

String _labelOf(String field) =>
    _labels.entries.firstWhere((e) => e.value == field).key;

void main() {
  group('balances follow the statement polarity', () {
    test('card Dr opening is owed (+) and Cr closing is in credit (−); a '
        'matching card statement reconciles', () {
      final s = _parse(
        StatementType.creditCard,
        [
          ['Statement From', '01/04/2025'],
          ['Statement To', '30/04/2025'],
          ['Opening Balance', '10,000.00 Dr'],
          ['Closing Balance', '500.00 Cr'],
        ],
        rows: [
          ['05/04/2025', 'SYNTH SHOP', '100.00', ''],
          ['10/04/2025', 'SYNTH PAYMENT', '', '10,600.00'],
        ],
      );
      expect(s.issues, isEmpty);
      expect(s.metadata.openingBalance, const Money(1000000));
      expect(s.metadata.closingBalance, const Money(-50000));
      expect(reconcileStatement(s).status, ReconciliationStatus.reconciled);
    });

    test('bank Dr opening stays overdrawn (−)', () {
      final s = _parse(StatementType.bank, [
        ['Opening Balance', '2,000.00 Dr'],
      ]);
      expect(_issueCodes(s), isNot(contains('invalid_metadata')));
      expect(s.metadata.openingBalance, const Money(-200000));
    });

    test('bank Cr closing is positive', () {
      final s = _parse(StatementType.bank, [
        ['Closing Balance', '2,000.00 Cr'],
      ]);
      expect(s.metadata.closingBalance, const Money(200000));
    });
  });

  group('totals take only their own marker', () {
    for (final type in StatementType.values) {
      test(
        '${type.name}: Total Debits Dr and Total Credits Cr are positive',
        () {
          final s = _parse(type, [
            ['Total Debits', '10,000.00 Dr'],
            ['Total Credits', '300.00 Cr'],
          ]);
          expect(_issueCodes(s), isNot(contains('invalid_metadata')));
          expect(s.metadata.totalDebits, const Money(1000000));
          expect(s.metadata.totalCredits, const Money(30000));
        },
      );

      test(
        '${type.name}: Total Debits Cr and Total Credits Dr are invalid',
        () {
          for (final (label, text) in [
            ('Total Debits', '10.00 Cr'),
            ('Total Credits', '10.00 Dr'),
          ]) {
            final s = _parse(type, [
              [label, text],
            ]);
            expect(_issueCodes(s), contains('invalid_metadata'), reason: label);
            expect(s.metadata.totalDebits, isNull);
            expect(s.metadata.totalCredits, isNull);
          }
        },
      );
    }
  });

  group('marker forms', () {
    for (final text in ['(Dr) 10,000.00', '10,000.00 DR.', '10,000.00 dr']) {
      test('"$text" is accepted as a card Dr opening', () {
        final s = _parse(StatementType.creditCard, [
          ['Opening Balance', text],
        ]);
        expect(_issueCodes(s), isNot(contains('invalid_metadata')));
        expect(s.metadata.openingBalance, const Money(1000000));
      });
    }

    for (final text in ['-10,000.00 Dr', '(10,000.00) Cr', 'Dr']) {
      test('"$text" is invalid_metadata', () {
        final s = _parse(StatementType.creditCard, [
          ['Opening Balance', text],
        ]);
        expect(_issueCodes(s), contains('invalid_metadata'));
        expect(
          s.issues.firstWhere((i) => i.code == 'invalid_metadata').message,
          'Printed openingBalance value is invalid.',
        );
        expect(s.metadata.openingBalance, isNull);
      });
    }

    test('"0.00 Cr" is zero', () {
      final s = _parse(StatementType.creditCard, [
        ['Closing Balance', '0.00 Cr'],
      ]);
      expect(_issueCodes(s), isNot(contains('invalid_metadata')));
      expect(s.metadata.closingBalance, Money.zero);
    });
  });

  group('values without a marker are unchanged', () {
    for (final type in StatementType.values) {
      for (final field in _labels.values) {
        test('${type.name} $field', () {
          for (final text in ['1,234.50', '-500.00', '(500.00)', '+75.25']) {
            final s = _parse(type, [
              [_labelOf(field), text],
            ]);
            expect(_issueCodes(s), isNot(contains('invalid_metadata')));
            expect(
              _field(s, field),
              parseStatementAmount(text)!.value,
              reason: text,
            );
          }
          final s = _parse(type, [
            [_labelOf(field), '1,234.50'],
          ]);
          expect(_field(s, field), const Money(123450));
        });
      }
    }
  });
}
