import 'package:expense_manager/core/dates/local_date.dart';
import 'package:expense_manager/core/money/money.dart';
import 'package:expense_manager/core/money/quantity.dart';
import 'package:expense_manager/features/investments/domain/investment_codes.dart';
import 'package:expense_manager/features/investments/domain/models.dart';
import 'package:expense_manager/features/investments/domain/price_file.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_plan.dart';
import 'package:expense_manager/features/investments/domain/price_refresh_records.dart';
import 'package:flutter_test/flutter_test.dart';

// Synthetic ISINs (shape-valid, not real securities).
const _isinA = 'INF000A01012';
const _isinB = 'INF000A01020';
const _isinC = 'INF000A01038';
const _isinS = 'INE000A01014';
const _isinT = 'INE000A01022';

LocalDate day(int y, int m, int d) => LocalDate(y, m, d);

Instrument inst(
  String id,
  ValuationMethod method, {
  String? isin,
  String? amfiCode,
  bool archived = false,
}) => Instrument(
  id: id,
  categoryId: 'c1',
  name: 'Synthetic $id',
  isin: isin,
  amfiCode: amfiCode,
  valuationMethod: method,
  archived: archived,
);

Instrument fund(String id, {bool archived = false}) =>
    inst(id, ValuationMethod.nav, isin: _isinA, archived: archived);

var _txnSeq = 0;

InvestmentTxn _txn(String holdingId, LocalDate date, InvestmentTxnType type) =>
    InvestmentTxn(
      id: 't${_txnSeq++}',
      holdingId: holdingId,
      date: date,
      type: type,
      units: const Units(10000000),
      amount: const Money(100000),
      source: TxnSource.manual,
    );

/// A holding of [instrumentId] opened on [buy] with 10 units bought that day,
/// all sold on [sell] when given.
HoldingRecords held(
  String instrumentId,
  LocalDate buy, {
  LocalDate? sell,
  LocalDate? openedOn,
  LocalDate? closedOn,
  String? holdingId,
}) {
  final id = holdingId ?? 'h-$instrumentId-${_txnSeq++}';
  return (
    holding: Holding(
      id: id,
      instrumentId: instrumentId,
      accountRef: '',
      openedOn: openedOn ?? buy,
      closedOn: closedOn,
    ),
    txns: [
      _txn(id, buy, InvestmentTxnType.buy),
      if (sell != null) _txn(id, sell, InvestmentTxnType.sell),
    ],
  );
}

List<String> neededIds(
  List<Instrument> instruments,
  List<HoldingRecords> holdings,
  LocalDate date, {
  String feedId = amfiFeedId,
}) => neededOn(
  feedId: feedId,
  instruments: instruments,
  holdings: holdings,
  date: date,
).map((i) => i.id).toList();

PriceFile priceFile(PriceSource source, List<PriceRow> rows) => PriceFile(
  source: source,
  kind: source == PriceSource.amfi
      ? PriceFileKind.amfiLatest
      : PriceFileKind.exchange,
  rows: rows,
  dataLines: rows.length,
  parsedLines: rows.length,
  naLines: 0,
  ambiguousLines: 0,
);

PriceRow row({
  String? code,
  String? isin,
  String? reinvest,
  int micro = 10000000,
}) => PriceRow(
  amfiCode: code,
  isin: isin,
  isinReinvest: reinvest,
  date: day(2026, 12, 1),
  price: UnitPrice(micro),
);

