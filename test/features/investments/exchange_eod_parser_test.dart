import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/parsing/exchange_eod_parser.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_price_files.dart';

// Literal copy of the probe header (§2.3), not the constant.
const String header =
    'TradDt,BizDt,Sgmt,Src,FinInstrmTp,FinInstrmId,ISIN,TckrSymb,SctySrs,'
    'XpryDt,FininstrmActlXpryDt,StrkPric,OptnTp,FinInstrmNm,OpnPric,HghPric,'
    'LwPric,ClsPric,LastPric,PrvsClsgPric,UndrlygPric,SttlmPric,OpnIntrst,'
    'ChngInOpnIntrst,TtlTradgVol,TtlTrfVal,TtlNbOfTxsExctd,SsnId,'
    'NewBrdLotQty,Rmks,Rsvd1,Rsvd2,Rsvd3,Rsvd4';

final LocalDate today = LocalDate(2026, 11, 26);
final LocalDate tradeDay = LocalDate(2026, 11, 25);

/// A probe-shaped UDiFF line (34 fields) with the given fields.
String udiffLine({
  String date = '2026-11-25',
  String sgmt = 'CM',
  String src = 'NSE',
  String isin = 'INE000000019',
  String name = 'Example Co Ltd',
  String close = '123.45',
}) =>
    '$date,$date,$sgmt,$src,STK,12345,$isin,EXMPL,EQ,,,,,$name,'
    '120.00,125.00,119.00,$close,123.40,121.00,,$close,,,1234,'
    '152341.23,99,F1,1,,,,,';

PriceFile nse(List<String> lines, {String head = header}) => parseExchangeEod(
  priceBytes([head, ...lines].join('\n')),
  source: PriceSource.nse,
);

Matcher throwsProblem(PriceFileProblem problem) => throwsA(
  isA<PriceFileException>().having((e) => e.problem, 'problem', problem),
);

