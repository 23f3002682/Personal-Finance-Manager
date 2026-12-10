// Inspects a statement PDF against a saved PdfLayout locally and prints only
// non-sensitive structural diagnostics (counts, codes, and presence flags).
import 'dart:convert';
import 'dart:io';

import 'package:expense_manager/features/imports/data/pdf_text_extractor.dart';
import 'package:expense_manager/features/imports/domain/pdf_layout.dart';
import 'package:expense_manager/features/imports/domain/reconciliation.dart';
import 'package:expense_manager/features/imports/domain/statement_models.dart';
import 'package:expense_manager/features/imports/parsing/layout_table_parser.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart';

import 'pdf_probe.dart';

const _layoutProbeHelp = '''
Usage: dart run tool/layout_probe.dart <pdf> <layout.json> [password]
  --help, -h   Show this help

Both input files must live either under test/fixtures/private/ or outside
this repository. Prints only page/row counts, issue codes, reconciliation
status, and yes/no presence flags. Never pass real passwords in shared logs
or shell history; omit [password] to enter it via hidden terminal prompt.
''';

const int _maxLayoutBytes = 1024 * 1024;

/// Finds the repository root enclosing [startPath], supporting both `.git`
/// directories and worktree `.git` files. Returns null if none is found.
String? findRepoRoot([String? startPath]) {
  final initial = startPath ?? Directory.current.path;
  var current = Directory(p.normalize(p.absolute(initial)));
  if (FileSystemEntity.typeSync(current.path) == FileSystemEntityType.file) {
    current = current.parent;
  }
  while (true) {
    final gitMarker = p.join(current.path, '.git');
    if (FileSystemEntity.typeSync(gitMarker, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return current.path;
    }
    final parent = current.parent;
    if (p.equals(parent.path, current.path)) {
      return null;
    }
    current = parent;
  }
}

/// Returns true only when [candidatePath] points either outside [repoRoot] or
/// strictly inside `<repoRoot>/test/fixtures/private/`.
bool isAllowedProbePath(
  String candidatePath, {
  required String repoRoot,
  String? workingDirectory,
}) {
  if (candidatePath.trim().isEmpty || repoRoot.trim().isEmpty) {
    return false;
  }
  final resolvedTarget = _canonicalizeExistingPrefix(
    candidatePath,
    workingDirectory: workingDirectory,
  );
  final resolvedRepo = _canonicalizeExistingPrefix(repoRoot);
  if (p.equals(resolvedTarget, resolvedRepo)) {
    return false;
  }
  if (!p.isWithin(resolvedRepo, resolvedTarget)) {
    return true;
  }
  final resolvedPrivate = p.canonicalize(
    p.join(resolvedRepo, 'test', 'fixtures', 'private'),
  );
  return p.isWithin(resolvedPrivate, resolvedTarget);
}

/// Formats only non-sensitive counts, issue codes, status, and presence flags.
String formatLayoutProbeReport(
  ParsedStatement statement,
  ReconciliationResult reconciliation, {
  required int pageCount,
}) {
  final parseCounts = <String, int>{};
  for (final issue in statement.issues) {
    parseCounts.update(issue.code, (count) => count + 1, ifAbsent: () => 1);
  }
  for (final row in statement.rows) {
    for (final issue in row.issues) {
      parseCounts.update(issue.code, (count) => count + 1, ifAbsent: () => 1);
    }
  }

  final reconcileCounts = <String, int>{};
  for (final issue in reconciliation.issues) {
    reconcileCounts.update(issue.code, (count) => count + 1, ifAbsent: () => 1);
  }

  final meta = statement.metadata;
  final hasPeriod = meta.periodStart != null && meta.periodEnd != null;
  final cardDue = statement.cardDue;
  String yesNo(bool value) => value ? 'yes' : 'no';

  final buffer = StringBuffer()
    ..writeln('pages: $pageCount')
    ..writeln('rows: ${statement.rows.length}')
    ..writeln('parseIssues: ${_formatCodeCounts(parseCounts)}')
    ..writeln('reconciliation: ${reconciliation.status.name}')
    ..writeln('reconcileIssues: ${_formatCodeCounts(reconcileCounts)}')
    ..writeln(
      'metadata: opening=${yesNo(meta.openingBalance != null)} '
      'closing=${yesNo(meta.closingBalance != null)} '
      'period=${yesNo(hasPeriod)} '
      '(start=${yesNo(meta.periodStart != null)}, '
      'end=${yesNo(meta.periodEnd != null)})',
    )
    ..writeln(
      'cardDue: totalDue=${yesNo(cardDue?.totalDue != null)} '
      'minimumDue=${yesNo(cardDue?.minimumDue != null)} '
      'dueDate=${yesNo(cardDue?.dueDate != null)}',
    );
  return buffer.toString();
}

String _formatCodeCounts(Map<String, int> counts) {
  if (counts.isEmpty) return 'none';
  final codes = counts.keys.toList()..sort();
  return [for (final code in codes) '$code:${counts[code]}'].join(', ');
}

String _canonicalizeExistingPrefix(
  String targetPath, {
  String? workingDirectory,
}) {
  final base = workingDirectory ?? Directory.current.path;
  var probe = p.isRelative(targetPath) ? p.join(base, targetPath) : targetPath;
  probe = p.normalize(p.absolute(probe));

  final trailing = <String>[];
  while (true) {
    final type = FileSystemEntity.typeSync(probe, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      final resolved = _resolveSafe(probe);
      return p.canonicalize(
        trailing.isEmpty
            ? resolved
            : p.joinAll([resolved, ...trailing.reversed]),
      );
    }
    final parent = p.dirname(probe);
    if (p.equals(parent, probe)) {
      return p.canonicalize(
        trailing.isEmpty ? probe : p.joinAll([probe, ...trailing.reversed]),
      );
    }
    trailing.add(p.basename(probe));
    probe = parent;
  }
}

String _resolveSafe(String path) {
  try {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      return Directory(path).resolveSymbolicLinksSync();
    }
    if (type == FileSystemEntityType.file) {
      return File(path).resolveSymbolicLinksSync();
    }
    if (type == FileSystemEntityType.link) {
      return Link(path).resolveSymbolicLinksSync();
    }
  } on FileSystemException {
    // Fall back to normalizing parent when target cannot be resolved directly.
  }
  return p.normalize(path);
}

