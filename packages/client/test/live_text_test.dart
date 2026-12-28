import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

/// The client's ends of live text, against a socket that says what a test
/// tells it to. The service's own tests run them against the service.
void main() {
  final id = ObjectId.of(utf8.encode('an allow'));
  late Directory dir;
  late ServerSocket server;
  late String path;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('live_text_test');
    path = '${dir.path}/s';
    server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
  });
  tearDown(() async {
    await server.close();
    dir.deleteSync(recursive: true);
  });

  /// Sends [frames] to the next connection and closes it.
  void say(String frames) => server.first.then((socket) {
    socket
      ..add(utf8.encode(frames))
      ..close();
  });

  String text(String s) => 'text ${utf8.encode(s).length}\n$s';

  String describe(LiveTextHeard heard) => switch (heard) {
    ListeningForLiveText() => 'listening',
    LiveTextArrived(:final text) => text.text,
    LiveTextEnded() => 'ended',
  };

  test('a listener busy with one text next hears the newest', () async {
    say(
      'listening\n${[for (var n = 0; n < 50; n++) text('$n')].join()}ended\n',
    );
    final heard = <String>[];
    await for (final item in LogbookReader(path).listenForLiveText(id)) {
      heard.add(describe(item));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(heard.first, 'listening');
    expect(heard.sublist(heard.length - 2), ['49', 'ended']);
    expect(heard.length, lessThan(6));
  });

  test('a paused listener still hears that the service went away', () async {
    say('listening\n${text('a')}${text('b')}');
    final heard = <String>[];
    await expectLater(() async {
      await for (final item in LogbookReader(path).listenForLiveText(id)) {
        heard.add(describe(item));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }(), throwsA(isA<ReadUnreachable>()));
    expect(heard, ['listening', 'b']);
  });

  test('cancelling a listener closes its socket', () async {
    final closed = Completer<void>();
    server.listen((socket) {
      socket.add(utf8.encode('listening\n'));
      socket.listen((_) {}, onDone: closed.complete);
    });
    await LogbookReader(path).listenForLiveText(id).first;
    await closed.future.timeout(const Duration(seconds: 5));
  });

  test('what the service never sends is broken, not guessed at', () async {
    for (final frames in [
      'entry\n',
      'listening\ntext 01\na',
      'listening\ntext -1\n',
      'listening\ntext 65537\n',
      'listening\nended\nended\n',
      'text x\n',
    ]) {
      server = await rebind(server, path);
      say(frames);
      await expectLater(
        LogbookReader(path).listenForLiveText(id).drain<void>(),
        throwsA(isA<ReadBroken>()),
        reason: frames,
      );
    }
  });

  test('an answer the service never gives is no answer', () async {
    for (final answer in ['', 'passed', 'passed\n\n', 'ok ${id.hex}\n']) {
      server = await rebind(server, path);
      unawaited(
        server.first.then((socket) async {
          await socket.drain<void>();
          socket
            ..add(utf8.encode(answer))
            ..close();
        }),
      );
      expect(
        await LogbookWriter(path).passLiveText(id, LiveText.of('a')!),
        isA<LiveTextUnanswered>(),
        reason: answer,
      );
    }
  });
}

/// A new server on [path], once [server] has stopped: each takes one
/// connection.
Future<ServerSocket> rebind(ServerSocket server, String path) async {
  await server.close();
  final file = File(path);
  if (file.existsSync()) file.deleteSync();
  return ServerSocket.bind(
    InternetAddress(path, type: InternetAddressType.unix),
    0,
  );
}
