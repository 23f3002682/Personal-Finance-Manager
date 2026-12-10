import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/parsing/amfi_nav_parser.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/synthetic_price_files.dart';

final LocalDate today = LocalDate(2026, 11, 26);
final LocalDate tradeDay = LocalDate(2026, 11, 25);

PriceRow amfiRow(int i, {LocalDate? date, int micro = 10000000}) => PriceRow(
  amfiCode: '${100000 + i}',
  isin: syntheticAmfiIsin(i),
  date: date ?? tradeDay,
  price: UnitPrice(micro),
);

PriceRow exchangeRow(int i, {LocalDate? date, int micro = 10000000}) =>
    PriceRow(
      isin: syntheticExchangeIsin(i),
      date: date ?? tradeDay,
      price: UnitPrice(micro),
    );

/// A hand-built file of [count] rows; counters default to all lines parsed.
PriceFile fileOf(
  PriceFileKind kind,
  int count, {
  PriceRow Function(int i)? row,
  int? dataLines,
  int? parsedLines,
}) {
  final build = row ?? (kind == PriceFileKind.exchange ? exchangeRow : amfiRow);
  return PriceFile(
    source: kind == PriceFileKind.exchange ? PriceSource.nse : PriceSource.amfi,
    kind: kind,
    rows: [for (var i = 1; i <= count; i++) build(i)],
    dataLines: dataLines ?? count,
    parsedLines: parsedLines ?? count,
    naLines: 0,
    ambiguousLines: 0,
  );
}

PriceFileProblem? validate(PriceFile file, {LocalDate? from, LocalDate? to}) =>
    validatePriceFile(file, today: today, from: from, to: to);

