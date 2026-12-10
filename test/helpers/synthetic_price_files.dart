import 'dart:convert';
import 'dart:typed_data';

import 'package:expense_manager/core/dates/local_date.dart';

/// Synthetic public price files shaped like the probe report
/// (`docs/design/phase-E-price-probe.md`). Invented names and codes only.
///
/// Header lines are literal copies from the probe report, deliberately not
/// built from the parser constants, so a wrong constant is caught.
const String _amfiLatestHeaderLine =
    'Scheme Code;ISIN Div Payout/ ISIN Growth;ISIN Div Reinvestment;Scheme Name;Plan;Option;Net Asset Value;Date';

const String _amfiHistoryHeaderLine =
    'Scheme Code;NAV Name;Plan;Option;ISIN Div Payout/ISIN Growth;ISIN Div Reinvestment;Net Asset Value;Date';

const String _udiffHeaderLine =
    'TradDt,BizDt,Sgmt,Src,FinInstrmTp,FinInstrmId,ISIN,TckrSymb,SctySrs,XpryDt,FininstrmActlXpryDt,StrkPric,OptnTp,FinInstrmNm,OpnPric,HghPric,LwPric,ClsPric,LastPric,PrvsClsgPric,UndrlygPric,SttlmPric,OpnIntrst,ChngInOpnIntrst,TtlTradgVol,TtlTrfVal,TtlNbOfTxsExctd,SsnId,NewBrdLotQty,Rmks,Rsvd1,Rsvd2,Rsvd3,Rsvd4';

/// The NAVAll.txt filler before each block of 250 rows (curly ’ included).
const List<String> _amfiLatestFiller = [
  ' ',
  'Open Ended Schemes(Example’s Fund - Example Fund)',
  ' ',
  'Example Mutual Fund',
  ' ',
];

const List<String> _amfiHistoryHeadings = [
  '',
  'Open Ended Schemes ( Equity Scheme - Example Fund )',
  '',
  '',
  'Example Mutual Fund',
  '',
];

const List<String> _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Synthetic ISIN: 'INF' + index padded to 8 digits + '9'.
String syntheticAmfiIsin(int index) =>
    'INF${index.toString().padLeft(8, '0')}9';

/// Synthetic ISIN: 'INE' + index padded to 8 digits + '9'.
String syntheticExchangeIsin(int index) =>
    'INE${index.toString().padLeft(8, '0')}9';

/// NAVAll.txt-shaped text (CRLF). Data row i (1-based) has code 100000 + i,
/// ISIN syntheticAmfiIsin(i), a 4-decimal NAV unique per row, all dated
/// [date]; the probe filler comes before every 250 rows; [extraLines] are
/// appended verbatim.
String syntheticAmfiLatestText({
  required LocalDate date,
  required int rows,
  List<String> extraLines = const [],
}) {
  final lines = <String>[_amfiLatestHeaderLine];
  for (var i = 1; i <= rows; i++) {
    if ((i - 1) % 250 == 0) lines.addAll(_amfiLatestFiller);
    lines.add(
      '${100000 + i};${syntheticAmfiIsin(i)};-;Example Scheme $i;'
      'Direct Plan;Growth Option;${_nav(i, 0)};${_amfiDate(date)}',
    );
  }
  lines.addAll(extraLines);
  return '${lines.join('\r\n')}\r\n';
}

/// History-range-shaped text (CRLF): header, headings, then for every date
/// from..to (inclusive, skipping [skipDates]) one line per scheme i
/// (1-based, code 100000 + i) whose NAV differs per scheme and per date;
/// [extraLines] are appended verbatim.
String syntheticAmfiHistoryText({
  required LocalDate from,
  required LocalDate to,
  required int schemes,
  Set<LocalDate> skipDates = const {},
  List<String> extraLines = const [],
}) {
  final lines = <String>[_amfiHistoryHeaderLine, ..._amfiHistoryHeadings];
  for (var date = from, d = 0; !date.isAfter(to); date = date.addDays(1)) {
    d++;
    if (skipDates.contains(date)) continue;
    for (var i = 1; i <= schemes; i++) {
      lines.add(
        '${100000 + i};Example Scheme $i;Direct Plan;GROWTH;'
        '${syntheticAmfiIsin(i)};;${_nav(i, d)};${_amfiDate(date)}',
      );
    }
  }
  lines.addAll(extraLines);
  return '${lines.join('\r\n')}\r\n';
}

/// UDiFF CSV text: the 34-column header, then [rows] STK lines (i 1-based)
/// dated [date] for [src] with ISIN syntheticExchangeIsin(i) and a 2-decimal
/// ClsPric unique per row; empty optional columns as in the probe sample.
String syntheticUdiffText({
  required LocalDate date,
  required String src,
  required int rows,
  String lineEnd = '\n',
  List<String> extraLines = const [],
}) {
  final iso = date.toIso();
  final lines = <String>[_udiffHeaderLine];
  for (var i = 1; i <= rows; i++) {
    final close = _close(i);
    lines.add(
      '$iso,$iso,CM,$src,STK,${500000 + i},${syntheticExchangeIsin(i)},'
      'EXMPL$i,EQ,,,,,Example Co $i Ltd,$close,$close,$close,$close,$close,'
      '$close,,$close,,,1234,123456.78,99,F1,1,,,,,',
    );
  }
  lines.addAll(extraLines);
  return '${lines.join(lineEnd)}$lineEnd';
}

/// The first lines of the NSE "no file" 404 page from the probe appendix.
const String syntheticNse404Html =
    '<!DOCTYPE html>\n<html lang="en">\n\n<head>\n'
    '    <meta charset="UTF-8">\n';

/// The first lines of the BSE soft-404 home page from the probe appendix.
const String syntheticBseSoft404Html =
    '<!DOCTYPE html><html lang="en" data-critters-container=""><head>\n'
    '    <meta charset="utf-8">\n';

/// UTF-8 bytes of [text].
Uint8List priceBytes(String text) => Uint8List.fromList(utf8.encode(text));

/// A 4-decimal NAV > 0, unique per (scheme i, day d) for i < 10000.
String _nav(int i, int d) =>
    '${10 + d * 2 + i ~/ 10000}.${(i % 10000).toString().padLeft(4, '0')}';

/// A 2-decimal close > 0, unique per row.
String _close(int i) =>
    '${100 + i ~/ 100}.${(i % 100).toString().padLeft(2, '0')}';

String _amfiDate(LocalDate date) =>
    '${date.day.toString().padLeft(2, '0')}-${_monthNames[date.month - 1]}-'
    '${date.year}';
