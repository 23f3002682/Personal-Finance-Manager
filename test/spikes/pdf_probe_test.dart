import 'dart:convert';
import 'dart:io';

import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/pdf_probe.dart' as probe;

class _GrowingPdfFile extends Fake implements File {
  bool canceled = false;

  @override
  Future<int> length() async => 1;

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    try {
      yield [1, 2];
      yield [3, 4];
    } finally {
      canceled = true;
    }
  }
}

Future<({int code, String output, String error})> _runProbe(
  String dart,
  List<String> args, {
  String input = '',
}) async {
  final environment = Map<String, String>.of(Platform.environment)
    ..remove('PDF_PROBE_PASSWORD');
  final process = await Process.start(
    dart,
    ['run', 'tool/pdf_probe.dart', ...args],
    environment: environment,
    includeParentEnvironment: false,
  );
  final output = process.stdout.transform(utf8.decoder).join();
  final error = process.stderr.transform(utf8.decoder).join();
  try {
    if (input.isNotEmpty) process.stdin.write(input);
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(seconds: 60));
    return (code: code, output: await output, error: await error);
  } finally {
    process.kill();
  }
}

void main() {
  group('PDF probe subprocess', () {
    late String dart;
    setUpAll(() {
      final config = jsonDecode(
        File('.dart_tool/package_config.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final packages = (config['packages']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final flutter = packages.firstWhere(
        (package) => package['name'] == 'flutter',
      );
      final root = Directory.fromUri(Uri.parse(flutter['rootUri']! as String))
          .uri;
      dart = root
          .resolve(
            '../../bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
          )
          .toFilePath();
      expect(File(dart).existsSync(), isTrue);
    });

    test('help requires no PDF or password and explains privacy', () async {
      final result = await _runProbe(dart, ['--help']);
      expect(result.code, 0);
      expect(result.output, contains('NOT anonymization'));
      expect(result.output, contains('echo disabled'));
    });

    test('synthetic encrypted argument usage still works', () async {
      final result = await _runProbe(dart, [
        'test/fixtures/synthetic/bank_basic_encrypted.pdf',
        '--password=test1234',
        '--mask',
        '--text-only',
      ]);
      expect(result.code, 0, reason: result.error);
      expect(result.output, contains('GROCERY MART'));
      expect(result.output, isNot(contains('1,250.50')));
      expect(result.output, isNot(contains('test1234')));
      expect(result.error, contains('NOT anonymization'));
      expect(result.error, contains('synthetic runs only'));
    });

    test('redirected stdin is never consumed as a password', () async {
      final result = await _runProbe(dart, [
        'test/fixtures/synthetic/bank_basic_encrypted.pdf',
        '--text-only',
      ], input: 'test1234\n');
      expect(result.code, 1);
      expect(result.output, isNot(contains('GROCERY MART')));
      expect(result.error, contains('password protected'));
      expect(result.error, isNot(contains('test1234')));
      expect(result.error, isNot(contains('PDF password (hidden')));
    });
  });
  group('PDF probe options and privacy', () {
    test('preserves synthetic CLI password and masking usage', () {
      final options = probe.PdfProbeOptions.parse([
        'synthetic.pdf',
        '--mask-letters',
        '--text-only',
        '--password=test1234',
      ]);
      expect(options.path, 'synthetic.pdf');
      expect(options.maskDigits, isTrue);
      expect(options.maskLetters, isTrue);
      expect(options.textOnly, isTrue);
      expect(options.password, 'test1234');
    });

    test('accepts flags before the path and does not require a password', () {
      final options = probe.PdfProbeOptions.parse(['--mask', 'synthetic.pdf']);
      expect(options.path, 'synthetic.pdf');
      expect(options.maskDigits, isTrue);
      expect(options.maskLetters, isFalse);
      expect(options.password, isNull);
    });

    for (final args in [
      <String>[],
      ['--mask'],
      ['first.pdf', 'second.pdf'],
      ['synthetic.pdf', '--password=secret', '--password=other'],
      ['synthetic.pdf', '--secret=value'],
      ['synthetic.pdf', '--password', 'secret'],
    ]) {
      test('rejects ambiguous or unsupported arguments $args', () {
        expect(
          () => probe.PdfProbeOptions.parse(args),
          throwsA(
            isA<FormatException>().having(
              (e) => e.toString(),
              'redacted diagnostic',
              allOf(isNot(contains('secret')), isNot(contains('first.pdf'))),
            ),
          ),
        );
      });
    }

    test('help and warnings do not claim masking anonymizes statements', () {
      expect(probe.pdfProbeHelp, contains('NOT anonymization'));
      expect(probe.pdfProbeHelp, contains('ASCII only'));
      expect(probe.pdfProbeHelp, contains('echo disabled'));
      expect(
        probe.pdfProbeHelp,
        contains('Synthetic fixtures/automation only'),
      );
      expect(probe.pdfProbeHelp, contains('never read from redirected stdin'));
      expect(probe.pdfProbePrivacyWarning, contains('NOT anonymization'));
      expect(probe.pdfProbePrivacyWarning, contains('names, addresses'));
      expect(probe.pdfProbePrivacyWarning, contains('non-ASCII'));
    });
  });

  group('bounded PDF probe file reading', () {
    late Directory temporary;
    late File file;
    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('pdf-probe-synthetic-');
      file = File('${temporary.path}/synthetic.pdf');
    });
    tearDown(() async {
      await temporary.delete(recursive: true);
    });

    test('accepts a file exactly at its byte limit', () async {
      await file.writeAsBytes([1, 2, 3]);
      expect(await probe.readPdfProbeInput(file, maxBytes: 3), [1, 2, 3]);
    });

    test('rejects oversize files before extraction', () async {
      await file.writeAsBytes([1, 2, 3, 4]);
      await expectLater(
        probe.readPdfProbeInput(file, maxBytes: 3),
        throwsA(isA<StatementExtractionException>()),
      );
    });

    test('bounds a growing stream and cancels reading on overflow', () async {
      final growing = _GrowingPdfFile();
      await expectLater(
        probe.readPdfProbeInput(growing, maxBytes: 3),
        throwsA(isA<StatementExtractionException>()),
      );
      expect(growing.canceled, isTrue);
    });

    test('rejects invalid byte limits', () async {
      await expectLater(
        probe.readPdfProbeInput(file, maxBytes: 0),
        throwsArgumentError,
      );
    });

    test('empty input stays empty for the extractor to reject', () async {
      await file.writeAsBytes([]);
      expect(await probe.readPdfProbeInput(file, maxBytes: 3), isEmpty);
    });
  });
}
