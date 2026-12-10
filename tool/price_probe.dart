// E-00 price probe (design `docs/design/phase-E-investments.md` §8.1, D-034).
//
// Run by hand on the PC by the Lead (never by unattended Builders):
//   dart run tool/price_probe.dart > probe.md
//
// Fetches each public bulk price-file candidate once (no holdings, no user
// data, no cookies) and prints a Markdown report: URL, user-agent used,
// redirect chain, HTTP status, key headers, size, zip or not, encoding hints
// and the first 5 lines with every digit after the header line replaced by 9.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

const _timeout = Duration(seconds: 30);
const _maxBytes = 40 * 1024 * 1024;
const _maxRedirects = 5;

const _uaPlain = 'PFM-price-probe/1.0';
const _uaBrowser =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/130.0 Safari/537.36';

class _Candidate {
  const _Candidate(this.label, this.url);
  final String label;
  final String url;
}

String _ymd(DateTime d) =>
    '${d.year}${d.month.toString().padLeft(2, '0')}'
    '${d.day.toString().padLeft(2, '0')}';

String _ddmmyy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}'
    '${d.month.toString().padLeft(2, '0')}'
    '${(d.year % 100).toString().padLeft(2, '0')}';

String _ddmmyyyy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}'
    '${d.month.toString().padLeft(2, '0')}${d.year}';

const _mon = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _dMonY(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-${_mon[d.month - 1]}-${d.year}';

DateTime _lastWeekday(DateTime from) {
  var d = from.subtract(const Duration(days: 1));
  while (d.weekday == DateTime.saturday || d.weekday == DateTime.sunday) {
    d = d.subtract(const Duration(days: 1));
  }
  return d;
}

DateTime _lastSunday(DateTime from) {
  var d = from.subtract(const Duration(days: 1));
  while (d.weekday != DateTime.sunday) {
    d = d.subtract(const Duration(days: 1));
  }
  return d;
}

List<_Candidate> _candidates(DateTime today) {
  final t = _lastWeekday(today);
  final sun = _lastSunday(today);
  final week = t.subtract(const Duration(days: 6));
  return [
    const _Candidate(
      'AMFI latest NAVAll (portal)',
      'https://portal.amfiindia.com/spages/NAVAll.txt',
    ),
    const _Candidate(
      'AMFI latest NAVAll (www)',
      'https://www.amfiindia.com/spages/NAVAll.txt',
    ),
    _Candidate(
      'AMFI NAV history, one trading day ${_dMonY(t)}',
      'https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx'
          '?frmdt=${_dMonY(t)}',
    ),
    _Candidate(
      'AMFI NAV history, range ${_dMonY(week)}..${_dMonY(t)}',
      'https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx'
          '?frmdt=${_dMonY(week)}&todt=${_dMonY(t)}',
    ),
    _Candidate(
      'AMFI NAV history, non-trading day ${_dMonY(sun)}',
      'https://portal.amfiindia.com/DownloadNAVHistoryReport_Po.aspx'
          '?frmdt=${_dMonY(sun)}',
    ),
    _Candidate(
      'NSE CM UDiFF bhavcopy ${_ymd(t)}',
      'https://nsearchives.nseindia.com/content/cm/'
          'BhavCopy_NSE_CM_0_0_0_${_ymd(t)}_F_0000.csv.zip',
    ),
    _Candidate(
      'NSE CM UDiFF bhavcopy, non-trading day ${_ymd(sun)}',
      'https://nsearchives.nseindia.com/content/cm/'
          'BhavCopy_NSE_CM_0_0_0_${_ymd(sun)}_F_0000.csv.zip',
    ),
    _Candidate(
      'NSE sec_bhavdata_full ${_ddmmyyyy(t)}',
      'https://nsearchives.nseindia.com/products/content/'
          'sec_bhavdata_full_${_ddmmyyyy(t)}.csv',
    ),
    _Candidate(
      'BSE CM UDiFF bhavcopy ${_ymd(t)}',
      'https://www.bseindia.com/download/BhavCopy/Equity/'
          'BhavCopy_BSE_CM_0_0_0_${_ymd(t)}_F_0000.CSV',
    ),
    _Candidate(
      'BSE CM UDiFF bhavcopy, non-trading day ${_ymd(sun)}',
      'https://www.bseindia.com/download/BhavCopy/Equity/'
          'BhavCopy_BSE_CM_0_0_0_${_ymd(sun)}_F_0000.CSV',
    ),
    _Candidate(
      'BSE legacy EQ_ISINCODE zip ${_ddmmyy(t)}',
      'https://www.bseindia.com/download/BhavCopy/Equity/'
          'EQ_ISINCODE_${_ddmmyy(t)}.zip',
    ),
  ];
}

class _Result {
  final List<String> chain = [];
  int? status;
  String? error;
  Map<String, String> headers = {};
  List<int> body = const [];
  bool truncated = false;
  int ms = 0;
}

Future<_Result> _fetch(String url, String ua) async {
  final r = _Result();
  final sw = Stopwatch()..start();
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..userAgent = ua
    ..autoUncompress = true;
  try {
    var uri = Uri.parse(url);
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      r.chain.add(uri.toString());
      final req = await client.getUrl(uri).timeout(_timeout);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, '*/*');
      final res = await req.close().timeout(_timeout);
      r.status = res.statusCode;
      r.headers = {
        for (final h in [
          'content-type',
          'content-length',
          'content-encoding',
          'content-disposition',
          'last-modified',
          'server',
          'location',
        ])
          if (res.headers.value(h) != null) h: res.headers.value(h)!,
      };
      if (res.isRedirect && res.headers.value('location') != null) {
        await res.drain<void>();
        uri = uri.resolve(res.headers.value('location')!);
        continue;
      }
      final bytes = <int>[];
      await for (final chunk in res.timeout(_timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > _maxBytes) {
          r.truncated = true;
          break;
        }
      }
      r.body = bytes;
      break;
    }
  } on Object catch (e) {
    r.error = e.runtimeType.toString();
    final msg = e.toString();
    r.error = '${r.error}: ${msg.length > 160 ? msg.substring(0, 160) : msg}';
  } finally {
    client.close(force: true);
    r.ms = sw.elapsedMilliseconds;
  }
  return r;
}

