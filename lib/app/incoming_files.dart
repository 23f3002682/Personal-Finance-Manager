import 'dart:async';

import 'package:flutter/services.dart';

/// Largest file accepted from another app (30 MiB), matching the native cap.
const _maxBytes = 30 * 1024 * 1024;

/// How long [ChannelIncomingFiles.take] waits for the platform's reply.
const _replyTimeout = Duration(seconds: 60);

/// Longest display name kept, in characters (Unicode code points).
const _maxNameLength = 255;

// C0 and C1 controls (with DEL), and the bidi marks, embeddings, overrides and
// isolates that can make a shown name read differently from what it is.
final _unsafeNameChars = RegExp(
  '[\u0000-\u001F\u007F-\u009F\u200E\u200F\u202A-\u202E\u2066-\u2069]',
);

/// Removes control and bidi characters, trims, and keeps at most 255
/// characters; an empty result is shown as "Received file".
String _cleanName(String raw) {
  final cleaned = raw.replaceAll(_unsafeNameChars, '').trim();
  final runes = cleaned.runes;
  if (runes.length <= _maxNameLength) return cleaned;
  return String.fromCharCodes(runes.take(_maxNameLength));
}

/// A file handed to the app by "Open with" or "Share", read once into memory.
final class IncomingFile {
  const IncomingFile({required this.bytes, required this.name, this.mimeType});

  final Uint8List bytes;

  /// Display name only: never used to build a path and never logged.
  final String name;
  final String? mimeType;
}

/// Why a received file could not be taken.
enum IncomingFileError { tooLarge, unreadable }

/// Carries only an error code, never the file's name, Uri or bytes.
final class IncomingFileException implements Exception {
  const IncomingFileException(this.code);

  final IncomingFileError code;
}

/// Source of files other apps open or share with this app.
abstract interface class IncomingFiles {
  /// The file the app was opened with, once; null when there is none.
  Future<IncomingFile?> take();

  /// Fires when a file arrives while the app is running; call [take] then.
  Stream<void> get arrivals;
}

/// Android adapter over the `pfm/incoming_file` method channel.
final class ChannelIncomingFiles implements IncomingFiles {
  ChannelIncomingFiles() {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const _channel = MethodChannel('pfm/incoming_file');
  final _arrivals = StreamController<void>.broadcast();

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method != 'incoming') throw MissingPluginException();
    _arrivals.add(null);
    return null;
  }

  @override
  Stream<void> get arrivals => _arrivals.stream;

  @override
  Future<IncomingFile?> take() async {
    final Object? reply;
    try {
      reply = await _channel
          .invokeMethod<Object?>('takePending')
          .timeout(_replyTimeout);
    } on TimeoutException {
      throw const IncomingFileException(IncomingFileError.unreadable);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      throw IncomingFileException(
        e.code == 'too_large'
            ? IncomingFileError.tooLarge
            : IncomingFileError.unreadable,
      );
    }
    if (reply == null) return null;
    if (reply is! Map) {
      throw const IncomingFileException(IncomingFileError.unreadable);
    }
    final bytes = reply['bytes'], name = reply['name'], mime = reply['mime'];
    if (bytes is! Uint8List || name is! String || (mime is! String?)) {
      throw const IncomingFileException(IncomingFileError.unreadable);
    }
    if (bytes.length > _maxBytes) {
      throw const IncomingFileException(IncomingFileError.tooLarge);
    }
    return IncomingFile(bytes: bytes, name: _cleanName(name), mimeType: mime);
  }
}

/// No incoming files: platforms without the channel, and tests.
final class NoIncomingFiles implements IncomingFiles {
  const NoIncomingFiles();

  @override
  Future<IncomingFile?> take() async => null;

  @override
  Stream<void> get arrivals => const Stream<void>.empty();
}
