import 'dart:convert';

import 'package:expense_manager/features/imports/domain/bank_profile.dart';
import 'package:expense_manager/features/imports/parsing/statement_values.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  PdfLayout validPdfLayout({
    StatementType statementType = StatementType.bank,
    Map<String, LayoutField> headerSynonyms = const {},
    List<LayoutColumn>? columns,
    DateOrder dateOrder = DateOrder.dayFirst,
    int? twoDigitYearCentury,
    bool dateHasTime = false,
    bool newestFirst = false,
    String? unsignedAmountMeans,
    Map<String, String> summaryLabels = const {},
  }) => PdfLayout(
    statementType: statementType,
    headerSynonyms: headerSynonyms,
    columns:
        columns ??
        [
          LayoutColumn(field: LayoutField.date, left: 10, right: 80),
          LayoutColumn(field: LayoutField.narration, left: 80, right: 300),
          LayoutColumn(field: LayoutField.amount, left: 300, right: 400),
        ],
    dateOrder: dateOrder,
    twoDigitYearCentury: twoDigitYearCentury,
    dateHasTime: dateHasTime,
    newestFirst: newestFirst,
    unsignedAmountMeans: unsignedAmountMeans,
    summaryLabels: summaryLabels,
  );

  BankProfile buildProfile({
    required String id,
    String name = 'Profile',
    SourceFormat format = SourceFormat.csv,
    String signature = 'date|narration|amount',
    bool archived = false,
  }) {
    final now = DateTime.utc(2025, 4, 1);
    return BankProfile(
      id: id,
      name: name,
      institution: 'Sample Bank',
      statementType: StatementType.bank,
      sourceFormat: format,
      csvMapping: format == SourceFormat.pdf
          ? null
          : const CsvMapping(
              dateColumn: 'Date',
              narrationColumn: 'Narration',
              amountColumn: 'Amount',
            ),
      pdfLayout: format == SourceFormat.pdf ? validPdfLayout() : null,
      signature: signature,
      archived: archived,
      createdAt: now,
      updatedAt: now,
    );
  }

  test('enum wire values match database constraints', () {
    expect(StatementType.bank.wire, 'bank');
    expect(StatementType.creditCard.wire, 'creditCard');
    expect(SourceFormat.csv.wire, 'csv');
    expect(SourceFormat.xlsx.wire, 'xlsx');
    expect(SourceFormat.pdf.wire, 'pdf');
    expect(ProfileOrigin.manual.wire, 'manual');
    expect(ProfileOrigin.ai.wire, 'ai');
  });

  group('CsvMapping JSON and validation', () {
    test('round-trips every field with debit/credit columns', () {
      const mapping = CsvMapping(
        dateColumn: 'Txn Date',
        narrationColumn: 'Particulars',
        debitColumn: 'Withdrawal',
        creditColumn: 'Deposit',
        balanceColumn: 'Balance',
        referenceColumn: 'Ref No',
        dateOrder: DateOrder.monthFirst,
        twoDigitYearCentury: 2000,
        newestFirst: true,
        delimiter: ';',
      );
      final decoded = CsvMapping.fromJson(mapping.toJson());
      expect(decoded.dateColumn, 'Txn Date');
      expect(decoded.narrationColumn, 'Particulars');
      expect(decoded.debitColumn, 'Withdrawal');
      expect(decoded.creditColumn, 'Deposit');
      expect(decoded.amountColumn, isNull);
      expect(decoded.directionColumn, isNull);
      expect(decoded.balanceColumn, 'Balance');
      expect(decoded.referenceColumn, 'Ref No');
      expect(decoded.dateOrder, DateOrder.monthFirst);
      expect(decoded.twoDigitYearCentury, 2000);
      expect(decoded.newestFirst, isTrue);
      expect(decoded.delimiter, ';');
    });

    test('round-trips amountColumn and directionColumn', () {
      const mapping = CsvMapping(
        dateColumn: 'Date',
        narrationColumn: 'Details',
        amountColumn: 'Amount',
        directionColumn: 'Dr/Cr',
      );
      final decoded = CsvMapping.fromJson(mapping.toJson());
      expect(decoded.amountColumn, 'Amount');
      expect(decoded.directionColumn, 'Dr/Cr');
      expect(decoded.debitColumn, isNull);
      expect(decoded.creditColumn, isNull);
    });

    test('accepts minimal valid configs', () {
      final byAmount = CsvMapping.fromJson({
        'dateColumn': 'Date',
        'narrationColumn': 'Narration',
        'amountColumn': 'Amount',
      });
      expect(byAmount.delimiter, ',');
      expect(byAmount.dateOrder, DateOrder.dayFirst);
      expect(byAmount.newestFirst, isFalse);

      final debitOnly = CsvMapping.fromJson({
        'dateColumn': 'Date',
        'narrationColumn': 'Narration',
        'debitColumn': 'Debit',
      });
      expect(debitOnly.debitColumn, 'Debit');
      expect(debitOnly.creditColumn, isNull);
    });

    test('rejects blank dateColumn', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': '   ',
          'narrationColumn': 'Narration',
          'amountColumn': 'Amount',
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('dateColumn'),
          ),
        ),
      );
    });

    test('rejects blank narrationColumn', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': '',
          'amountColumn': 'Amount',
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('narrationColumn'),
          ),
        ),
      );
    });

    test('rejects missing amount and debit/credit columns', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': 'Narration',
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects both amountColumn and debitColumn/creditColumn', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': 'Narration',
          'amountColumn': 'Amount',
          'debitColumn': 'Debit',
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects directionColumn without amountColumn', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': 'Narration',
          'debitColumn': 'Debit',
          'creditColumn': 'Credit',
          'directionColumn': 'Dr/Cr',
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('directionColumn'),
          ),
        ),
      );
    });

    test('rejects invalid delimiter length or reserved characters', () {
      for (final bad in ['', '::', '"', '\n', null]) {
        expect(
          () => CsvMapping.fromJson({
            'dateColumn': 'Date',
            'narrationColumn': 'Narration',
            'amountColumn': 'Amount',
            'delimiter': bad,
          }),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('delimiter'),
            ),
          ),
        );
      }
    });

    test('rejects unknown JSON keys', () {
      expect(
        () => CsvMapping.fromJson({
          'dateColumn': 'Date',
          'narrationColumn': 'Narration',
          'amountColumn': 'Amount',
          'extraKey': true,
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('extraKey'),
          ),
        ),
      );
    });
  });

  group('PdfLayout JSON and validation', () {
    test('round-trips every field and normalizes headerSynonyms keys', () {
      final layout = PdfLayout(
        version: 1,
        statementType: StatementType.creditCard,
        headerSynonyms: {
          '  Withdrawal   Amt. ': LayoutField.debit,
          'Value\tDt': LayoutField.ignore,
        },
        columns: [
          LayoutColumn(field: LayoutField.date, left: 28, right: 84),
          LayoutColumn(field: LayoutField.valueDate, left: 84, right: 140),
          LayoutColumn(field: LayoutField.narration, left: 140, right: 320),
          LayoutColumn(field: LayoutField.reference, left: 320, right: 400),
          LayoutColumn(field: LayoutField.ignore, left: 400, right: 430),
          LayoutColumn(field: LayoutField.amount, left: 430, right: 500),
          LayoutColumn(field: LayoutField.direction, left: 500, right: 530),
          LayoutColumn(field: LayoutField.balance, left: 530, right: 600),
          LayoutColumn(field: LayoutField.ignore, left: 600, right: 650),
        ],
        dateOrder: DateOrder.monthFirst,
        twoDigitYearCentury: 2000,
        dateHasTime: true,
        newestFirst: true,
        unsignedAmountMeans: 'debit',
        summaryLabels: {
          'previous balance': 'openingBalance',
          'total amount due': 'closingBalance',
          'from date': 'periodStart',
          'to date': 'periodEnd',
          'total due': 'totalDue',
          'min due': 'minimumDue',
          'payment due date': 'dueDate',
        },
      );

      expect(layout.headerSynonyms, {
        'withdrawal amt.': LayoutField.debit,
        'value dt': LayoutField.ignore,
      });

      final decoded = PdfLayout.fromJson(layout.toJson());
      expect(decoded.version, 1);
      expect(decoded.statementType, StatementType.creditCard);
      expect(decoded.headerSynonyms, layout.headerSynonyms);
      expect(decoded.columns, hasLength(9));
      expect(decoded.columns[0].field, LayoutField.date);
      expect(decoded.columns[0].left, 28.0);
      expect(decoded.columns[0].right, 84.0);
      expect(decoded.columns[5].field, LayoutField.amount);
      expect(decoded.dateOrder, DateOrder.monthFirst);
      expect(decoded.twoDigitYearCentury, 2000);
      expect(decoded.dateHasTime, isTrue);
      expect(decoded.newestFirst, isTrue);
      expect(decoded.unsignedAmountMeans, 'debit');
      expect(decoded.summaryLabels, layout.summaryLabels);
    });

    test(
      'accepts minimal valid config with touching columns and 14400 bound',
      () {
        final layout = PdfLayout.fromJson({
          'version': 1,
          'statementType': 'bank',
          'columns': [
            {'field': 'date', 'left': 0, 'right': 100},
            {'field': 'narration', 'left': 100, 'right': 14000},
            {'field': 'debit', 'left': 14000, 'right': 14400},
          ],
        });
        expect(layout.version, 1);
        expect(layout.columns, hasLength(3));
        expect(layout.dateOrder, DateOrder.dayFirst);
        expect(layout.dateHasTime, isFalse);
        expect(layout.newestFirst, isFalse);
      },
    );

    test('rejects version other than 1', () {
      expect(
        () => PdfLayout(
          version: 2,
          statementType: StatementType.bank,
          columns: [
            LayoutColumn(field: LayoutField.date, left: 0, right: 50),
            LayoutColumn(field: LayoutField.narration, left: 50, right: 150),
            LayoutColumn(field: LayoutField.amount, left: 150, right: 200),
          ],
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('version'),
          ),
        ),
      );
    });

    test('rejects column bounds outside [0, 14400] or left >= right', () {
      expect(
        () => LayoutColumn(field: LayoutField.date, left: -1, right: 50),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => LayoutColumn(field: LayoutField.date, left: 50, right: 50),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => LayoutColumn(field: LayoutField.date, left: 60, right: 50),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => LayoutColumn(field: LayoutField.date, left: 10, right: 14400.1),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects overlapping columns even when unsorted', () {
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.amount, left: 100, right: 200),
            LayoutColumn(field: LayoutField.date, left: 10, right: 80),
            LayoutColumn(field: LayoutField.narration, left: 79.5, right: 110),
          ],
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('columns'),
          ),
        ),
      );
    });

    test('rejects duplicate non-ignore column fields', () {
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.date, left: 0, right: 50),
            LayoutColumn(field: LayoutField.date, left: 50, right: 100),
            LayoutColumn(field: LayoutField.narration, left: 100, right: 200),
            LayoutColumn(field: LayoutField.amount, left: 200, right: 250),
          ],
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects missing date column', () {
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.narration, left: 0, right: 100),
            LayoutColumn(field: LayoutField.amount, left: 100, right: 200),
          ],
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('date'),
          ),
        ),
      );
    });

    test('rejects missing narration column', () {
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.date, left: 0, right: 100),
            LayoutColumn(field: LayoutField.amount, left: 100, right: 200),
          ],
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('narration'),
          ),
        ),
      );
    });

    test('rejects missing amount/debit/credit or mixed amount + debit', () {
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.date, left: 0, right: 100),
            LayoutColumn(field: LayoutField.narration, left: 100, right: 200),
          ],
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.date, left: 0, right: 100),
            LayoutColumn(field: LayoutField.narration, left: 100, right: 200),
            LayoutColumn(field: LayoutField.amount, left: 200, right: 300),
            LayoutColumn(field: LayoutField.debit, left: 300, right: 400),
          ],
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects unsignedAmountMeans without an amount column', () {
      expect(
        () => validPdfLayout(
          columns: [
            LayoutColumn(field: LayoutField.date, left: 0, right: 100),
            LayoutColumn(field: LayoutField.narration, left: 100, right: 200),
            LayoutColumn(field: LayoutField.debit, left: 200, right: 300),
            LayoutColumn(field: LayoutField.credit, left: 300, right: 400),
          ],
          unsignedAmountMeans: 'debit',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('unsignedAmountMeans'),
          ),
        ),
      );
    });

    test('rejects unknown JSON keys on PdfLayout and LayoutColumn', () {
      final base = validPdfLayout().toJson();
      expect(
        () => PdfLayout.fromJson({...base, 'extra': 1}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('extra'),
          ),
        ),
      );
      expect(
        () => LayoutColumn.fromJson({
          'field': 'date',
          'left': 0,
          'right': 50,
          'extra': 1,
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'rejects invalid summaryLabels target or unsignedAmountMeans value',
      () {
        expect(
          () => validPdfLayout(summaryLabels: {'opening': 'unknownField'}),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('summaryLabels'),
            ),
          ),
        );
        expect(
          () => validPdfLayout(unsignedAmountMeans: 'unknown'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('unsignedAmountMeans'),
            ),
          ),
        );
      },
    );
  });

  group('BankProfile, signatures and matching', () {
    test('enforces format-config exclusivity and encodes configJson', () {
      final now = DateTime.utc(2025, 4, 1);
      expect(
        () => BankProfile(
          id: '1',
          name: 'Bad CSV',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.csv,
          pdfLayout: validPdfLayout(),
          createdAt: now,
          updatedAt: now,
        ),
        throwsArgumentError,
      );
      expect(
        () => BankProfile(
          id: '2',
          name: 'Bad PDF',
          statementType: StatementType.bank,
          sourceFormat: SourceFormat.pdf,
          csvMapping: const CsvMapping(
            dateColumn: 'D',
            narrationColumn: 'N',
            amountColumn: 'A',
          ),
          createdAt: now,
          updatedAt: now,
        ),
        throwsArgumentError,
      );

      final csvProfile = buildProfile(id: '3', format: SourceFormat.xlsx);
      final decodedCsv =
          jsonDecode(csvProfile.configJson) as Map<String, Object?>;
      expect(decodedCsv['kind'], 'csv');
      final roundTripCsv = decodeProfileConfig(
        csvProfile.configJson,
        sourceFormat: SourceFormat.xlsx,
      );
      expect(roundTripCsv.csvMapping?.dateColumn, 'Date');
      expect(roundTripCsv.pdfLayout, isNull);

      final pdfProfile = buildProfile(id: '4', format: SourceFormat.pdf);
      final decodedPdf =
          jsonDecode(pdfProfile.configJson) as Map<String, Object?>;
      expect(decodedPdf['kind'], 'pdf');
      final roundTripPdf = decodeProfileConfig(
        pdfProfile.configJson,
        sourceFormat: SourceFormat.pdf,
      );
      expect(roundTripPdf.pdfLayout?.columns, hasLength(3));
      expect(roundTripPdf.csvMapping, isNull);
    });

    test('a PDF layout statement type must match the profile type', () {
      final now = DateTime.utc(2025, 4, 1);
      BankProfile pdf(StatementType profile, StatementType layout) =>
          BankProfile(
            id: 'pdf',
            name: 'PDF',
            statementType: profile,
            sourceFormat: SourceFormat.pdf,
            pdfLayout: validPdfLayout(statementType: layout),
            createdAt: now,
            updatedAt: now,
          );
      for (final type in StatementType.values) {
        expect(pdf(type, type).pdfLayout!.statementType, type);
      }
      expect(
        () => pdf(StatementType.bank, StatementType.creditCard),
        throwsArgumentError,
      );
      expect(
        () => pdf(StatementType.creditCard, StatementType.bank),
        throwsArgumentError,
      );
    });

    test('a CSV profile of either statement type is unaffected', () {
      final now = DateTime.utc(2025, 4, 1);
      for (final type in StatementType.values) {
        final profile = BankProfile(
          id: 'csv-${type.name}',
          name: 'CSV',
          statementType: type,
          sourceFormat: SourceFormat.csv,
          csvMapping: const CsvMapping(
            dateColumn: 'D',
            narrationColumn: 'N',
            amountColumn: 'A',
          ),
          createdAt: now,
          updatedAt: now,
        );
        expect(profile.statementType, type);
      }
    });

    test('normalizeSignature trims, collapses whitespace, drops blanks and joins with |', () {
      expect(
        normalizeSignature([
          '  Txn  Date ',
          '',
          '   \t\n ',
          'Value\n  Dt.',
          'Withdrawal\tAmt. ',
        ]),
        'txn date|value dt.|withdrawal amt.',
      );
      expect(normalizeSignature(['', '  ']), '');
    });

    test(
      'matchProfiles handles single, ambiguous, none and archived profiles',
      () {
        final p1 = buildProfile(id: 'p1', signature: 'date|narration|amount');
        final p2 = buildProfile(id: 'p2', signature: 'date|narration|amount');
        final p3 = buildProfile(id: 'p3', signature: 'date|particulars|debit');
        final pArchived = buildProfile(
          id: 'p4',
          signature: 'date|narration|amount',
          archived: true,
        );
        final pEmptySig = buildProfile(id: 'p5', signature: '');

        final single = matchProfiles('date|narration|amount', [
          p1,
          p3,
          pArchived,
        ]);
        expect(single, isA<ProfileMatchSingle>());
        expect((single as ProfileMatchSingle).profile.id, 'p1');

        final ambiguous = matchProfiles('date|narration|amount', [
          p1,
          p2,
          p3,
          pArchived,
        ]);
        expect(ambiguous, isA<ProfileMatchAmbiguous>());
        expect((ambiguous as ProfileMatchAmbiguous).profiles.map((p) => p.id), [
          'p1',
          'p2',
        ]);

        expect(
          matchProfiles('other|header', [p1, p2, p3]),
          isA<ProfileMatchNone>(),
        );
        expect(
          matchProfiles('date|narration|amount', [pArchived]),
          isA<ProfileMatchNone>(),
        );
        expect(matchProfiles('', [pEmptySig]), isA<ProfileMatchNone>());
      },
    );
  });
}
