// Inspects PDF text and coordinates locally. Output is sensitive, even masked.
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/text_masking.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

const pdfProbeHelp = '''
Usage: dart run tool/pdf_probe.dart <file.pdf> [options]
  --mask             Replace ASCII digits with 9 (NOT anonymization)
  --mask-letters     Also replace ASCII letters with x/X (NOT anonymization)
  --text-only        Omit coordinates
  --password=<pw>    Synthetic fixtures/automation only; unsafe for real secrets
  --help, -h         Show this help

Encrypted PDFs prompt on a terminal with password echo disabled. Real statement
passwords must not be placed in process arguments or shell history. The legacy
PDF_PROBE_PASSWORD environment variable is also supported for synthetic runs,
not recommended for real secrets. Without a terminal or a supplied password,
encrypted input fails; passwords are never read from redirected stdin.

Output goes to stdout and may be recorded by your terminal or redirection.
Masking is NOT anonymization: digit masking leaves names, addresses and other
PII; letter masking covers ASCII only and still exposes layout and other text.
Do not share real statement dumps without a separate privacy review.
''';

const pdfProbePrivacyWarning =
    'Warning: output may contain sensitive statement data. Masking is NOT '
    'anonymization; names, addresses, non-ASCII text and layout may remain. '
    'Review privately before sharing or saving.';

final class PdfProbeOptions {
  PdfProbeOptions._({
    required this.path,
    required this.maskDigits,
    required this.maskLetters,
    required this.textOnly,
    required this.password,
  });

  factory PdfProbeOptions.parse(List<String> args) {
    String? path;
    String? password;
    var maskDigits = false;
    var maskLetters = false;
    var textOnly = false;
    for (final arg in args) {
      if (arg == '--mask') {
        maskDigits = true;
      } else if (arg == '--mask-letters') {
        maskDigits = maskLetters = true;
      } else if (arg == '--text-only') {
        textOnly = true;
      } else if (arg.startsWith('--password=')) {
        if (password != null) {
          throw const FormatException('Supply a password option only once.');
        }
        password = arg.substring('--password='.length);
      } else if (arg.startsWith('-')) {
        throw const FormatException('Unknown PDF probe option. Use --help.');
      } else if (path != null) {
        throw const FormatException('Supply exactly one PDF path.');
      } else {
        path = arg;
      }
    }
    if (path == null || path.isEmpty) {
      throw const FormatException('Missing PDF path.');
    }
    return PdfProbeOptions._(
      path: path,
      maskDigits: maskDigits,
      maskLetters: maskLetters,
      textOnly: textOnly,
      password: password,
    );
  }

  final String path;
  final bool maskDigits;
  final bool maskLetters;
  final bool textOnly;
  final String? password;
}

/// Checks length before reading and also caps streamed bytes if the file grows.
Future<Uint8List> readPdfProbeInput(File file, {required int maxBytes}) async {
  if (maxBytes <= 0) throw ArgumentError('The input limit must be positive.');
  if (await file.length() > maxBytes) {
    throw const StatementExtractionException(
      'The file is too large to import.',
    );
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in file.openRead()) {
    if (chunk.length > maxBytes - bytes.length) {
      throw const StatementExtractionException(
        'The file is too large to import.',
      );
    }
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

String? _promptPassword({required bool previousAttemptFailed}) {
  if (!stdin.hasTerminal || !stderr.hasTerminal) return null;
  final echoMode = stdin.echoMode;
  try {
    // Never fall back to echoed input if terminal echo cannot be disabled.
    stdin.echoMode = false;
    stderr.write(
      previousAttemptFailed
          ? 'Password not accepted. PDF password (hidden; empty cancels): '
          : 'PDF password (hidden; empty cancels): ',
    );
    final password = stdin.readLineSync();
    return password == null || password.isEmpty ? null : password;
  } finally {
    stdin.echoMode = echoMode;
    stderr.writeln();
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.contains('--help') || args.contains('-h')) {
    stdout.write(pdfProbeHelp);
    exitCode = args.isEmpty ? 64 : 0;
    return;
  }

  final PdfProbeOptions options;
  try {
    options = PdfProbeOptions.parse(args);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exitCode = 64;
    return;
  }
  stderr.writeln(pdfProbePrivacyWarning);
  final password =
      options.password ?? Platform.environment['PDF_PROBE_PASSWORD'];
  if (password != null) {
    stderr.writeln(
      'Warning: argument/environment passwords are for synthetic '
      'runs only. Use the hidden terminal prompt for real statements.',
    );
  }
  String mask(String s) =>
      maskText(s, digits: options.maskDigits, letters: options.maskLetters);

  const extractor = PdfTextExtractor();
  try {
    final bytes = await readPdfProbeInput(
      File(options.path),
      maxBytes: extractor.maxBytes,
    );
    await pdfrxInitialize();
    final doc = await extractor.extract(
      bytes,
      sourceName: 'probe.pdf',
      passwordPrompt: ({required previousAttemptFailed}) async {
        if (password != null) return previousAttemptFailed ? null : password;
        return _promptPassword(previousAttemptFailed: previousAttemptFailed);
      },
    );

    stdout.writeln(
      '# pages: ${doc.pages.length}  '
      'text-layer: ${doc.hasTextLayer ? 'yes' : 'NO (scanned?)'}  '
      'masked: digits=${options.maskDigits} letters=${options.maskLetters}',
    );
    for (final page in doc.pages) {
      stdout.writeln(
        '\n## page ${page.pageNumber} '
        '(${page.width.toStringAsFixed(0)} x ${page.height.toStringAsFixed(0)})',
      );
      for (final line in page.lines) {
        if (options.textOnly) {
          stdout.writeln(mask(line.text));
        } else {
          final cells = line.words
              .map((w) => '${w.left.toStringAsFixed(0)}:"${mask(w.text)}"')
              .join(' ');
          stdout.writeln('y=${line.top.toStringAsFixed(0).padLeft(4)} $cells');
        }
      }
    }
  } on StatementExtractionException catch (e) {
    stderr.writeln('Error: ${e.message}');
    exitCode = 1;
  } on FileSystemException {
    stderr.writeln(
      'Error: the PDF file could not be read. Check its path and permissions.',
    );
    exitCode = 66;
  } on Object {
    // Engine/terminal exceptions can include paths or other sensitive details.
    stderr.writeln(
      'Error: PDF probing failed. Check the PDF engine and terminal.',
    );
    exitCode = 1;
  }
}