void main() {
  test('the probe-shaped line has 34 fields and parses', () {
    expect(udiffLine().split(','), hasLength(34));
    final file = nse([udiffLine()]);
    expect(file.kind, PriceFileKind.exchange);
    expect(file.source, PriceSource.nse);
    expect(
      file.rows.single,
      PriceRow(
        isin: 'INE000000019',
        date: tradeDay,
        price: const UnitPrice(123450000),
      ),
    );
    expect(file.naLines, 0);
  });

  group('text and structure', () {
    test('empty bytes and whitespace-only text are empty', () {
      for (final source in [PriceSource.nse, PriceSource.bse]) {
        expect(
          () => parseExchangeEod(Uint8List(0), source: source),
          throwsProblem(PriceFileProblem.empty),
        );
        expect(
          () => parseExchangeEod(priceBytes('\r\n  \n'), source: source),
          throwsProblem(PriceFileProblem.empty),
        );
      }
    });

    test('HTML bodies are htmlBody, not badHeader', () {
      for (final text in [
        '\n\n   <!DOCTYPE html>\n<html></html>',
        syntheticNse404Html,
        syntheticBseSoft404Html,
      ]) {
        for (final source in [PriceSource.nse, PriceSource.bse]) {
          expect(
            () => parseExchangeEod(priceBytes(text), source: source),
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
        ...priceBytes('$header\n${udiffLine()}\n'),
      ]);
      expect(
        parseExchangeEod(bytes, source: PriceSource.nse).rows,
        hasLength(1),
      );
    });

    test('spaces around header names are trimmed', () {
      final spaced = header.split(',').map((n) => ' $n ').join(',');
      expect(nse([udiffLine()], head: spaced).rows, hasLength(1));
    });

    test('a renamed, missing or extra header column is badHeader', () {
      final names = header.split(',');
      final renamed = [...names]..[17] = 'ClosePrice';
      final missing = [...names]..removeAt(33);
      final extra = [...names, 'Rsvd5'];
      for (final head in [renamed, missing, extra]) {
        expect(
          () => nse([udiffLine()], head: head.join(',')),
          throwsProblem(PriceFileProblem.badHeader),
        );
      }
    });

    test('a malformed byte inside a name is harmless', () {
      final text = '$header\n${udiffLine(name: 'Example ~ Co')}\n';
      final bytes = Uint8List.fromList([
        for (final byte in priceBytes(text)) byte == 0x7E ? 0xFF : byte,
      ]);
      expect(bytes, contains(0xFF));
      final file = parseExchangeEod(bytes, source: PriceSource.nse);
      expect(file.rows.single.price, const UnitPrice(123450000));
    });

    test('a trailing blank line is ignored', () {
      final file = parseExchangeEod(
        priceBytes('$header\n${udiffLine()}\n\n  \n'),
        source: PriceSource.nse,
      );
      expect(file.dataLines, 1);
      expect(file.parsedLines, 1);
    });
  });

  group('line rules', () {
    bool parses(String line) => nse([line]).parsedLines == 1;

    test('a quoted name containing a comma parses', () {
      expect(parses(udiffLine(name: '"Example Co, Ltd"')), isTrue);
      expect(parses(udiffLine(name: '"Example ""Q"" Co"')), isTrue);
      expect(parses(udiffLine(name: '""')), isTrue);
    });

    test('an unclosed quote or text after a closing quote fails', () {
      expect(parses(udiffLine(name: '"Example Co')), isFalse);
      expect(parses(udiffLine(name: '"Example" Co')), isFalse);
      expect(
        parses(udiffLine(name: 'x').replaceFirst(',,,,,', ',,,,,"')),
        isFalse,
      );
    });

    test('33 and 35 fields fail', () {
      final line = udiffLine();
      expect(parses(line.substring(0, line.length - 1)), isFalse);
      expect(parses('$line,'), isFalse);
    });

    test('Src must match the source and Sgmt must be CM', () {
      expect(parses(udiffLine(src: 'BSE')), isFalse);
      expect(parses(udiffLine(sgmt: 'FO')), isFalse);
      final bse = parseExchangeEod(
        priceBytes('$header\r\n${udiffLine(src: 'BSE')}\r\n'),
        source: PriceSource.bse,
      );
      expect(bse.rows, hasLength(1));
      expect(bse.source, PriceSource.bse);
    });

    test('a bad ISIN fails', () {
      for (final isin in ['', 'ine000000019', 'INE00000001', 'INE00000001X']) {
        expect(parses(udiffLine(isin: isin)), isFalse, reason: isin);
      }
    });

    test('TradDt must be a real ISO date', () {
      expect(parses(udiffLine(date: '2026-02-30')), isFalse);
      expect(parses(udiffLine(date: '25-11-2026')), isFalse);
      expect(parses(udiffLine(date: '2028-02-29')), isTrue);
    });

    test('empty, zero, negative and 7-decimal ClsPric fail', () {
      for (final close in ['', '0.00', '-5.00', '1.1234567', 'abc']) {
        expect(parses(udiffLine(close: close)), isFalse, reason: close);
      }
    });

    test('amfi and cas sources are an ArgumentError', () {
      for (final source in [PriceSource.amfi, PriceSource.cas]) {
        expect(
          () => parseExchangeEod(priceBytes(header), source: source),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Exchange source must be nse or bse.',
            ),
          ),
        );
      }
    });
  });

  group('duplicates', () {
    test('an identical ISIN line twice is one row', () {
      final file = nse([udiffLine(), udiffLine(name: 'Other Name')]);
      expect(file.rows, hasLength(1));
      expect(file.parsedLines, 2);
      expect(file.ambiguousLines, 0);
    });

    test('a conflicting ISIN is dropped whole and counted', () {
      final file = nse([
        udiffLine(),
        udiffLine(isin: 'INE000000029'),
        udiffLine(close: '123.46'),
        udiffLine(),
      ]);
      expect(file.rows.map((r) => r.isin), ['INE000000029']);
      expect(file.ambiguousLines, 3);
    });
  });

  group('realistic files', () {
    test('NSE (LF) and BSE (CRLF) with 1,000 rows are valid', () {
      for (final (src, source, end) in [
        ('NSE', PriceSource.nse, '\n'),
        ('BSE', PriceSource.bse, '\r\n'),
      ]) {
        final text = syntheticUdiffText(
          date: tradeDay,
          src: src,
          rows: 1000,
          lineEnd: end,
        );
        expect(text.contains('\r\n'), end == '\r\n');
        final file = parseExchangeEod(priceBytes(text), source: source);
        expect(file.rows, hasLength(1000));
        expect(file.dataLines, 1000);
        expect(file.rows.first.isin, syntheticExchangeIsin(1));
        expect(file.fileDate, tradeDay);
        expect(validatePriceFile(file, today: today), isNull);
      }
    });

    test('999 rows are tooFewRows', () {
      final file = parseExchangeEod(
        priceBytes(syntheticUdiffText(date: tradeDay, src: 'NSE', rows: 999)),
        source: PriceSource.nse,
      );
      expect(
        validatePriceFile(file, today: today),
        PriceFileProblem.tooFewRows,
      );
    });

    test('a BSE file parsed as NSE parses nothing', () {
      final file = parseExchangeEod(
        priceBytes(syntheticUdiffText(date: tradeDay, src: 'BSE', rows: 1000)),
        source: PriceSource.nse,
      );
      expect(file.rows, isEmpty);
      expect(file.dataLines, 1000);
    });

    test('rows on two trade dates are mixedDates', () {
      final file = parseExchangeEod(
        priceBytes(
          syntheticUdiffText(
            date: tradeDay,
            src: 'NSE',
            rows: 1000,
            extraLines: [udiffLine(date: '2026-11-24', isin: 'INE999999999')],
          ),
        ),
        source: PriceSource.nse,
      );
      expect(
        validatePriceFile(file, today: today),
        PriceFileProblem.mixedDates,
      );
    });
  });
}
