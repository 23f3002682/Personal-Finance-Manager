import 'dart:typed_data';

import '../../../core/dates/local_date.dart';
import '../../../core/money/quantity.dart';
import '../domain/investment_codes.dart';
import '../domain/price_file.dart';
import 'price_text.dart';

/// NSE/BSE CM UDiFF bhavcopy header (probe §2.3), 34 columns.
const List<String> udiffHeader = [
  'TradDt',
  'BizDt',
  'Sgmt',
  'Src',
  'FinInstrmTp',
  'FinInstrmId',
  'ISIN',
  'TckrSymb',
  'SctySrs',
  'XpryDt',
  'FininstrmActlXpryDt',
  'StrkPric',
  'OptnTp',
  'FinInstrmNm',
  'OpnPric',
  'HghPric',
  'LwPric',
  'ClsPric',
  'LastPric',
  'PrvsClsgPric',
  'UndrlygPric',
  'SttlmPric',
  'OpnIntrst',
  'ChngInOpnIntrst',
  'TtlTradgVol',
  'TtlTrfVal',
  'TtlNbOfTxsExctd',
  'SsnId',
  'NewBrdLotQty',
  'Rmks',
  'Rsvd1',
  'Rsvd2',
  'Rsvd3',
  'Rsvd4',
];

final int _tradeDate = columnIndex(udiffHeader, 'TradDt');
final int _segment = columnIndex(udiffHeader, 'Sgmt');
final int _src = columnIndex(udiffHeader, 'Src');
final int _isin = columnIndex(udiffHeader, 'ISIN');
final int _close = columnIndex(udiffHeader, 'ClsPric');

/// Parses a UDiFF CSV; [source] must be PriceSource.nse or .bse.
PriceFile parseExchangeEod(Uint8List bytes, {required PriceSource source}) {
  final srcText = switch (source) {
    PriceSource.nse => 'NSE',
    PriceSource.bse => 'BSE',
    PriceSource.amfi || PriceSource.cas => throw ArgumentError(
      'Exchange source must be nse or bse.',
    ),
  };
  final lines = priceDataLines(bytes, header: udiffHeader, delimiter: ',');

  final parsed = <PriceRow>[];
  for (final line in lines) {
    final row = _parseLine(line, srcText);
    if (row != null) parsed.add(row);
  }
  final deduped = removeDuplicateRows(
    parsed,
    key: (row) => row.isin,
    group: (row) => row.isin,
  );
  return PriceFile(
    source: source,
    kind: PriceFileKind.exchange,
    rows: deduped.rows,
    dataLines: lines.length,
    parsedLines: parsed.length,
    naLines: 0,
    ambiguousLines: deduped.ambiguous,
  );
}

PriceRow? _parseLine(String line, String srcText) {
  final fields = _splitCsvLine(line);
  if (fields == null || fields.length != udiffHeader.length) return null;
  if (fields[_segment] != 'CM' || fields[_src] != srcText) return null;

  final isin = fields[_isin];
  if (!isinPattern.hasMatch(isin)) return null;
  final date = LocalDate.tryParse(fields[_tradeDate]);
  if (date == null) return null;
  final close = UnitPrice.tryParse(fields[_close]);
  if (close == null || close.micro <= 0) return null;
  return PriceRow(isin: isin, date: date, price: close);
}

/// RFC 4180 fields of one line (no multi-line fields), each trimmed after
/// unquoting; null for an unclosed quote or text after a closing quote.
List<String>? _splitCsvLine(String line) {
  final fields = <String>[];
  var i = 0;
  while (true) {
    if (i < line.length && line[i] == '"') {
      final buffer = StringBuffer();
      i++;
      while (true) {
        if (i >= line.length) return null;
        final char = line[i];
        if (char == '"') {
          if (i + 1 < line.length && line[i + 1] == '"') {
            buffer.write('"');
            i += 2;
            continue;
          }
          i++;
          break;
        }
        buffer.write(char);
        i++;
      }
      fields.add(buffer.toString().trim());
      if (i == line.length) return fields;
      if (line[i] != ',') return null;
      i++;
    } else {
      final comma = line.indexOf(',', i);
      if (comma < 0) {
        fields.add(line.substring(i).trim());
        return fields;
      }
      fields.add(line.substring(i, comma).trim());
      i = comma + 1;
    }
  }
}
