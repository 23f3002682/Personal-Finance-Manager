/// Pure-Dart contract and masked-only payload boundary for AI calls.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'ai_prompts.dart';
import 'masking_service.dart';

part 'ai_facts.dart';

/// Maximum allowed length (in UTF-16 code units) for an [AiPayload] body.
const int maxAiPayloadLength = 400000;

/// Maximum allowed length (in UTF-16 code units) for a system instruction.
const int maxAiSystemInstructionLength = 8000;

/// Fixed failure codes surfaced by [AiClient] implementations.
enum AiErrorCode {
  noKey,
  noModel,
  offline,
  timeout,
  quota,
  unauthorized,
  refused,
  malformed,
  server,
}

/// Failure of an AI call. Carries a code only: never payload, response or key text.
final class AiException implements Exception {
  /// Creates an [AiException] carrying only [code].
  const AiException(this.code);

  /// Machine-readable reason the AI request did not succeed.
  final AiErrorCode code;

  @override
  String toString() => 'AiException(${code.name})';
}

/// The only content an [AiClient] accepts. Can be built only from masked types.
final class AiPayload {
  AiPayload._(this.body) {
    if (body.length > maxAiPayloadLength) {
      throw ArgumentError('Payload too large.');
    }
  }

  /// Builds a payload directly from a [MaskedText].
  AiPayload.text(MaskedText text) : this._(text.value);

  /// Builds a payload by rendering a [MaskedDocument] line by line.
  AiPayload.document(MaskedDocument doc) : this._(renderMaskedDocument(doc));

  /// One `<id> | <text>` line per entry, joined by '\n'. Ids must match
  /// `^[cm][1-9][0-9]{0,3}$` and be unique; texts must not contain '\n' or '\r'.
  AiPayload.idLines(List<(String, MaskedText)> lines)
    : this._(_renderIdLines(lines));

  /// `{"facts":[…]}` of app-computed facts (D-067 b). Throws [ArgumentError]
  /// on no facts, more than [maxAiFacts], or a repeated id.
  AiPayload.facts(List<AiFact> facts) : this._(_renderFacts(facts));

  static final RegExp _lineIdPattern = RegExp(r'^[cm][1-9][0-9]{0,3}$');

  static String _renderIdLines(List<(String, MaskedText)> lines) {
    if (lines.isEmpty) throw ArgumentError('No lines.');
    final seen = <String>{};
    final rendered = <String>[];
    for (final (id, text) in lines) {
      if (!_lineIdPattern.hasMatch(id)) throw ArgumentError('Bad line id.');
      if (!seen.add(id)) throw ArgumentError('Duplicate line id.');
      if (text.value.contains('\n') || text.value.contains('\r')) {
        throw ArgumentError('Line text contains a line break.');
      }
      rendered.add('$id | ${text.value}');
    }
    return rendered.join('\n');
  }

  /// Exactly what is sent, and exactly what the preview shows.
  final String body;

  /// SHA-256 of the UTF-8 bytes of [body], in lower-case hex.
  String get sha256Hex => sha256.convert(utf8.encode(body)).toString();
}

/// One line per masked line: `<id> | <i>@<left>-<right>:<text> <i>@…`
/// (i = 0-based word index; one space between words; lines joined by '\n').
String renderMaskedDocument(MaskedDocument doc) {
  final lines = <String>[];
  for (final line in doc.lines) {
    final words = [
      for (var i = 0; i < line.words.length; i++)
        '$i@${line.words[i].left}-${line.words[i].right}:${line.words[i].text}',
    ].join(' ');
    lines.add('${line.id} | $words');
  }
  return lines.join('\n');
}

/// Client interface for structured AI requests over masked payloads.
abstract interface class AiClient {
  /// Sends [prompt]'s fixed instruction and schema with the masked [payload].
  /// Only an [AiPrompt] value can supply the instruction, so no statement
  /// text can reach the client outside [payload].
  Future<Map<String, Object?>> generateJson({
    required AiPrompt prompt,
    required AiPayload payload,
  });

  /// Model ids that support `generateContent`, sorted, without the `models/` prefix.
  Future<List<String>> listModels();
}