bool _isZip(List<int> b) =>
    b.length > 4 &&
    b[0] == 0x50 &&
    b[1] == 0x4B &&
    b[2] == 0x03 &&
    b[3] == 0x04;

List<String> _firstLines(List<int> bytes, int n) {
  final text = latin1.decode(bytes.take(64 * 1024).toList());
  final lines = const LineSplitter().convert(text);
  final out = <String>[];
  for (var i = 0; i < lines.length && out.length < n; i++) {
    var line = lines[i];
    if (line.length > 220) line = '${line.substring(0, 220)}…';
    out.add(out.isEmpty ? line : line.replaceAll(RegExp(r'\d'), '9'));
  }
  return out;
}

String _encodingHint(List<int> b) {
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return 'UTF-8 with BOM';
  }
  final sample = b.take(256 * 1024).toList();
  try {
    utf8.decode(sample, allowMalformed: false);
    final ascii = sample.every((x) => x < 0x80);
    return ascii ? 'ASCII (first 256 KiB)' : 'valid UTF-8 (first 256 KiB)';
  } on FormatException {
    return 'not UTF-8 (likely Windows-1252/Latin-1)';
  }
}

int _lineCount(List<int> b) => b.where((x) => x == 0x0A).length;

void _describeBody(StringBuffer out, List<int> body) {
  out.writeln('- Size: ${body.length} bytes');
  if (body.isEmpty) return;
  if (_isZip(body)) {
    out.writeln('- **Zip archive**');
    try {
      final arc = ZipDecoder().decodeBytes(body);
      for (final f in arc.files) {
        out.writeln('  - entry `${f.name}` (${f.size} bytes)');
      }
      final first = arc.files.firstWhere((f) => f.isFile);
      final content = first.content as List<int>;
      _describeText(out, content);
    } on Object catch (e) {
      out.writeln('  - unzip failed: ${e.runtimeType}');
    }
  } else {
    _describeText(out, body);
  }
}

void _describeText(StringBuffer out, List<int> bytes) {
  out.writeln('- Encoding: ${_encodingHint(bytes)}');
  out.writeln(
    '- Line feeds: ${_lineCount(bytes)}'
    '${bytes.contains(0x0D) ? ' (CRLF present)' : ''}',
  );
  out.writeln('- First 5 lines (digits after line 1 replaced by 9):');
  out.writeln('```');
  _firstLines(bytes, 5).forEach(out.writeln);
  out.writeln('```');
  _describeDataLines(out, bytes);
}

/// Lines with the same delimiter count as the header are data lines; shows
/// how many there are and the first 3, with digits replaced, so the date and
/// "N.A." shapes are visible.
void _describeDataLines(StringBuffer out, List<int> bytes) {
  final lines = const LineSplitter().convert(
    utf8.decode(bytes, allowMalformed: true),
  );
  if (lines.isEmpty) return;
  final header = lines.first;
  final delim = header.contains(';') ? ';' : ',';
  final want = delim.allMatches(header).length;
  if (want == 0) return;
  final data = lines
      .skip(1)
      .where((l) => delim.allMatches(l).length == want)
      .toList();
  final na = data.where((l) => l.contains('N.A.')).length;
  out.writeln(
    '- Data lines (delimiter `$delim` x$want): ${data.length}, '
    'containing "N.A.": $na; other non-blank lines: '
    '${lines.skip(1).where((l) => l.trim().isNotEmpty).length - data.length}',
  );
  out.writeln('```');
  for (final l in data.take(3)) {
    final s = l.length > 220 ? '${l.substring(0, 220)}…' : l;
    out.writeln(s.replaceAll(RegExp(r'\d'), '9'));
  }
  out.writeln('```');
}

Future<void> main() async {
  final now = DateTime.now();
  final out = StringBuffer()
    ..writeln('# E-00 price probe report')
    ..writeln()
    ..writeln(
      'Run: ${now.toIso8601String()} (local), '
      'Dart ${Platform.version.split(' ').first}, ${Platform.operatingSystem}',
    )
    ..writeln();
  for (final c in _candidates(now)) {
    out
      ..writeln('## ${c.label}')
      ..writeln()
      ..writeln('`${c.url}`')
      ..writeln();
    for (final ua in [_uaPlain, _uaBrowser]) {
      final uaName = ua == _uaPlain ? 'plain UA' : 'browser UA';
      final r = await _fetch(c.url, ua);
      out.writeln(
        '### $uaName: '
        '${r.error ?? 'HTTP ${r.status}'} (${r.ms} ms)',
      );
      if (r.chain.length > 1) {
        out.writeln('- Redirects: ${r.chain.join(' → ')}');
      }
      r.headers.forEach((k, v) => out.writeln('- `$k`: $v'));
      if (r.truncated) out.writeln('- **Truncated at $_maxBytes bytes**');
      if (r.error == null) _describeBody(out, r.body);
      out.writeln();
      // A plain-UA success makes the browser-UA fetch redundant.
      if (r.error == null && r.status == 200 && r.body.isNotEmpty) break;
    }
  }
  stdout.write(out.toString());
}