void main() {
  group('PriceRow and PriceFile', () {
    test('PriceRow has value equality over all five fields', () {
      final a = amfiRow(1);
      expect(a, amfiRow(1));
      expect(a.hashCode, amfiRow(1).hashCode);
      expect(a == amfiRow(2), isFalse);
      expect(a == amfiRow(1, micro: 10000001), isFalse);
      expect(a == amfiRow(1, date: today), isFalse);
      final withReinvest = PriceRow(
        amfiCode: a.amfiCode,
        isin: a.isin,
        isinReinvest: syntheticAmfiIsin(9),
        date: a.date,
        price: a.price,
      );
      expect(a == withReinvest, isFalse);
    });

    test('rows are an unmodifiable copy', () {
      final rows = [amfiRow(1)];
      final file = PriceFile(
        source: PriceSource.amfi,
        kind: PriceFileKind.amfiLatest,
        rows: rows,
        dataLines: 1,
        parsedLines: 1,
        naLines: 0,
        ambiguousLines: 0,
      );
      rows.add(amfiRow(2));
      expect(file.rows, hasLength(1));
      expect(() => file.rows.add(amfiRow(3)), throwsUnsupportedError);
    });

    test('fileDate is the greatest row date, null when empty', () {
      expect(fileOf(PriceFileKind.amfiHistory, 0).fileDate, isNull);
      final file = fileOf(
        PriceFileKind.amfiHistory,
        3,
        row: (i) => amfiRow(i, date: LocalDate(2026, 11, [20, 24, 22][i - 1])),
      );
      expect(file.fileDate, LocalDate(2026, 11, 24));
    });

    test('retainWhere filters rows and keeps every counter', () {
      final file = PriceFile(
        source: PriceSource.bse,
        kind: PriceFileKind.exchange,
        rows: [exchangeRow(1), exchangeRow(2), exchangeRow(3)],
        dataLines: 7,
        parsedLines: 6,
        naLines: 1,
        ambiguousLines: 2,
      );
      final kept = file.retainWhere((r) => r.isin != syntheticExchangeIsin(2));
      expect(kept.rows, [exchangeRow(1), exchangeRow(3)]);
      expect(kept.source, PriceSource.bse);
      expect(kept.kind, PriceFileKind.exchange);
      expect(kept.dataLines, 7);
      expect(kept.parsedLines, 6);
      expect(kept.naLines, 1);
      expect(kept.ambiguousLines, 2);
    });
  });

  group('isinIndex', () {
    test('finds a row by its growth and by its reinvest ISIN', () {
      final row = PriceRow(
        amfiCode: '100001',
        isin: syntheticAmfiIsin(1),
        isinReinvest: syntheticAmfiIsin(2),
        date: tradeDay,
        price: const UnitPrice(10000000),
      );
      final index = fileOf(
        PriceFileKind.amfiLatest,
        1,
        row: (_) => row,
      ).isinIndex();
      expect(index[syntheticAmfiIsin(1)], row);
      expect(index[syntheticAmfiIsin(2)], row);
      expect(index, hasLength(2));
    });

    test('omits an ISIN shared by two codes', () {
      final file = fileOf(
        PriceFileKind.amfiLatest,
        3,
        row: (i) => PriceRow(
          amfiCode: '${100000 + i}',
          isin: i == 3 ? syntheticAmfiIsin(3) : syntheticAmfiIsin(7),
          date: tradeDay,
          price: const UnitPrice(10000000),
        ),
      );
      final index = file.isinIndex();
      expect(index.containsKey(syntheticAmfiIsin(7)), isFalse);
      expect(index[syntheticAmfiIsin(3)]!.amfiCode, '100003');
    });

    test('omits an ISIN in one row growth and another row reinvest', () {
      final file = fileOf(
        PriceFileKind.amfiLatest,
        2,
        row: (i) => PriceRow(
          amfiCode: '${100000 + i}',
          isin: i == 1 ? syntheticAmfiIsin(5) : syntheticAmfiIsin(6),
          isinReinvest: i == 2 ? syntheticAmfiIsin(5) : null,
          date: tradeDay,
          price: const UnitPrice(10000000),
        ),
      );
      final index = file.isinIndex();
      expect(index.keys, [syntheticAmfiIsin(6)]);
    });

    test('exchange rows are indexed by ISIN', () {
      final index = fileOf(PriceFileKind.exchange, 2).isinIndex();
      expect(index[syntheticExchangeIsin(2)], exchangeRow(2));
    });
  });

  group('validatePriceFile', () {
    test('minimum rows per kind are exact', () {
      expect(
        validate(fileOf(PriceFileKind.amfiLatest, 4999)),
        PriceFileProblem.tooFewRows,
      );
      expect(validate(fileOf(PriceFileKind.amfiLatest, 5000)), isNull);
      expect(
        validate(fileOf(PriceFileKind.amfiHistory, 4999)),
        PriceFileProblem.tooFewRows,
      );
      expect(validate(fileOf(PriceFileKind.amfiHistory, 5000)), isNull);
      expect(
        validate(fileOf(PriceFileKind.exchange, 999)),
        PriceFileProblem.tooFewRows,
      );
      expect(validate(fileOf(PriceFileKind.exchange, 1000)), isNull);
    });

    test('minimum constants match D-057 d', () {
      expect(minAmfiLatestRows, 5000);
      expect(minAmfiHistoryRows, 5000);
      expect(minExchangeRows, 1000);
      expect(minParsedPercent, 95);
    });

    test('95 of 100 data lines parsed passes, 94 of 100 fails', () {
      expect(
        validate(
          fileOf(
            PriceFileKind.amfiLatest,
            5000,
            dataLines: 100,
            parsedLines: 95,
          ),
        ),
        isNull,
      );
      expect(
        validate(
          fileOf(
            PriceFileKind.amfiLatest,
            5000,
            dataLines: 100,
            parsedLines: 94,
          ),
        ),
        PriceFileProblem.lowParseRate,
      );
    });

    test('a zero price is rejected', () {
      final file = fileOf(
        PriceFileKind.exchange,
        1000,
        row: (i) => exchangeRow(i, micro: i == 500 ? 0 : 10000000),
      );
      expect(validate(file), PriceFileProblem.nonPositivePrice);
    });

    test('a row dated today passes, tomorrow is futureDate', () {
      expect(
        validate(
          fileOf(
            PriceFileKind.exchange,
            1000,
            row: (i) => exchangeRow(i, date: today),
          ),
        ),
        isNull,
      );
      final tomorrow = today.addDays(1);
      expect(
        validate(
          fileOf(
            PriceFileKind.exchange,
            1000,
            row: (i) => exchangeRow(i, date: tomorrow),
          ),
        ),
        PriceFileProblem.futureDate,
      );
    });

    test('from and to are inclusive; one day outside is rejected', () {
      final from = LocalDate(2026, 11, 19);
      final to = LocalDate(2026, 11, 25);
      PriceFile spanning(LocalDate first, LocalDate last) => fileOf(
        PriceFileKind.amfiHistory,
        5000,
        row: (i) => amfiRow(i, date: i.isEven ? first : last),
      );
      expect(validate(spanning(from, to), from: from, to: to), isNull);
      expect(
        validate(spanning(from.addDays(-1), to), from: from, to: to),
        PriceFileProblem.beforeRange,
      );
      expect(
        validate(spanning(from, to), from: from, to: to.addDays(-1)),
        PriceFileProblem.afterRange,
      );
    });

    test('exchange rows on two dates are mixedDates', () {
      final file = fileOf(
        PriceFileKind.exchange,
        1000,
        row: (i) =>
            exchangeRow(i, date: i == 1000 ? tradeDay.addDays(-1) : null),
      );
      expect(validate(file), PriceFileProblem.mixedDates);
    });

    test('AMFI rows on several dates are not mixedDates', () {
      final file = fileOf(
        PriceFileKind.amfiHistory,
        5000,
        row: (i) => amfiRow(i, date: tradeDay.addDays(-(i % 3))),
      );
      expect(validate(file), isNull);
    });

    test('checks run in order: too few rows wins over a future date', () {
      final file = fileOf(
        PriceFileKind.exchange,
        10,
        row: (i) => exchangeRow(i, date: today.addDays(5)),
      );
      expect(validate(file), PriceFileProblem.tooFewRows);
      final lowAndZero = fileOf(
        PriceFileKind.exchange,
        1000,
        row: (i) => exchangeRow(i, micro: 0),
        dataLines: 100,
        parsedLines: 1,
      );
      expect(validate(lowAndZero), PriceFileProblem.lowParseRate);
    });
  });

  group('latestRowPerScheme', () {
    PriceFile history(
      LocalDate from,
      LocalDate to, {
      int schemes = 3,
      Set<LocalDate> skip = const {},
      List<String> extra = const [],
    }) => parseAmfiHistory(
      priceBytes(
        syntheticAmfiHistoryText(
          from: from,
          to: to,
          schemes: schemes,
          skipDates: skip,
          extraLines: extra,
        ),
      ),
    );

    test('a 7-day range picks each scheme greatest date in first order', () {
      final file = history(LocalDate(2026, 11, 19), tradeDay);
      expect(file.rows, hasLength(21));
      final latest = latestRowPerScheme(file);
      expect(latest.rows.map((r) => r.amfiCode), [
        '100001',
        '100002',
        '100003',
      ]);
      expect(latest.rows.every((r) => r.date == tradeDay), isTrue);
      // Each kept row is the one the file has for that code on that date.
      for (final row in latest.rows) {
        expect(file.rows.where((r) => r == row), hasLength(1));
      }
    });

    test('a scheme missing on the last 2 days keeps its older row', () {
      final from = LocalDate(2026, 11, 19);
      final older = LocalDate(2026, 11, 23);
      final file = history(from, tradeDay, schemes: 2);
      final withoutLast = file.retainWhere(
        (r) => r.amfiCode != '100002' || !r.date.isAfter(older),
      );
      final latest = latestRowPerScheme(withoutLast);
      expect(latest.rows.map((r) => (r.amfiCode, r.date)), [
        ('100001', tradeDay),
        ('100002', older),
      ]);
    });

    test('works across a leap day and a year end', () {
      final leap = latestRowPerScheme(
        history(LocalDate(2028, 2, 24), LocalDate(2028, 3, 1)),
      );
      expect(leap.rows.every((r) => r.date == LocalDate(2028, 3, 1)), isTrue);
      final leapFile = history(LocalDate(2028, 2, 24), LocalDate(2028, 3, 1));
      expect(
        leapFile.rows.any((r) => r.date == LocalDate(2028, 2, 29)),
        isTrue,
      );

      final yearEnd = latestRowPerScheme(
        history(LocalDate(2026, 12, 28), LocalDate(2027, 1, 3)),
      );
      expect(yearEnd.rows, hasLength(3));
      expect(
        yearEnd.rows.every((r) => r.date == LocalDate(2027, 1, 3)),
        isTrue,
      );
    });

    test('keeps the counters unchanged', () {
      final file = history(
        LocalDate(2026, 11, 19),
        tradeDay,
        extra: ['999;Broken;Direct Plan;GROWTH;;;abc;25-Nov-2026'],
      );
      final latest = latestRowPerScheme(file);
      expect(latest.kind, PriceFileKind.amfiHistory);
      expect(latest.source, PriceSource.amfi);
      expect(latest.dataLines, file.dataLines);
      expect(latest.dataLines, 22);
      expect(latest.parsedLines, 21);
      expect(latest.naLines, file.naLines);
      expect(latest.ambiguousLines, file.ambiguousLines);
    });

    test('rejects a file that is not AMFI history', () {
      for (final kind in [PriceFileKind.amfiLatest, PriceFileKind.exchange]) {
        expect(
          () => latestRowPerScheme(fileOf(kind, 1)),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Not an AMFI history file.',
            ),
          ),
        );
      }
    });
  });

  test('PriceFileException names its code only', () {
    expect(
      const PriceFileException(PriceFileProblem.htmlBody).toString(),
      'PriceFileException(htmlBody)',
    );
  });
}
