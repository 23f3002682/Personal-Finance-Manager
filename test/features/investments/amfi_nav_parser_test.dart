import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/parsing/amfi_nav_parser.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_price_files.dart';

// Literal copies of the probe headers (§2.1 / §2.2), not the constants.
const String latestHeader =
    'Scheme Code;ISIN Div Payout/ ISIN Growth;ISIN Div Reinvestment;'
    'Scheme Name;Plan;Option;Net Asset Value;Date';
const String historyHeader =
    'Scheme Code;NAV Name;Plan;Option;ISIN Div Payout/ISIN Growth;'
    'ISIN Div Reinvestment;Net Asset Value;Date';

final LocalDate today = LocalDate(2026, 11, 26);
final LocalDate tradeDay = LocalDate(2026, 11, 25);

/// A latest-layout line for code [code] with the given fields.
String latestLine({
  String code = '123456',
  String isin = 'INF000000019',
  String reinvest = '-',
  String nav = '48.1234',
  String date = '25-Nov-2026',
}) =>
    '$code;$isin;$reinvest;Example Scheme 17;Direct Plan;Growth Option;'
    '$nav;$date';

PriceFile latest(List<String> lines, {String header = latestHeader}) =>
    parseAmfiLatest(priceBytes([header, ...lines].join('\r\n')));

PriceFile history(List<String> lines, {String header = historyHeader}) =>
    parseAmfiHistory(priceBytes([header, ...lines].join('\r\n')));

Matcher throwsProblem(PriceFileProblem problem) => throwsA(
  isA<PriceFileException>().having((e) => e.problem, 'problem', problem),
);