void main() {
  group('feedIdFor', () {
    test('nav with ISIN → amfi', () {
      expect(feedIdFor(inst('i', ValuationMethod.nav, isin: _isinA)), 'amfi');
    });
    test('nav with code only → amfi', () {
      expect(
        feedIdFor(inst('i', ValuationMethod.nav, amfiCode: '100001')),
        'amfi',
      );
    });
    test('nav with neither → null', () {
      expect(feedIdFor(inst('i', ValuationMethod.nav)), isNull);
    });
    test('price with ISIN → exchange', () {
      expect(
        feedIdFor(inst('i', ValuationMethod.price, isin: _isinS)),
        'exchange',
      );
    });
    test('price without ISIN → null', () {
      expect(feedIdFor(inst('i', ValuationMethod.price)), isNull);
    });
    test('manual, fd_accrual and principal → null (even with an ISIN)', () {
      for (final method in [
        ValuationMethod.manual,
        ValuationMethod.fdAccrual,
        ValuationMethod.principal,
      ]) {
        expect(feedIdFor(inst('i', method)), isNull, reason: method.wire);
        expect(feedIdFor(inst('i', method, isin: _isinA)), isNull);
      }
    });
    test('feed ids are the TASK-080 strings', () {
      expect([amfiFeedId, exchangeFeedId], ['amfi', 'exchange']);
    });
  });

  group('holdsUnitsOn / neededOn', () {
    final a = fund('a');
    final on = day(2028, 3, 10);

    test('buy then full sell before the date → not needed', () {
      final h = held('a', day(2028, 1, 15), sell: day(2028, 2, 10));
      expect(holdsUnitsOn(h, on), isFalse);
      expect(neededIds([a], [h], on), isEmpty);
    });
    test('sell on the date itself → not needed (end of day)', () {
      final h = held('a', day(2028, 1, 15), sell: on);
      expect(holdsUnitsOn(h, on), isFalse);
      expect(holdsUnitsOn(h, on.addDays(-1)), isTrue);
      expect(neededIds([a], [h], on), isEmpty);
    });
    test('bought on the date → needed', () {
      final h = held('a', on);
      expect(holdsUnitsOn(h, on), isTrue);
      expect(holdsUnitsOn(h, on.addDays(-1)), isFalse);
      expect(neededIds([a], [h], on), ['a']);
    });
    test('closedOn == date → not needed (rule 1), even with units', () {
      final h = held('a', day(2028, 1, 15), closedOn: on);
      expect(holdsUnitsOn(h, on), isFalse);
      expect(holdsUnitsOn(h, on.addDays(-1)), isTrue);
      expect(neededIds([a], [h], on), isEmpty);
    });
    test('openedOn after the date → not needed', () {
      final h = held('a', day(2028, 1, 15), openedOn: on.addDays(1));
      expect(holdsUnitsOn(h, on), isFalse);
      expect(neededIds([a], [h], on), isEmpty);
    });
    test('two holdings of one instrument, one empty → needed once', () {
      final empty = held('a', day(2028, 1, 15), sell: day(2028, 2, 1));
      final full = held('a', day(2028, 1, 20));
      expect(neededIds([a], [empty, full], on), ['a']);
    });
    test('archived instrument with units → needed', () {
      final archived = fund('a', archived: true);
      expect(neededIds([archived], [held('a', day(2028, 1, 15))], on), ['a']);
    });
    test('result sorted by id; other feeds and unpriced methods left out', () {
      final instruments = [
        fund('c'),
        fund('a'),
        inst('b', ValuationMethod.price, isin: _isinS),
        inst('d', ValuationMethod.manual),
      ];
      final holdings = [
        for (final id in ['c', 'a', 'b', 'd']) held(id, day(2028, 1, 15)),
      ];
      expect(neededIds(instruments, holdings, on), ['a', 'c']);
      expect(neededIds(instruments, holdings, on, feedId: exchangeFeedId), [
        'b',
      ]);
    });
    test('an instrument without holdings is not needed', () {
      expect(neededIds([fund('a')], const [], on), isEmpty);
    });
  });

  group('heldMonthEnds', () {
    List<HeldMonthEnd> run(
      List<Instrument> instruments,
      List<HoldingRecords> holdings,
      LocalDate today,
    ) => heldMonthEnds(
      feedId: amfiFeedId,
      instruments: instruments,
      holdings: holdings,
      today: today,
    );

    List<LocalDate> ends(List<HeldMonthEnd> list) =>
        list.map((m) => m.monthEnd).toList();

    final jan15toApr10 = held('a', day(2028, 1, 15), sell: day(2028, 4, 10));

    test(
      'bought 15 Jan 2028, sold 10 Apr 2028, today 15 Jun → 3 (leap Feb)',
      () {
        final result = run([fund('a')], [jan15toApr10], day(2028, 6, 15));
        expect(ends(result), [
          day(2028, 3, 31),
          day(2028, 2, 29),
          day(2028, 1, 31),
        ]);
        expect(result.every((m) => m.instrumentIds.single == 'a'), isTrue);
      },
    );
    test('a month-end equal to today is not included', () {
      final result = run([fund('a')], [jan15toApr10], day(2028, 3, 31));
      expect(ends(result), [day(2028, 2, 29), day(2028, 1, 31)]);
    });
    test('non-leap February → 28th', () {
      final h = held('a', day(2027, 2, 3), sell: day(2027, 3, 20));
      expect(ends(run([fund('a')], [h], day(2027, 5, 1))), [day(2027, 2, 28)]);
    });
    test('Dec → Jan year boundary', () {
      final h = held('a', day(2027, 12, 10));
      expect(ends(run([fund('a')], [h], day(2028, 2, 5))), [
        day(2028, 1, 31),
        day(2027, 12, 31),
      ]);
    });
    test('no holdings → empty', () {
      expect(run([fund('a')], const [], day(2028, 6, 15)), isEmpty);
    });
    test('a holding of another feed does not count', () {
      final stock = inst('s', ValuationMethod.price, isin: _isinS);
      final h = held('s', day(2028, 1, 15));
      expect(run([stock], [h], day(2028, 6, 15)), isEmpty);
    });
    test(
      'two instruments with different spans → ids per month-end, sorted',
      () {
        final result = run(
          [fund('b'), fund('a')],
          [
            held('b', day(2028, 2, 15), sell: day(2028, 3, 5)),
            held('a', day(2028, 1, 10)),
          ],
          day(2028, 4, 10),
        );
        expect(ends(result), [
          day(2028, 3, 31),
          day(2028, 2, 29),
          day(2028, 1, 31),
        ]);
        expect(result.map((m) => m.instrumentIds).toList(), [
          ['a'],
          ['a', 'b'],
          ['a'],
        ]);
      },
    );
    test('30 Apr is a month-end', () {
      final h = held('a', day(2028, 4, 2), sell: day(2028, 5, 3));
      expect(ends(run([fund('a')], [h], day(2028, 7, 1))), [day(2028, 4, 30)]);
    });
  });

  group('backfillTargets', () {
    final m = day(2028, 3, 31);

    List<BackfillTarget> targets(
      List<HeldMonthEnd> held, {
      Map<String, List<LocalDate>> stored = const {},
      Map<LocalDate, Set<String>> misses = const {},
      int limit = maxBackfillDatesPerRun,
    }) => backfillTargets(
      held: held,
      storedDates: stored,
      misses: misses,
      limit: limit,
    );

    test('a price on M−6 counts; M−7 and M+1 do not', () {
      final held = [
        (monthEnd: m, instrumentIds: ['a', 'b', 'c', 'd']),
      ];
      final result = targets(
        held,
        stored: {
          'a': [day(2028, 3, 25)], // M − 6
          'b': [day(2028, 3, 24)], // M − 7
          'c': [day(2028, 4, 1)], // M + 1
          'd': [m],
        },
      );
      expect(result.single.monthEnd, m);
      expect(result.single.instrumentIds, ['b', 'c']);
    });
    test('an instrument missing from storedDates has no prices', () {
      final result = targets([
        (monthEnd: m, instrumentIds: ['a']),
      ]);
      expect(result.single.instrumentIds, ['a']);
    });
    test('misses[M] skips only the listed ids at that month-end', () {
      final feb = day(2028, 2, 29);
      final result = targets(
        [
          (monthEnd: m, instrumentIds: ['a', 'b']),
          (monthEnd: feb, instrumentIds: ['a', 'b']),
        ],
        misses: {
          m: {'a'},
        },
      );
      expect(result.map((t) => t.monthEnd).toList(), [m, feb]);
      expect(result.map((t) => t.instrumentIds).toList(), [
        ['b'],
        ['a', 'b'],
      ]);
    });
    test(
      'a month-end fully priced or missed is skipped for the next older',
      () {
        final feb = day(2028, 2, 29);
        final jan = day(2028, 1, 31);
        final result = targets(
          [
            (monthEnd: m, instrumentIds: ['a', 'b']),
            (monthEnd: feb, instrumentIds: ['a']),
            (monthEnd: jan, instrumentIds: ['a']),
          ],
          stored: {
            'a': [day(2028, 3, 28), day(2028, 1, 30)],
          },
          misses: {
            m: {'b'},
          },
          limit: 1,
        );
        expect(result.single.monthEnd, feb);
        expect(result.single.instrumentIds, ['a']);
      },
    );
    test('limit 3 of 5 → the 3 newest; default limit is 3', () {
      final held = [
        for (var month = 1; month <= 5; month++)
          (monthEnd: YearMonth(2028, month).lastDay, instrumentIds: ['a']),
      ];
      final expected = [day(2028, 5, 31), day(2028, 4, 30), day(2028, 3, 31)];
      expect(targets(held).map((t) => t.monthEnd).toList(), expected);
      expect(
        backfillTargets(
          held: held.reversed.toList(),
          storedDates: const {},
          misses: const {},
        ).map((t) => t.monthEnd).toList(),
        expected,
      );
    });
    test('limit 0 → empty', () {
      expect(
        targets([
          (monthEnd: m, instrumentIds: ['a']),
        ], limit: 0),
        isEmpty,
      );
    });
    test('ids come out sorted', () {
      final result = targets([
        (monthEnd: m, instrumentIds: ['c', 'a', 'b']),
      ]);
      expect(result.single.instrumentIds, ['a', 'b', 'c']);
    });
  });

  group('latestBusinessDay', () {
    test('weekdays unchanged; Sat and Sun → the Friday before', () {
      final friday = day(2026, 12, 4);
      expect(friday.weekday, DateTime.friday);
      for (var i = 0; i < 5; i++) {
        final weekday = day(2026, 11, 30).addDays(i);
        expect(latestBusinessDay(weekday), weekday);
      }
      expect(latestBusinessDay(day(2026, 12, 5)), friday);
      expect(latestBusinessDay(day(2026, 12, 6)), friday);
    });
  });

  group('shouldSkipLatest', () {
    final at = DateTime.utc(2026, 12, 2, 4);
    final wednesday = day(2026, 12, 2);
    final tuesday = day(2026, 12, 1);

    FeedSuccess ok({LocalDate? fileDate, List<String> ids = const ['a']}) =>
        FeedSuccess(
          atUtc: at,
          fileDate: fileDate ?? tuesday,
          rowsWritten: 1,
          instrumentIds: ids,
        );

    bool skip(
      FeedSuccess? lastOk,
      DateTime now, {
      LocalDate? today,
      Set<String> needed = const {'a'},
    }) => shouldSkipLatest(
      lastOk: lastOk,
      nowUtc: now,
      today: today ?? wednesday,
      neededNowIds: needed,
    );

    test('no lastOk → false', () {
      expect(skip(null, at), isFalse);
    });
    test('11 h 59 m after → true', () {
      expect(
        skip(ok(), at.add(const Duration(hours: 11, minutes: 59))),
        isTrue,
      );
    });
    test('exactly 12 h after → false', () {
      expect(skip(ok(), at.add(const Duration(hours: 12))), isFalse);
    });
    test('same instant → true', () {
      expect(skip(ok(), at), isTrue);
    });
    test('atUtc in the future → only the file date can skip', () {
      final before = at.subtract(const Duration(hours: 1));
      expect(skip(ok(), before), isFalse);
      expect(skip(ok(fileDate: wednesday), before), isTrue);
    });
    test('fileDate = latest business day → true even after 3 days', () {
      final later = at.add(const Duration(days: 3));
      expect(skip(ok(fileDate: wednesday), later), isTrue);
      expect(skip(ok(), later), isFalse);
    });
    test('Saturday and Sunday today → Friday is the latest business day', () {
      final friday = day(2026, 12, 4);
      final later = at.add(const Duration(days: 4));
      for (final weekend in [day(2026, 12, 5), day(2026, 12, 6)]) {
        expect(skip(ok(fileDate: friday), later, today: weekend), isTrue);
        expect(
          skip(ok(fileDate: day(2026, 12, 3)), later, today: weekend),
          isFalse,
        );
      }
    });
    test('a needed id not in lastOk → false, inside the window too', () {
      final soon = at.add(const Duration(hours: 1));
      expect(skip(ok(fileDate: wednesday), soon, needed: {'a', 'b'}), isFalse);
      expect(skip(ok(ids: ['a', 'b']), soon, needed: {'b'}), isTrue);
      expect(skip(ok(), soon, needed: const {}), isTrue);
    });
  });

  group('matchRows', () {
    MatchResult match(
      String feedId,
      List<Instrument> wanted,
      List<PriceFile> files,
    ) => matchRows(feedId: feedId, wanted: wanted, files: files);

    test('exchange matches by ISIN', () {
      final stock = inst('s', ValuationMethod.price, isin: _isinS);
      final r = row(isin: _isinS, micro: 55000000);
      final result = match(
        exchangeFeedId,
        [stock],
        [
          priceFile(PriceSource.nse, [r]),
        ],
      );
      expect(result.matches.single.instrumentId, 's');
      expect(result.matches.single.row, r);
      expect(result.matches.single.source, PriceSource.nse);
      expect(result.missingIds, isEmpty);
      expect(result.codeFills, isEmpty);
    });
    test('AMFI matches by growth ISIN and by reinvest ISIN', () {
      final growth = inst('g', ValuationMethod.nav, isin: _isinA);
      final reinvest = inst('r', ValuationMethod.nav, isin: _isinC);
      final r1 = row(code: '100001', isin: _isinA, reinvest: _isinB);
      final r2 = row(code: '100002', isin: _isinT, reinvest: _isinC);
      final result = match(
        amfiFeedId,
        [growth, reinvest],
        [
          priceFile(PriceSource.amfi, [r1, r2]),
        ],
      );
      expect(result.matches.map((m) => (m.instrumentId, m.row)).toList(), [
        ('g', r1),
        ('r', r2),
      ]);
      expect(result.matches.every((m) => m.source == PriceSource.amfi), isTrue);
    });
    test('code fill only when the stored code is null', () {
      final noCode = inst('n', ValuationMethod.nav, isin: _isinA);
      final sameCode = inst(
        's',
        ValuationMethod.nav,
        isin: _isinB,
        amfiCode: '100002',
      );
      final result = match(
        amfiFeedId,
        [noCode, sameCode],
        [
          priceFile(PriceSource.amfi, [
            row(code: '100001', isin: _isinA),
            row(code: '100002', isin: _isinB),
          ]),
        ],
      );
      expect(result.matches.map((m) => m.instrumentId).toList(), ['n', 's']);
      expect(result.codeFills, [(instrumentId: 'n', amfiCode: '100001')]);
      expect(result.conflictIds, isEmpty);
    });
    test(
      'conflict when codes differ: no match, no fill, later files ignored',
      () {
        final i = inst(
          'i',
          ValuationMethod.nav,
          isin: _isinA,
          amfiCode: '100001',
        );
        final result = match(
          amfiFeedId,
          [i],
          [
            priceFile(PriceSource.amfi, [row(code: '100009', isin: _isinA)]),
            priceFile(PriceSource.amfi, [row(code: '100001', isin: _isinA)]),
          ],
        );
        expect(result.conflictIds, ['i']);
        expect(result.matches, isEmpty);
        expect(result.codeFills, isEmpty);
        expect(result.missingIds, isEmpty);
      },
    );
    test('code-only instrument matched by code; a shared code → missing', () {
      final once = inst('o', ValuationMethod.nav, amfiCode: '100001');
      final twice = inst('t', ValuationMethod.nav, amfiCode: '100002');
      final r = row(code: '100001', isin: _isinA);
      final result = match(
        amfiFeedId,
        [once, twice],
        [
          priceFile(PriceSource.amfi, [
            r,
            row(code: '100002', isin: _isinB),
            row(code: '100002', isin: _isinC),
          ]),
        ],
      );
      expect(result.matches.single.instrumentId, 'o');
      expect(result.matches.single.row, r);
      expect(result.missingIds, ['t']);
      expect(result.codeFills, isEmpty);
    });
    test('an instrument with an ISIN is never matched by its code', () {
      final i = inst(
        'i',
        ValuationMethod.nav,
        isin: _isinA,
        amfiCode: '100001',
      );
      final result = match(
        amfiFeedId,
        [i],
        [
          priceFile(PriceSource.amfi, [row(code: '100001', isin: _isinB)]),
        ],
      );
      expect(result.matches, isEmpty);
      expect(result.missingIds, ['i']);
      expect(result.conflictIds, isEmpty);
    });
    test('two files (NSE then BSE): first file wins, second for the rest', () {
      final s = inst('s', ValuationMethod.price, isin: _isinS);
      final t = inst('t', ValuationMethod.price, isin: _isinT);
      final nseRow = row(isin: _isinS, micro: 1000000);
      final bseS = row(isin: _isinS, micro: 2000000);
      final bseT = row(isin: _isinT, micro: 3000000);
      final result = match(
        exchangeFeedId,
        [s, t],
        [
          priceFile(PriceSource.nse, [nseRow]),
          priceFile(PriceSource.bse, [bseS, bseT]),
        ],
      );
      expect(
        result.matches.map((m) => (m.instrumentId, m.row, m.source)).toList(),
        [('s', nseRow, PriceSource.nse), ('t', bseT, PriceSource.bse)],
      );
    });
    test('a later file is used when the ISIN is not in the first', () {
      final i = inst('i', ValuationMethod.nav, isin: _isinA);
      final r = row(code: '100001', isin: _isinA);
      final result = match(
        amfiFeedId,
        [i],
        [
          priceFile(PriceSource.amfi, [row(code: '100002', isin: _isinB)]),
          priceFile(PriceSource.amfi, [r]),
        ],
      );
      expect(result.matches.single.row, r);
    });
    test('wrong feed → ArgumentError', () {
      final navFund = inst('f', ValuationMethod.nav, isin: _isinA);
      final manual = inst('m', ValuationMethod.manual);
      final files = [priceFile(PriceSource.nse, const [])];
      for (final wrong in [navFund, manual]) {
        expect(
          () => match(exchangeFeedId, [wrong], files),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'Instrument is not priced by this feed.',
            ),
          ),
        );
      }
      expect(
        () => match(amfiFeedId, [
          inst('s', ValuationMethod.price, isin: _isinS),
        ], files),
        throwsArgumentError,
      );
    });
    test('matches and missingIds follow wanted order', () {
      final ids = ['d', 'b', 'e', 'a', 'c'];
      final isins = {
        'd': _isinA,
        'b': _isinB,
        'e': _isinC,
        'a': _isinS,
        'c': _isinT,
      };
      final wanted = [
        for (final id in ids) inst(id, ValuationMethod.price, isin: isins[id]),
      ];
      final result = match(exchangeFeedId, wanted, [
        priceFile(PriceSource.nse, [
          row(isin: _isinT),
          row(isin: _isinA),
          row(isin: _isinC),
        ]),
      ]);
      expect(result.matches.map((m) => m.instrumentId).toList(), [
        'd',
        'e',
        'c',
      ]);
      expect(result.missingIds, ['b', 'a']);
    });
    test('no files → every wanted instrument is missing', () {
      final result = match(amfiFeedId, [fund('a')], const []);
      expect(result.missingIds, ['a']);
    });
  });

  group('isFlaggedMove', () {
    const hundred = UnitPrice(100000000);
    test('exactly 20% up or down is not flagged', () {
      expect(isFlaggedMove(hundred, const UnitPrice(120000000)), isFalse);
      expect(isFlaggedMove(hundred, const UnitPrice(80000000)), isFalse);
    });
    test('just above 20% is flagged', () {
      expect(isFlaggedMove(hundred, const UnitPrice(120000001)), isTrue);
      expect(isFlaggedMove(hundred, const UnitPrice(79999999)), isTrue);
    });
    test('no move is not flagged', () {
      expect(isFlaggedMove(hundred, hundred), isFalse);
    });
    test('very large prices (near 9e15 micro) do not overflow', () {
      const big = UnitPrice(9000000000000000);
      expect(isFlaggedMove(big, const UnitPrice(10800000000000000)), isFalse);
      expect(isFlaggedMove(big, const UnitPrice(10800000000000001)), isTrue);
      expect(isFlaggedMove(big, const UnitPrice(7200000000000000)), isFalse);
      expect(isFlaggedMove(big, const UnitPrice(7199999999999999)), isTrue);
    });
    test('previous 0 or negative → ArgumentError', () {
      expect(
        () => isFlaggedMove(const UnitPrice(0), hundred),
        throwsArgumentError,
      );
      expect(
        () => isFlaggedMove(const UnitPrice(-1), hundred),
        throwsArgumentError,
      );
    });
  });

  test('tuning constants', () {
    expect(priceSkipWindow, const Duration(hours: 12));
    expect(maxBackfillDatesPerRun, 3);
    expect(monthEndPriceWindowDays, 7);
  });
}