String? _promptHiddenPassword({required bool previousAttemptFailed}) {
  if (!stdin.hasTerminal || !stderr.hasTerminal) return null;
  final echoMode = stdin.echoMode;
  try {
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
  if (args.contains('--help') || args.contains('-h')) {
    stdout.write(_layoutProbeHelp);
    exitCode = 0;
    return;
  }
  if (args.length < 2 || args.length > 3) {
    stderr.write(_layoutProbeHelp);
    exitCode = 64;
    return;
  }

  final pdfPath = args[0];
  final layoutPath = args[1];
  final cliPassword = args.length == 3 ? args[2] : null;
  if (pdfPath.startsWith('-') || layoutPath.startsWith('-')) {
    stderr.write(_layoutProbeHelp);
    exitCode = 64;
    return;
  }

  final repoRoot = findRepoRoot(Platform.script.toFilePath()) ?? findRepoRoot();
  if (repoRoot == null) {
    stderr.writeln('Error: could not locate repository root.');
    exitCode = 1;
    return;
  }
  final cwd = Directory.current.path;
  if (!isAllowedProbePath(pdfPath, repoRoot: repoRoot, workingDirectory: cwd) ||
      !isAllowedProbePath(
        layoutPath,
        repoRoot: repoRoot,
        workingDirectory: cwd,
      )) {
    stderr.writeln(
      'Error: files inside the repository are restricted to '
      'test/fixtures/private/. Files outside the repository are allowed.',
    );
    exitCode = 64;
    return;
  }

  final PdfLayout layout;
  try {
    final rawLayout = await readPdfProbeInput(
      File(layoutPath),
      maxBytes: _maxLayoutBytes,
    );
    final decoded = jsonDecode(utf8.decode(rawLayout));
    if (decoded is! Map<String, dynamic>) {
      stderr.writeln('Error: layout JSON must decode to an object.');
      exitCode = 65;
      return;
    }
    layout = PdfLayout.fromJson(Map<String, Object?>.from(decoded));
  } on FormatException {
    stderr.writeln('Error: invalid layout JSON.');
    exitCode = 65;
    return;
  } on StatementExtractionException catch (e) {
    stderr.writeln('Error: ${e.message}');
    exitCode = 1;
    return;
  } on FileSystemException {
    stderr.writeln('Error: layout file could not be read.');
    exitCode = 66;
    return;
  }

  const extractor = PdfTextExtractor();
  try {
    final pdfBytes = await readPdfProbeInput(
      File(pdfPath),
      maxBytes: extractor.maxBytes,
    );
    await pdfrxInitialize();
    final doc = await extractor.extract(
      pdfBytes,
      sourceName: 'probe.pdf',
      passwordPrompt: ({required previousAttemptFailed}) async {
        if (cliPassword != null) {
          return previousAttemptFailed ? null : cliPassword;
        }
        return _promptHiddenPassword(
          previousAttemptFailed: previousAttemptFailed,
        );
      },
    );
    final parsed = parseWithLayout(doc, layout, parserId: 'pdf-layout/v1');
    final reconciliation = reconcileStatement(parsed);
    stdout.write(
      formatLayoutProbeReport(
        parsed,
        reconciliation,
        pageCount: doc.pages.length,
      ),
    );
  } on StatementExtractionException catch (e) {
    stderr.writeln('Error: ${e.message}');
    exitCode = 1;
  } on FileSystemException {
    stderr.writeln('Error: PDF file could not be read.');
    exitCode = 66;
  } on Object {
    stderr.writeln('Error: PDF probing failed.');
    exitCode = 1;
  }
}