void main() {
  test('probe sample line in both layouts uses the right ISIN columns', () {
    final l = latest([
      '100001;INF000000019;INF000000029;Example Scheme 1;Direct Plan;'
          'IDCW Option;12.5;25-Nov-2026',
    ]);
    expect(l.kind, PriceFileKind.amfiLatest);
    expect(l.source, PriceSource.amfi);
    expect(l.rows.single.isin, 'INF000000019');
    expect(l.rows.single.isinReinvest, 'INF000000029');
    expect(l.rows.single.amfiCode, '100001');

    final h = history([
      '100002;Example Scheme 2;Direct Plan;Weekly IDCW;INF000000039;'
          'INF000000049;12.5;25-Nov-2026',
      '100003;Example Scheme 3;Direct Plan;Weekly IDCW;;INF000000059;'
          '12.5;25-Nov-2026',
    ]);
    expect(h.kind, PriceFileKind.amfiHistory);
    expect(h.source, PriceSource.amfi);
    expect(h.rows[0].isin, 'INF000000039');
    expect(h.rows[0].isinReinvest, 'INF000000049');
    expect(h.rows[1].isin, isNull);
    expect(h.rows[1].isinReinvest, 'INF000000059');
  });

  group('text and structure', () {
    test('empty bytes and whitespace-only text are empty', () {
      for (final parse in [parseAmfiLatest, parseAmfiHistory]) {
        expect(
          () => parse(Uint8List(0)),
          throwsProblem(PriceFileProblem.empty),
        );
        expect(
          () => parse(priceBytes(' \r\n\t \n ')),
          throwsProblem(PriceFileProblem.empty),
        );
      }
    });

    test('HTML bodies are htmlBody, checked before the header', () {
      for (final parse in [parseAmfiLatest, parseAmfiHistory]) {
        for (final text in [
          '  \r\n\n  <!DOCTYPE html>\n<html></html>',
          syntheticNse404Html,
          syntheticBseSoft404Html,
          '\uFEFF<html>',
        ]) {
          expect(
            () => parse(priceBytes(text)),
            throwsProblem(PriceFileProblem.htmlBody),
          );
        }
      }
    });

    test('a UTF-8 BOM before the header parses', () {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...priceBytes('$latestHeader\r\n${latestLine()}'),
      ]);
      expect(parseAmfiLatest(bytes).rows, hasLength(1));
    });

    test('CRLF and LF both parse; blank lines anywhere are skipped', () {
      for (final end in ['\r\n', '\n']) {
        final text = [
          '',
          ' ',
          latestHeader,
          ' ',
          latestLine(),
          '',
          latestLine(code: '123457'),
          '',
        ].join(end);
        final file = parseAmfiLatest(priceBytes(text));
        expect(file.rows, hasLength(2));
        expect(file.rows.first.date, tradeDay);
        expect(file.dataLines, 2);
      }
    });

    test('spaces around header names are trimmed', () {
      final spaced = latestHeader.split(';').map((n) => ' $n ').join(';');
      expect(latest([latestLine()], header: spaced).rows, hasLength(1));
    });

    test("the design's old 6-column header is badHeader", () {
      const old =
          'Scheme Code;ISIN Div Payout/ ISIN Growth;ISIN Div Reinvestment;'
          'Scheme Name;Net Asset Value;Date';
      expect(
        () => latest([latestLine()], header: old),
        throwsProblem(PriceFileProblem.badHeader),
      );
    });

    test('a header of the other AMFI layout is badHeader', () {
      expect(
        () => latest([latestLine()], header: historyHeader),
        throwsProblem(PriceFileProblem.badHeader),
      );
      expect(
        () => history([], header: latestHeader),
        throwsProblem(PriceFileProblem.badHeader),
      );
    });

    test('header case and a data line as header are badHeader', () {
      expect(
        () => latest([], header: latestHeader.toUpperCase()),
        throwsProblem(PriceFileProblem.badHeader),
      );
      expect(
        () => parseAmfiLatest(priceBytes(latestLine())),
        throwsProblem(PriceFileProblem.badHeader),
      );
    });

    test('a malformed byte inside a heading line is harmless', () {
      final bytes = Uint8List.fromList([
        ...priceBytes('$latestHeader\r\n \r\nExample '),
        0xFF,
        ...priceBytes(' Mutual Fund\r\n${latestLine()}\r\n'),
      ]);
      final file = parseAmfiLatest(bytes);
      expect(file.rows, [
        PriceRow(
          amfiCode: '123456',
          isin: 'INF000000019',
          date: tradeDay,
          price: const UnitPrice(48123400),
        ),
      ]);
      expect(file.dataLines, 1);
    });

    test('a heading line without ";" is not counted anywhere', () {
      final file = latest([
        'Open Ended Schemes(Example’s Fund - Example Fund)',
        'Example Mutual Fund',
        latestLine(),
      ]);
      expect(file.dataLines, 1);
      expect(file.parsedLines, 1);
      expect(file.naLines, 0);
      expect(file.ambiguousLines, 0);
    });
  });

  group('NAV field', () {
    UnitPrice? navOf(String nav) {
      final file = latest([latestLine(nav: nav)]);
      expect(file.dataLines, 1);
      return file.rows.isEmpty ? null : file.rows.single.price;
    }

    test('NAV text becomes an exact integer price', () {
      expect(navOf('48.1234'), const UnitPrice(48123400));
      expect(navOf('99.99'), const UnitPrice(99990000));
      expect(navOf('1.123456'), const UnitPrice(1123456));
    });

    test('7 decimals, zero, negative and text fail', () {
      for (final nav in ['1.1234567', '0', '0.0000', '-1.5', 'abc', '']) {
        expect(navOf(nav), isNull, reason: nav);
      }
    });

    test('N.A. lines are counted apart and do not lower the rate', () {
      final file = latest([
        latestLine(nav: 'N.A.'),
        latestLine(code: '1', nav: 'n.a.'),
        latestLine(code: '2'),
      ]);
      expect(file.naLines, 2);
      expect(file.dataLines, 1);
      expect(file.parsedLines, 1);
      expect(file.rows.single.amfiCode, '2');
    });

    test('N.A. lines in a full file keep it valid', () {
      final file = parseAmfiLatest(
        priceBytes(
          syntheticAmfiLatestText(
            date: tradeDay,
            rows: 5000,
            extraLines: [
              for (var i = 0; i < 300; i++)
                '${200000 + i};-;-;Example Scheme N;Direct Plan;'
                    'Growth Option;N.A.;25-Nov-2026',
            ],
          ),
        ),
      );
      expect(file.naLines, 300);
      expect(file.dataLines, 5000);
      expect(validatePriceFile(file, today: today), isNull);
    });
  });

  group('line shape', () {
    int parsedOf(String line) => latest([line]).parsedLines;

    test('7 or 9 fields fail', () {
      final line = latestLine();
      expect(parsedOf(line), 1);
      expect(parsedOf(line.substring(0, line.lastIndexOf(';'))), 0);
      expect(parsedOf('$line;extra'), 0);
    });

    test('scheme code must be 1-9 ASCII digits, kept as text', () {
      expect(parsedOf(latestLine(code: 'A12345')), 0);
      expect(parsedOf(latestLine(code: '1234567890')), 0);
      expect(parsedOf(latestLine(code: '')), 0);
      expect(
        latest([latestLine(code: '000123')]).rows.single.amfiCode,
        '000123',
      );
    });

    test('dates follow DD-Mon-YYYY with a case-insensitive month', () {
      LocalDate? dateOf(String date) {
        final rows = latest([latestLine(date: date)]).rows;
        return rows.isEmpty ? null : rows.single.date;
      }

      expect(dateOf('25-nov-2026'), tradeDay);
      expect(dateOf('25-NOV-2026'), tradeDay);
      expect(dateOf('29-Feb-2028'), LocalDate(2028, 2, 29));
      for (final bad in [
        '5-Nov-2026',
        '31-Feb-2026',
        '29-Feb-2027',
        '00-Nov-2026',
        '25-Xyz-2026',
        '25-Nov-26',
        '2026-11-25',
        '25-Nov-0000',
      ]) {
        expect(dateOf(bad), isNull, reason: bad);
      }
    });

    test('odd ISINs become null and the row is kept', () {
      for (final isin in [
        '-',
        '',
        'inf999k99wo9',
        'INF99999999',
        'INF9999999999',
      ]) {
        final file = latest([latestLine(isin: isin, reinvest: isin)]);
        expect(file.rows, hasLength(1), reason: isin);
        expect(file.rows.single.isin, isNull, reason: isin);
        expect(file.rows.single.isinReinvest, isNull, reason: isin);
      }
    });

    test('scheme name, plan and option are not stored', () {
      expect(
        latest([latestLine()]).rows.single,
        PriceRow(
          amfiCode: '123456',
          isin: 'INF000000019',
          date: tradeDay,
          price: const UnitPrice(48123400),
        ),
      );
    });
  });

  group('duplicates', () {
    test('an identical AMFI line twice is one row, not ambiguous', () {
      final file = latest([latestLine(), latestLine()]);
      expect(file.rows, hasLength(1));
      expect(file.parsedLines, 2);
      expect(file.ambiguousLines, 0);
    });

    test('the same code with a different NAV drops that code', () {
      final file = latest([
        latestLine(code: '1'),
        latestLine(),
        latestLine(nav: '48.1235'),
      ]);
      expect(file.rows.map((r) => r.amfiCode), ['1']);
      expect(file.parsedLines, 3);
      expect(file.ambiguousLines, 2);
    });

    test('the same code with a different reinvest ISIN drops that code', () {
      final file = latest([
        latestLine(),
        latestLine(reinvest: 'INF000000029'),
        latestLine(),
      ]);
      expect(file.rows, isEmpty);
      expect(file.ambiguousLines, 3);
    });

    test('history: one conflicting date drops the code on every date', () {
      final from = LocalDate(2026, 11, 19);
      final text = syntheticAmfiHistoryText(
        from: from,
        to: tradeDay,
        schemes: 2,
        extraLines: [
          '100002;Example Scheme 2;Direct Plan;GROWTH;${syntheticAmfiIsin(2)};'
              ';77.7777;22-Nov-2026',
        ],
      );
      final file = parseAmfiHistory(priceBytes(text));
      expect(file.rows.any((r) => r.amfiCode == '100002'), isFalse);
      expect(file.rows.where((r) => r.amfiCode == '100001'), hasLength(7));
      expect(file.ambiguousLines, 8);
      expect(file.parsedLines, 15);
    });

    test('history: an identical repeat on one date is kept once', () {
      final file = history([
        '1;Example Scheme 1;Direct Plan;GROWTH;;;10.5;24-Nov-2026',
        '1;Example Scheme 1;Direct Plan;GROWTH;;;10.5;24-Nov-2026',
        '1;Example Scheme 1;Direct Plan;GROWTH;;;10.6;25-Nov-2026',
      ]);
      expect(file.rows.map((r) => r.date), [tradeDay.addDays(-1), tradeDay]);
      expect(file.ambiguousLines, 0);
    });
  });

  group('amfiDateText', () {
    test('formats with a 2-digit day and English month', () {
      expect(amfiDateText(LocalDate(2028, 3, 1)), '01-Mar-2028');
      expect(amfiDateText(LocalDate(2026, 12, 31)), '31-Dec-2026');
    });

    test('round-trips through the parser for all 12 months', () {
      for (var month = 1; month <= 12; month++) {
        final date = LocalDate(2027, month, LocalDate.daysInMonth(2027, month));
        final file = latest([latestLine(date: amfiDateText(date))]);
        expect(file.rows.single.date, date);
      }
    });
  });

  group('realistic files', () {
    test('a 5,000-row NAVAll.txt is valid; 4,999 is tooFewRows', () {
      final file = parseAmfiLatest(
        priceBytes(syntheticAmfiLatestText(date: tradeDay, rows: 5000)),
      );
      expect(file.rows, hasLength(5000));
      expect(file.dataLines, 5000);
      expect(file.fileDate, tradeDay);
      expect(validatePriceFile(file, today: today), isNull);
      final row = file.rows[16];
      expect(row.amfiCode, '100017');
      expect(row.isin, syntheticAmfiIsin(17));
      expect(row.isinReinvest, isNull);

      final short = parseAmfiLatest(
        priceBytes(syntheticAmfiLatestText(date: tradeDay, rows: 4999)),
      );
      expect(
        validatePriceFile(short, today: today),
        PriceFileProblem.tooFewRows,
      );
    });

    test('the 95% rule is exact on a parsed file', () {
      PriceFile withBad(int bad) => parseAmfiLatest(
        priceBytes(
          syntheticAmfiLatestText(
            date: tradeDay,
            rows: 5000,
            extraLines: [for (var i = 0; i < bad; i++) latestLine(nav: 'x')],
          ),
        ),
      );
      // 5000 / 5263 = 95.003%; 5000 / 5264 = 94.985%.
      expect(validatePriceFile(withBad(263), today: today), isNull);
      expect(
        validatePriceFile(withBad(264), today: today),
        PriceFileProblem.lowParseRate,
      );
    });

    test('a 7-day history range with a weekend skipped is valid', () {
      final from = LocalDate(2026, 11, 19);
      final file = parseAmfiHistory(
        priceBytes(
          syntheticAmfiHistoryText(
            from: from,
            to: tradeDay,
            schemes: 1000,
            skipDates: {LocalDate(2026, 11, 21), LocalDate(2026, 11, 22)},
          ),
        ),
      );
      expect(file.rows, hasLength(5000));
      expect(file.rows.any((r) => r.date == LocalDate(2026, 11, 21)), isFalse);
      expect(
        validatePriceFile(file, today: today, from: from, to: tradeDay),
        isNull,
      );
      expect(latestRowPerScheme(file).rows, hasLength(1000));
    });
  });
}
