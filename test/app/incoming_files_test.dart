import 'dart:async';

import 'package:expense_manager/app/incoming_files.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pfm/incoming_file');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void reply(Future<Object?> Function(MethodCall call) handler) =>
      messenger.setMockMethodCallHandler(channel, handler);

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Matcher failsWith(IncomingFileError code) =>
      throwsA(isA<IncomingFileException>().having((e) => e.code, 'code', code));

  test('take returns null when nothing is pending', () async {
    final calls = <String>[];
    reply((call) async {
      calls.add(call.method);
      return null;
    });
    expect(await ChannelIncomingFiles().take(), isNull);
    expect(calls, ['takePending']);
  });

  test('take turns a valid reply into an IncomingFile', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    reply(
      (_) async => {'bytes': bytes, 'name': 'april.csv', 'mime': 'text/csv'},
    );
    final file = await ChannelIncomingFiles().take();
    expect(file!.bytes, bytes);
    expect(file.name, 'april.csv');
    expect(file.mimeType, 'text/csv');
  });

  test('take accepts a missing MIME type', () async {
    reply(
      (_) async => {
        'bytes': Uint8List.fromList([7]),
        'name': '',
        'mime': null,
      },
    );
    final file = await ChannelIncomingFiles().take();
    expect(file!.mimeType, isNull);
    expect(file.name, '');
  });

  test('native too_large and unreadable errors map to their codes', () async {
    reply((_) async => throw PlatformException(code: 'too_large'));
    await expectLater(
      ChannelIncomingFiles().take(),
      failsWith(IncomingFileError.tooLarge),
    );
    reply((_) async => throw PlatformException(code: 'unreadable'));
    await expectLater(
      ChannelIncomingFiles().take(),
      failsWith(IncomingFileError.unreadable),
    );
  });

  test('the name loses control and bidi characters, is trimmed and capped '
      'at 255 characters', () async {
    final bytes = Uint8List.fromList([1]);
    final names = {
      ' \u202Efdp.statement\u0007\n.csv ': 'fdp.statement.csv',
      '\u200Ea\u200Fb\u202Ac\u202Bd\u202Ce\u202Df\u2066g\u2067h\u2068i\u2069':
          'abcdefghi',
      '\u0000\u001F\u007F\u0080\u009F': '',
      'x' * 300: 'x' * 255,
      '${'\u{1F600}' * 254}ab': '${'\u{1F600}' * 254}a',
      'april.csv': 'april.csv',
    };
    for (final entry in names.entries) {
      reply((_) async => {'bytes': bytes, 'name': entry.key, 'mime': null});
      final file = await ChannelIncomingFiles().take();
      expect(file!.name, entry.value);
    }
  });

  testWidgets('a platform that never replies is unreadable after 60 s', (
    tester,
  ) async {
    reply((_) => Completer<Object?>().future);
    Object? error;
    var done = false;
    unawaited(
      ChannelIncomingFiles().take().then(
        (_) => done = true,
        onError: (Object e) => error = e,
      ),
    );
    await tester.pump(const Duration(seconds: 59));
    expect(error, isNull);
    expect(done, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(
      error,
      isA<IncomingFileException>().having(
        (e) => e.code,
        'code',
        IncomingFileError.unreadable,
      ),
    );
  });

  test('a missing native channel means no file', () async {
    // No mock handler: the channel throws MissingPluginException.
    expect(await ChannelIncomingFiles().take(), isNull);
  });

  test('malformed replies are unreadable', () async {
    final replies = <Object?>[
      'not a map',
      {'name': 'a.csv', 'mime': 'text/csv'},
      {
        'bytes': [1, 2, 3],
        'name': 'a.csv',
      },
      {'bytes': 'abc', 'name': 'a.csv'},
      {
        'bytes': Uint8List.fromList([1]),
        'name': 42,
      },
      {
        'bytes': Uint8List.fromList([1]),
      },
      {
        'bytes': Uint8List.fromList([1]),
        'name': 'a.csv',
        'mime': 5,
      },
    ];
    for (final r in replies) {
      reply((_) async => r);
      await expectLater(
        ChannelIncomingFiles().take(),
        failsWith(IncomingFileError.unreadable),
        reason: '$r',
      );
    }
  });

  test('30 MiB is accepted and 30 MiB + 1 is too large', () async {
    reply(
      (_) async => {'bytes': Uint8List(30 * 1024 * 1024), 'name': 'big.pdf'},
    );
    expect(
      (await ChannelIncomingFiles().take())!.bytes.length,
      30 * 1024 * 1024,
    );
    reply(
      (_) async => {
        'bytes': Uint8List(30 * 1024 * 1024 + 1),
        'name': 'big.pdf',
      },
    );
    await expectLater(
      ChannelIncomingFiles().take(),
      failsWith(IncomingFileError.tooLarge),
    );
  });

  test('arrivals fires when native calls incoming', () async {
    final files = ChannelIncomingFiles();
    var count = 0;
    final sub = files.arrivals.listen((_) => count++);
    addTearDown(sub.cancel);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('incoming')),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(count, 1);
  });

  test('NoIncomingFiles never has a file', () async {
    const files = NoIncomingFiles();
    expect(await files.take(), isNull);
    expect(await files.arrivals.isEmpty, isTrue);
  });
}
