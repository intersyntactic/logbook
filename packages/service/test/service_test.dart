import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_driver_version_check/is_driver_version_check.dart';
import 'package:is_append_only_record/is_append_only_record.dart';
import 'package:is_logbook_client/is_logbook_client.dart'
    show
        LiveTextAnswered,
        LiveTextArrived,
        LiveTextEnded,
        LiveTextHeard,
        LiveTextUnanswered,
        ListeningForLiveText,
        LogbookReader,
        LogbookWriter,
        ReadRefused,
        ReadUnreachable;
import 'package:is_logbook_service/is_logbook_service.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';
import 'package:test/test.dart';

Uint8List bytesOf(String s) => utf8.encode(s);

/// Sends [request] to the service at [socket] and returns its one-line
/// answer.
Future<String> send(File socket, String request) async {
  final s = await Socket.connect(
    InternetAddress(socket.path, type: InternetAddressType.unix),
    0,
  );
  s.add(bytesOf(request));
  await s.close();
  return (await utf8.decoder.bind(s).join()).trim();
}

/// One entry as the read socket sends it: [trajectory] is the one that owns
/// its chain, `-` when none does.
typedef Frame = ({
  String hash,
  String kind,
  String previous,
  String trajectory,
  String bytes,
});

/// A connection to the read socket that sent one request: what comes back
/// is lines, and [Frame]s for entries.
final class Reader {
  Reader._(this._socket) : _items = StreamIterator(_parse(_socket));

  final Socket _socket;
  final StreamIterator<Object> _items;

  static Future<Reader> open(File socket, String request) async {
    final s = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    s.add(bytesOf('$request\n'));
    return Reader._(s);
  }

  /// The next line or entry; null when the service has closed.
  Future<Object?> next() async =>
      await _items.moveNext().timeout(const Duration(seconds: 5))
      ? _items.current
      : null;

  Future<void> close() async => _socket.destroy();

  static Stream<Object> _parse(Stream<Uint8List> input) async* {
    var buffer = <int>[];
    await for (final chunk in input) {
      buffer.addAll(chunk);
      while (true) {
        final nl = buffer.indexOf(0x0a);
        if (nl < 0) break;
        final words = utf8.decode(buffer.sublist(0, nl)).split(' ');
        if (words.first != 'entry') {
          yield words.join(' ');
          buffer = buffer.sublist(nl + 1);
          continue;
        }
        final end = nl + 1 + int.parse(words[4]);
        if (buffer.length < end) break;
        yield (
          hash: words[1],
          kind: words[2],
          previous: words[3],
          trajectory: words[5],
          bytes: utf8.decode(buffer.sublist(nl + 1, end)),
        );
        buffer = buffer.sublist(end);
      }
    }
  }
}

/// A connection listening for live text: each line it is sent, a text as
/// `text ` and its bytes.
final class LiveListener {
  LiveListener._(this._socket) {
    _reading = _socket.listen(
      (chunk) {
        _held.addAll(chunk);
        _arrived();
      },
      onDone: () {
        _done = true;
        _arrived();
      },
    );
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _reading;
  final _held = <int>[];
  var _done = false;
  var _more = Completer<void>();

  static Future<LiveListener> open(File socket, String permission) async {
    final s = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    s.add(bytesOf('listen $permission\n'));
    return LiveListener._(s);
  }

  void _arrived() {
    _more.complete();
    _more = Completer();
  }

  void pause() => _reading.pause();
  void resume() => _reading.resume();

  /// The next frame; null when the service has closed.
  Future<String?> next() async {
    while (true) {
      final nl = _held.indexOf(0x0a);
      if (nl >= 0) {
        final line = utf8.decode(_held.sublist(0, nl));
        if (!line.startsWith('text ')) {
          _held.removeRange(0, nl + 1);
          return line;
        }
        final end = nl + 1 + int.parse(line.substring('text '.length));
        if (_held.length >= end) {
          final text = utf8.decode(_held.sublist(nl + 1, end));
          _held.removeRange(0, end);
          return 'text $text';
        }
      }
      if (_done) return null;
      await _more.future.timeout(const Duration(seconds: 5));
    }
  }

  Future<void> close() async => _socket.destroy();
}

void main() {
  final me = Process.runSync('id', ['-un']).stdout.toString().trim();
  late Directory dir;
  late File socket;
  late File readSocket;
  late LogbookService service;

  /// [table] with a line letting the user running the tests read every
  /// kind, and one letting a turn follow a turn on a chain no trajectory
  /// owns, as the service's `started` entry records it.
  String withReader(String table) =>
      '${table}reads: $me *\nextends: turn - turn\n';

  /// A service on [dir] whose sender table is [table], which the user running
  /// the tests may read all of.
  Future<LogbookService> start(String table) async => LogbookService.start(
    dir,
    SenderTable.parse(bytesOf(withReader(table))),
    socket,
    readSocket: readSocket,
  );

  /// Nothing in this process has the record in [dir] open: a second open
  /// would throw.
  void expectClosed(Directory dir) => LogbookService.openRecord(dir)!.close();

  /// The object of entry [n] (from 1), as text.
  String object(int n) {
    final raw = File('${dir.path}/entries').readAsBytesSync();
    final entry = RecordEntry.parse(
      Uint8List.sublistView(raw, (n - 1) * 96, n * 96),
    )!;
    return utf8.decode(service.record.get(entry.object)!);
  }

  /// How many entries the logbook holds.
  int count() => (service.record.check() as Intact).count;

  /// Makes every folder an object is kept in writable or not, so a write to
  /// the logbook fails or goes through.
  void setObjectsWritable(bool writable) {
    for (final folder in Directory(
      '${dir.path}/objects',
    ).listSync().whereType<Directory>()) {
      Process.runSync('chmod', [writable ? '700' : '500', folder.path]);
    }
  }

  /// The id of the logbook's last entry, which must be the `read-accepted`
  /// record of the subscription just made: the last entry a reader of every
  /// kind may see once it subscribes.
  String lastAccepted() {
    expect(object(count()), startsWith('read-accepted\n-\n'));
    return ObjectId.of(bytesOf(object(count()))).hex;
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('service_test');
    socket = File('${dir.path}.sock');
    readSocket = File('${dir.path}.read.sock');
    service = await start('$me turn witnessed\nroot decided\n');
  });
  tearDown(() async {
    await service.close();
    dir.deleteSync(recursive: true);
  });

  test('starts with an entry holding the sender table in force', () {
    expect(
      object(1),
      'started\n-\n${withReader('$me turn witnessed\nroot decided\n')}',
    );
  });

  group('kinds-each-user-may-send', () {
    test(
      'follows each started, naming it, with the uids the table found',
      () async {
        await service.close();
        final alice = UserId.parse(7001)!;
        final bob = UserId.parse(7002)!;
        service = await LogbookService.start(
          dir,
          SenderTable.parse(
            bytesOf('alice turn witnessed\nbob turn\nreads: alice *\n'),
            uidOf: (name) => switch (name) {
              'alice' => alice,
              'bob' => bob,
              _ => null,
            },
          ),
          socket,
        );
        final started = ObjectId.of(bytesOf(object(3))).hex;
        expect(object(3), startsWith('started\n'));
        expect(
          object(4),
          'kinds-each-user-may-send\n-\n'
          '$started\n7001 turn witnessed\n7002 turn\n',
        );
        final read = KindsEachUserMaySend.parse(
          bytesOf(object(4).substring('kinds-each-user-may-send\n-\n'.length)),
        )!;
        expect(read.sendersOf(Kind.parse('turn')!), {alice, bob});
        expect(read.sendersOf(Kind.parse('witnessed')!), {alice});
      },
    );

    test('no sender may write one, and no table may let one', () async {
      expect(
        await send(socket, 'kinds-each-user-may-send\n-\nforged'),
        startsWith('refused'),
      );
      expect(count(), 2);
      expect(
        () => SenderTable.parse(bytesOf('$me kinds-each-user-may-send\n')),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('only the service writes kinds-each-user-may-send'),
          ),
        ),
      );
    });

    test('one whose bytes are lost is kept again at the next start', () async {
      final kinds = ObjectId.of(bytesOf(object(2))).hex;
      final lost = File(
        '${dir.path}/objects/${kinds.substring(0, 2)}/${kinds.substring(2)}',
      );
      final bytes = lost.readAsBytesSync();
      await service.close();
      lost.deleteSync();
      service = await start('$me turn witnessed\nroot decided\n');
      expect(lost.readAsBytesSync(), bytes);
      // Only the new start's two entries were added.
      expect(count(), 4);
      expect(object(4), startsWith('kinds-each-user-may-send\n'));
    });
  });

  test('adds what a sender may write, exactly as sent', () async {
    final answer = await send(socket, 'turn\n-\nhello');
    // The id is the sha256 of the bytes sent, which the sender can compute.
    expect(answer, 'ok ${ObjectId.of(bytesOf('turn\n-\nhello')).hex}');
    expect(object(3), 'turn\n-\nhello');
  });

  group('duplicates', () {
    test('refuses bytes the logbook already holds, naming them', () async {
      final a = (await send(socket, 'turn\n-\nsame')).substring(3);
      expect(await send(socket, 'turn\n-\nsame'), 'refused duplicate $a');
      expect((service.record.check() as Intact).count, 3);
    });

    test(
      'a resend of an entry that got in is a duplicate, not a fork',
      () async {
        final a = (await send(socket, 'turn\n-\na')).substring(3);
        final b = (await send(socket, 'turn\n$a\nb')).substring(3);
        await send(socket, 'turn\n$b\nc');
        expect(await send(socket, 'turn\n$a\nb'), 'refused duplicate $b');
      },
    );

    test('each start names the last, so a restart is never one', () async {
      for (var i = 0; i < 2; i++) {
        await service.close();
        service = await start('$me turn witnessed\nroot decided\n');
      }
      // Each start is a started and its kinds-each-user-may-send.
      final first = ObjectId.of(bytesOf(object(1))).hex;
      final second = ObjectId.of(bytesOf(object(3))).hex;
      expect(
        object(3),
        'started\n$first\n${withReader('$me turn witnessed\nroot decided\n')}',
      );
      expect(object(5), startsWith('started\n$second\n'));
    });
  });

  test('refuses a kind its sender may not write, and adds nothing', () async {
    expect(await send(socket, 'decided\n-\nnot mine'), startsWith('refused'));
    expect(await send(socket, 'started\n-\nnot mine'), startsWith('refused'));
    expect((service.record.check() as Intact).count, 2);
  });

  test('refuses a sender not in the table', () async {
    await service.close();
    service = await start('root turn\n');
    expect(await send(socket, 'turn\n-\nhello'), startsWith('refused'));
    expect((service.record.check() as Intact).count, 4);
  });

  test('refuses a request with no header', () async {
    expect(await send(socket, 'just bytes'), startsWith('refused'));
    expect(await send(socket, 'turn\nnot-a-hash\nx'), startsWith('refused'));
  });

  test('close ends a write it is still reading, unanswered', () async {
    final accepted = Completer<void>();
    await service.close();
    service = await LogbookService.start(
      dir,
      SenderTable.parse(bytesOf('5001 turn\n')),
      socket,
      readSocket: readSocket,
      // Read once the service holds the connection, so close comes after.
      socketUserReader: SocketUserReader(
        kernel: Kernel.linux,
        readOption: (_, _) {
          if (!accepted.isCompleted) accepted.complete();
          return Uint8List(12)
            ..buffer.asByteData().setUint32(4, 5001, Endian.host);
        },
        overflowUid: () => 65534,
      ),
    );
    final client = await Socket.connect(
      InternetAddress(socket.path, type: InternetAddressType.unix),
      0,
    );
    // Linux resets the connection the service ends, macOS closes it: either
    // is no answer. Both are listened for before close, so neither is lost.
    final answer = utf8.decoder.bind(client).join().catchError((_) => '');
    final ended = client.done.then<void>((_) {}, onError: (_) {});
    client.add(bytesOf('turn\n-\nsent after close'));
    await accepted.future;
    await service.close();
    await client.close().then<void>((_) {}, onError: (_) {});
    await ended;
    expect(await answer, isEmpty);
    expect(File('${dir.path}/entries').lengthSync() ~/ 96, 4);
  });

  group('the read socket', () {
    String ok(String answer) => answer.substring('ok '.length);

    test('subscribes to a kind from the start, then as entries come', () async {
      final a = ok(await send(socket, 'turn\n-\na'));
      ok(await send(socket, 'witnessed\n-\nw'));
      final reader = await Reader.open(readSocket, 'subscribe turn from start');
      expect(await reader.next(), (
        hash: a,
        kind: 'turn',
        previous: '-',
        trajectory: '-',
        bytes: 'turn\n-\na',
      ));
      // Where the backlog ends: the last entry it may see, of whatever kind,
      // which for a reader of every kind is its own subscription's record.
      expect(await reader.next(), 'caught-up ${lastAccepted()}');
      // The hash it reads back is the one the write answered with.
      final b = ok(await send(socket, 'turn\n$a\nb'));
      expect(await reader.next(), (
        hash: b,
        kind: 'turn',
        previous: a,
        trajectory: '-',
        bytes: 'turn\n$a\nb',
      ));
      await reader.close();
    });

    test('starts after the entry it is given', () async {
      final w1 = ok(await send(socket, 'witnessed\n-\nw1'));
      final w2 = ok(await send(socket, 'witnessed\n-\nw2'));
      final reader = await Reader.open(
        readSocket,
        'subscribe witnessed from $w1',
      );
      expect(((await reader.next())! as Frame).hash, w2);
      expect(await reader.next(), 'caught-up ${lastAccepted()}');
      await reader.close();
    });

    test('says it is caught up even when nothing came before', () async {
      final reader = await Reader.open(readSocket, 'subscribe turn from start');
      expect(await reader.next(), 'caught-up ${lastAccepted()}');
      final a = ok(await send(socket, 'turn\n-\na'));
      expect(((await reader.next())! as Frame).hash, a);
      await reader.close();
    });

    test('subscribes to several kinds, or every kind with *', () async {
      await send(socket, 'turn\n-\nt');
      await send(socket, 'witnessed\n-\nw');
      var reader = await Reader.open(readSocket, 'subscribe *  from start');
      expect(await reader.next(), 'refused not-a-request');
      reader = await Reader.open(readSocket, 'subscribe * from start');
      expect(((await reader.next())! as Frame).kind, 'started');
      await reader.close();
      reader = await Reader.open(
        readSocket,
        'subscribe witnessed,turn from start',
      );
      expect(((await reader.next())! as Frame).kind, 'turn');
      expect(((await reader.next())! as Frame).kind, 'witnessed');
      await reader.close();
    });

    test("answers a chain's tip", () async {
      final a = ok(await send(socket, 'turn\n-\na'));
      final b = ok(await send(socket, 'turn\n$a\nb'));
      expect(await (await Reader.open(readSocket, 'tip $a')).next(), 'tip $b');
      final unknown = ObjectId.of(bytesOf('nothing')).hex;
      expect(
        await (await Reader.open(readSocket, 'tip $unknown')).next(),
        'refused unknown $unknown',
      );
    });

    test('refuses an unknown starting point', () async {
      final unknown = ObjectId.of(bytesOf('nothing')).hex;
      final reader = await Reader.open(
        readSocket,
        'subscribe turn from $unknown',
      );
      expect(await reader.next(), 'refused unknown $unknown');
      expect(await reader.next(), isNull);
    });

    test('takes only the subscribe request, read strictly', () async {
      for (final old in [
        'follow turn -',
        'subscribe turn -',
        'subscribe turn from -',
        'subscribe turn start',
        'subscribe turn after start',
        'subscribe turn from start trajectory',
        'subscribe turn from start with-trajectory',
      ]) {
        final reader = await Reader.open(readSocket, old);
        expect(await reader.next(), 'refused not-a-request', reason: old);
        await reader.close();
      }
    });

    test('cannot write: a write request is refused, and adds only the record '
        'of its refusal', () async {
      final reader = await Reader.open(readSocket, 'turn\n-\nsneaked in');
      expect(await reader.next(), 'refused not-a-request');
      expect(count(), 3);
      expect(object(3), startsWith('read-refused\n-\n'));
      expect(object(3), contains('"refused":"not-a-request"'));
    });

    test('ends a subscription with failed when an entry it is owed cannot be '
        'read, rather than skip it', () async {
      final a = ok(await send(socket, 'turn\n-\na'));
      final object = File(
        '${dir.path}/objects/${a.substring(0, 2)}/${a.substring(2)}',
      );
      Process.runSync('chmod', ['000', object.path]);
      addTearDown(() => Process.runSync('chmod', ['644', object.path]));
      final reader = await Reader.open(readSocket, 'subscribe turn from start');
      expect(await reader.next(), startsWith('failed '));
      expect(await reader.next(), isNull);
    });

    test(
      'ends a subscription with failed unreadable when an entry it is owed '
      'lost its bytes since the service read them, never skipping it',
      () async {
        final a = ok(await send(socket, 'turn\n-\na'));
        final b = ok(await send(socket, 'turn\n-\nb'));
        File objectOf(String id) => File(
          '${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}',
        );
        objectOf(a).deleteSync();
        objectOf(b).writeAsStringSync('turn\n-\nnot b');
        var reader = await Reader.open(readSocket, 'subscribe turn from start');
        expect(await reader.next(), 'failed unreadable $a missing');
        expect(await reader.next(), isNull);
        reader = await Reader.open(readSocket, 'subscribe turn from $a');
        expect(await reader.next(), 'failed unreadable $b corrupt');
        expect(await reader.next(), isNull);
      },
    );

    test(
      'a request longer than 4096 bytes is no request, however it ends',
      () async {
        // A valid request in its first 4097 bytes, and more after.
        const head = 'subscribe ', tail = ' from start';
        final longKind = 'k' * (4097 - head.length - tail.length);
        for (final request in [
          'subscribe * from start${' ' * 5000}',
          '${'x' * (300 << 10)}\nsubscribe * from start',
          '$head$longKind$tail${' more' * 10}',
        ]) {
          final reader = await Reader.open(readSocket, request);
          expect(await reader.next(), 'refused not-a-request');
          await reader.close();
        }
      },
    );

    test('a closing service ends its subscribers', () async {
      final reader = await Reader.open(readSocket, 'subscribe turn from start');
      expect(await reader.next(), startsWith('caught-up '));
      await send(socket, 'turn\n-\na');
      expect(await reader.next(), isA<Frame>());
      await service.close();
      expect(await reader.next(), isNull);
      service = await start('$me turn\n');
    });

    var written = 0;

    /// Writes [n] `turn` entries of about 32 KiB each, each unlike any
    /// written before, returning their ids.
    Future<List<String>> writeTurns(int n) async => [
      for (var i = 0; i < n; i++)
        ok(await send(socket, 'turn\n-\n${written++} ${'x' * (32 << 10)}')),
    ];

    test('a backlog of many batches comes whole and in order', () async {
      final turns = await writeTurns(20);
      final reader = await Reader.open(readSocket, 'subscribe turn from start');
      for (final turn in turns) {
        expect(((await reader.next())! as Frame).hash, turn);
      }
      expect(await reader.next(), 'caught-up ${lastAccepted()}');
      await reader.close();
    });

    test('a reader that stops reading holds up no other, '
        'and gets everything once it reads again', () async {
      final started = ObjectId.of(bytesOf(object(1))).hex;
      final kindsEachUserMaySend = ObjectId.of(bytesOf(object(2))).hex;
      // Nothing reads this one until every entry is written: once the kernel's
      // buffer is full, its batches wait in the service.
      final stalled = await Reader.open(readSocket, 'subscribe * from start');
      // Read one entry, so its subscription is recorded before the next one.
      expect(((await stalled.next())! as Frame).hash, started);
      final stalledRecord = lastAccepted();
      final live = await Reader.open(readSocket, 'subscribe turn from start');
      expect(await live.next(), 'caught-up ${lastAccepted()}');
      final liveRecord = lastAccepted();
      final turns = <String>[];
      for (var i = 0; i < 200; i++) {
        turns.addAll(await writeTurns(1));
        expect(((await live.next())! as Frame).hash, turns.last);
      }
      expect(((await stalled.next())! as Frame).hash, kindsEachUserMaySend);
      expect(((await stalled.next())! as Frame).hash, stalledRecord);
      expect(await stalled.next(), 'caught-up $stalledRecord');
      expect(((await stalled.next())! as Frame).hash, liveRecord);
      for (final turn in turns) {
        expect(((await stalled.next())! as Frame).hash, turn);
      }
      await stalled.close();
      await live.close();
    });
  });

  group('get', () {
    String ok(String answer) => answer.substring('ok '.length);

    /// The file holding the bytes of entry [id].
    File objectOf(String id) =>
        File('${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}');

    /// Asks the read socket for entry [hash], keeping its own side open,
    /// and returns the first line and the bytes after it.
    Future<({List<String> line, Uint8List rest})> get(String hash) async {
      final s = await Socket.connect(
        InternetAddress(readSocket.path, type: InternetAddressType.unix),
        0,
      );
      s.add(bytesOf('get $hash\n'));
      final all = BytesBuilder();
      await s.forEach(all.add).timeout(const Duration(seconds: 5));
      s.destroy();
      final bytes = all.takeBytes();
      final nl = bytes.indexOf(0x0a);
      return (
        line: utf8.decode(bytes.sublist(0, nl)).split(' '),
        rest: Uint8List.sublistView(bytes, nl + 1),
      );
    }

    Uint8List unhex(String hex) => Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);

    test(
      'answers an entry with its bytes, and its 96 bytes, which check',
      () async {
        final a = ok(await send(socket, 'turn\n-\na'));
        final b = ok(await send(socket, 'turn\n$a\nb'));
        final got = await get(b);
        expect(got.line.sublist(0, 6), [
          'entry',
          b,
          'turn',
          a,
          '${'turn\n$a\nb'.length}',
          '-',
        ]);
        expect(utf8.decode(got.rest), 'turn\n$a\nb');
        // The bytes prove themselves; the 96 bytes name them as their object.
        expect(ObjectId.of(got.rest).hex, b);
        expect(RecordEntry.parse(unhex(got.line[6]))!.object.hex, b);
      },
    );

    test('says none for an entry the logbook does not hold', () async {
      final unknown = ObjectId.of(bytesOf('nothing')).hex;
      expect((await get(unknown)).line, ['none', unknown]);
    });

    test('says unreadable, not none, when the object is gone', () async {
      final a = ok(await send(socket, 'turn\n-\na'));
      objectOf(a).deleteSync();
      expect((await get(a)).line, ['unreadable', a, 'missing']);
      // Read back from the logbook on a restart, it was still recorded.
      await service.close();
      service = await start('$me turn\n');
      expect((await get(a)).line, ['unreadable', a, 'missing']);
    });

    test('says unreadable when the object no longer holds its bytes', () async {
      final a = ok(await send(socket, 'turn\n-\na'));
      objectOf(a).writeAsStringSync('turn\n-\nchanged');
      expect((await get(a)).line, ['unreadable', a, 'corrupt']);
      await service.close();
      service = await start('$me turn\n');
      expect((await get(a)).line, ['unreadable', a, 'corrupt']);
    });

    test(
      'finds an entry written without a header, and what came after',
      () async {
        // Not through the service: it reads the logbook back to catch up.
        service.record.add(bytesOf('no header'));
        final plain = ObjectId.of(bytesOf('no header')).hex;
        final a = ok(await send(socket, 'turn\n-\na'));
        final got = await get(plain);
        expect(got.line.sublist(0, 5), ['entry', plain, '-', '-', '9']);
        expect(utf8.decode(got.rest), 'no header');
        expect((await get(a)).line.sublist(0, 3), ['entry', a, 'turn']);
      },
    );

    test('refuses a hash that is not one', () async {
      expect((await get('xyz')).line, ['refused', 'not-a-request']);
    });
  });

  group('the tip check', () {
    test('appends only to a tip; a refusal names the tip', () async {
      final a = (await send(socket, 'turn\n-\na')).substring(3);
      final b = (await send(socket, 'turn\n$a\nb')).substring(3);
      expect(await send(socket, 'turn\n$a\nfork'), 'refused not-tip $b');
      expect(await send(socket, 'turn\n$b\nc'), startsWith('ok '));
      expect((service.record.check() as Intact).count, 5);
    });

    test('chains are separate: each "-" starts one', () async {
      final a = (await send(socket, 'turn\n-\na')).substring(3);
      final x = (await send(socket, 'turn\n-\nx')).substring(3);
      expect(await send(socket, 'turn\n$a\nb'), startsWith('ok '));
      expect(await send(socket, 'turn\n$x\ny'), startsWith('ok '));
    });

    test('refuses an entry it does not know', () async {
      final unknown = ObjectId.of(bytesOf('nothing here')).hex;
      expect(
        await send(socket, 'turn\n$unknown\nx'),
        'refused unknown $unknown',
      );
    });

    test('a restart reads the chains back, and starts again', () async {
      final a = (await send(socket, 'turn\n-\na')).substring(3);
      final b = (await send(socket, 'turn\n$a\nb')).substring(3);
      await service.close();
      service = await start('$me turn\n');
      final first = ObjectId.of(bytesOf(object(1))).hex;
      expect(object(5), 'started\n$first\n${withReader('$me turn\n')}');
      expect(await send(socket, 'turn\n$a\nfork'), 'refused not-tip $b');
      expect(await send(socket, 'turn\n$b\nc'), startsWith('ok '));
    });
  });

  group('chain ownership', () {
    final myUid = int.parse(
      Process.runSync('id', ['-u']).stdout.toString().trim(),
    );
    final trajectory1 = 'a1' * 32,
        trajectory2 = 'a2' * 32,
        trajectory3 = 'a3' * 32;
    final mission1 = 'b1' * 32, mission2 = 'b2' * 32;
    // The docking station's decisions chain: each closing entry follows the
    // last decision (a turn, here), and the first may be a root.
    const table =
        'attaching: reply-chunk\n'
        'extends: mission-ended - mission-ended trajectory-closed turn\n'
        'extends: trajectory-closed - mission-ended trajectory-closed turn\n';

    String ok(String answer) {
      expect(answer, startsWith('ok '));
      return answer.substring('ok '.length);
    }

    String usersAssigned(
      String trajectory,
      String mission,
      String loop,
      String suit,
    ) =>
        'users-assigned-to-trajectory\n-\n{"trajectory":"$trajectory","mission":"$mission",'
        '"loopUser":"$loop","suit":"$suit"}';

    /// The docking station's decisions chain: each decision,
    /// `mission-ended` among them, follows the last one.
    String? decided;

    /// Ends [mission] as the docking station does, on its decisions chain.
    Future<String> end(String mission, {String? body}) async {
      body ??= '{"event":"${'e0' * 32}","by":"person","mission":"$mission"}';
      final answer = await send(
        socket,
        'mission-ended\n${decided ?? '-'}\n$body',
      );
      if (answer.startsWith('ok ')) decided = answer.substring('ok '.length);
      return answer;
    }

    /// Closes [trajectory] as the docking station does, on its decisions
    /// chain.
    Future<String> close(String trajectory, {String? body}) async {
      body ??=
          '{"event":"${'e0' * 32}","by":"rules","trajectory":"$trajectory",'
          '"mission":"$mission1","reading":{}}';
      final answer = await send(
        socket,
        'trajectory-closed\n${decided ?? '-'}\n$body',
      );
      if (answer.startsWith('ok ')) decided = answer.substring('ok '.length);
      return answer;
    }

    setUp(() async {
      decided = null;
      await service.close();
      service = await start(
        '$me users-assigned-to-trajectory mission-ended trajectory-closed reply-chunk turn proposed\n$table',
      );
    });

    test(
      'users-assigned-to-trajectory roots a chain only its loop user extends',
      () async {
        final mine = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final t = ok(await send(socket, 'turn\n$mine\nmy turn'));
        expect(await send(socket, 'proposed\n$t\nx'), startsWith('ok '));
        final theirs = ok(
          await send(
            socket,
            usersAssigned(trajectory2, mission1, '9002', '9003'),
          ),
        );
        expect(await send(socket, 'turn\n$theirs\nx'), 'refused not-owner');
      },
    );

    test('the loop user, given as a uid, is the same user', () async {
      final a = ok(
        await send(
          socket,
          usersAssigned(trajectory1, mission1, '$myUid', '9001'),
        ),
      );
      expect(await send(socket, 'turn\n$a\nx'), startsWith('ok '));
    });

    test('reads users-assigned-to-trajectory strictly', () async {
      final good = usersAssigned(trajectory1, mission1, '9001', '9002');
      for (final bad in [
        good.replaceFirst('}', ',"extra":1}'),
        good.replaceFirst('}', ',"suit":"9003"}'),
        good.replaceFirst('"suit"', '"missionUser"'),
        good.replaceFirst(trajectory1, trajectory1.toUpperCase()),
        good.replaceFirst(mission1, 'b1'),
        good.replaceFirst('"9001"', '9001'),
        good.replaceFirst('"9001"', '"-n"'),
        good.replaceFirst('{', '['),
      ]) {
        expect(
          await send(socket, bad),
          'refused users-assigned-body',
          reason: bad,
        );
      }
      expect(await send(socket, good), startsWith('ok '));
    });

    test(
      'users-assigned-to-trajectory starts a chain, never extends one',
      () async {
        final t = ok(await send(socket, 'turn\n-\nt'));
        final body = usersAssigned(trajectory1, mission1, '9001', '9002');
        expect(
          await send(socket, body.replaceFirst('\n-\n', '\n$t\n')),
          'refused users-assigned-not-root',
        );
      },
    );

    group('one-user:', () {
      const sends =
          'users-assigned-to-trajectory mission-ended trajectory-closed turn';

      test('lets every trajectory be that one user\'s, as loop user and '
          'suit, and the started entry says so', () async {
        await service.close();
        service = await start('$me $sends\none-user: $me\n');
        expect(
          object(count() - 1),
          allOf(startsWith('started\n'), contains('one-user: $me\n')),
        );
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, me)),
        );
        // A second open trajectory, the same user named by its uid.
        final b = ok(
          await send(
            socket,
            usersAssigned(trajectory2, mission1, me, '$myUid'),
          ),
        );
        final t = ok(await send(socket, 'turn\n$a\nx'));
        final u = ok(await send(socket, 'turn\n$b\ny'));
        // A restart reads both back and keeps accepting: neither the open
        // trajectories nor their shared user stop a third.
        await service.close();
        service = await start('$me $sends\none-user: $me\n');
        ok(await send(socket, 'turn\n$u\ny2'));
        ok(await send(socket, usersAssigned(trajectory3, mission2, me, me)));
        // Ending a mission still closes its chains.
        ok(await end(mission1));
        expect(
          await send(socket, 'turn\n$t\nz'),
          'refused mission-ended $mission1',
        );
      });

      test('refuses a trajectory naming any other user', () async {
        await service.close();
        service = await start('$me $sends\none-user: $me\n');
        expect(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
          'refused not-one-user 9001',
        );
        expect(
          await send(socket, usersAssigned(trajectory1, mission1, '9001', me)),
          'refused not-one-user 9001',
        );
        expect(
          await send(
            socket,
            usersAssigned(trajectory1, mission1, '9001', '9002'),
          ),
          'refused not-one-user 9001',
        );
      });

      test('looks its user up as it looks up an assignment\'s, not with the '
          'table\'s lookup', () async {
        await service.close();
        final mine = UserId.parse(myUid)!;
        service = await LogbookService.start(
          dir,
          SenderTable.parse(
            bytesOf('$me $sends\none-user: solo\n'),
            // The table's lookup only checks the user exists.
            uidOf: (name) => name == 'solo' ? UserId.parse(5005) : mine,
          ),
          socket,
          readSocket: readSocket,
          uidOf: (name) => name == 'solo' ? mine : null,
        );
        final a = ok(
          await send(
            socket,
            usersAssigned(trajectory1, mission1, 'solo', 'solo'),
          ),
        );
        ok(await send(socket, 'turn\n$a\nx'));
      });

      test('still keeps apart an open trajectory assigned before the line, '
          'until it closes', () async {
        await service.close();
        service = await start('$me $sends\n');
        ok(
          await send(socket, usersAssigned(trajectory1, mission1, '9001', me)),
        );
        await service.close();
        service = await start('$me $sends\none-user: $me\n');
        expect(
          await send(socket, usersAssigned(trajectory2, mission1, me, me)),
          'refused in-use $me',
        );
        ok(await close(trajectory1));
        ok(await send(socket, usersAssigned(trajectory2, mission1, me, me)));
      });

      test(
        'without it, one user for both roles is refused, as before',
        () async {
          expect(
            await send(socket, usersAssigned(trajectory1, mission1, me, me)),
            'refused in-use $me',
          );
        },
      );

      test('names exactly one user, once', () {
        for (final (bad, why) in [
          ('one-user:\n', 'one-user: names one user'),
          ('one-user: 5001 5002\n', 'one-user: names one user'),
          ('one-user: 5001\none-user: 5001\n', 'one-user: given twice'),
          ('one-user: nobody-here\n', 'no user nobody-here'),
        ]) {
          expect(
            () => SenderTable.parse(
              bytesOf(bad),
              uidOf: (name) => switch (int.tryParse(name)) {
                final n? => UserId.parse(n),
                null => null,
              },
            ),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains(why),
              ),
            ),
            reason: bad,
          );
        }
      });
    });

    test('finds users through the uidOf it is given', () async {
      await service.close();
      final uids = {
        'loop-1': UserId.parse(myUid)!,
        'suit-1': UserId.parse(5001)!,
      };
      service = await LogbookService.start(
        dir,
        SenderTable.parse(bytesOf('$me users-assigned-to-trajectory turn\n')),
        socket,
        readSocket: readSocket,
        uidOf: (user) => uids[user],
      );
      final a = ok(
        await send(
          socket,
          usersAssigned(trajectory1, mission1, 'loop-1', 'suit-1'),
        ),
      );
      expect(await send(socket, 'turn\n$a\nx'), startsWith('ok '));
      expect(
        await send(
          socket,
          usersAssigned(trajectory2, mission1, 'loop-2', 'suit-1'),
        ),
        'refused no-user loop-2',
      );
    });

    group('users-assigned-uids', () {
      /// A service whose uidOf finds [uids].
      Future<LogbookService> startFinding(Map<String, int> uids) async {
        await service.close();
        return LogbookService.start(
          dir,
          SenderTable.parse(
            bytesOf('$me users-assigned-to-trajectory turn mission-ended\n'),
          ),
          socket,
          readSocket: readSocket,
          uidOf: (user) => switch (uids[user]) {
            final n? => UserId.parse(n),
            null => null,
          },
        );
      }

      /// Every entry in the logbook, as text.
      List<String> objects() {
        final n = File('${dir.path}/entries').lengthSync() ~/ 96;
        return [for (var i = 1; i <= n; i++) object(i)];
      }

      List<String> uidsEntries() => objects()
          .where((o) => o.startsWith('users-assigned-uids\n'))
          .toList();

      String uidsBody(String assignment, int loop, int suit) =>
          'users-assigned-uids\n-\n'
          '{"assignment":"$assignment","loopUser":$loop,"suit":$suit}';

      test('follows each accepted assignment, as its own root', () async {
        service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
        final a = ok(
          await send(
            socket,
            usersAssigned(trajectory1, mission1, 'loop-1', 'suit-1'),
          ),
        );
        final all = objects();
        expect(all.last, uidsBody(a, myUid, 5001));
        expect(all[all.length - 2], startsWith('users-assigned-to-trajectory'));
        // Its chain is untouched: the assignment is still the tip.
        expect(await send(socket, 'turn\n$a\nx'), startsWith('ok '));
      });

      test(
        'a restart keeps the uids an assignment was accepted with',
        () async {
          service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
          final a = ok(
            await send(
              socket,
              usersAssigned(trajectory1, mission1, 'loop-1', 'suit-1'),
            ),
          );
          // loop-1 is renumbered, and suit-1 removed.
          service = await startFinding({'loop-1': 6001});
          expect(await send(socket, 'turn\n$a\nx'), startsWith('ok '));
          expect(uidsEntries(), hasLength(1));
        },
      );

      test(
        'an open trajectory assigned without one gets one at the next start',
        () async {
          await service.close();
          final logbook = LogbookService.openRecord(dir)!;
          final open = bytesOf(
            usersAssigned(trajectory1, mission1, 'loop-1', 'suit-1'),
          );
          final closed = bytesOf(
            usersAssigned(trajectory2, mission2, 'loop-2', 'suit-2'),
          );
          logbook
            ..addEntry(open)
            ..addEntry(closed)
            ..addEntry(
              bytesOf(
                'mission-ended\n-\n{"event":"${'e0' * 32}","by":"person",'
                '"mission":"$mission2"}',
              ),
            )
            ..close();
          service = await startFinding({
            'loop-1': myUid,
            'suit-1': 5001,
            'loop-2': 5002,
            'suit-2': 5003,
          });
          expect(uidsEntries(), [uidsBody(ObjectId.of(open).hex, myUid, 5001)]);
          service = await startFinding({'loop-1': 6001});
          expect(
            await send(socket, 'turn\n${ObjectId.of(open).hex}\nx'),
            startsWith('ok '),
          );
          expect(uidsEntries(), hasLength(1));
        },
      );

      test(
        'one whose bytes are lost is kept again at the next start',
        () async {
          service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
          final a = ok(
            await send(
              socket,
              usersAssigned(trajectory1, mission1, 'loop-1', 'suit-1'),
            ),
          );
          final uids = ObjectId.of(bytesOf(uidsBody(a, myUid, 5001))).hex;
          File(
            '${dir.path}/objects/${uids.substring(0, 2)}/${uids.substring(2)}',
          ).deleteSync();
          final entries = File('${dir.path}/entries').lengthSync();
          service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
          expect(uidsEntries(), [uidsBody(a, myUid, 5001)]);
          // Only the new start's two entries were added: the lost entry was
          // kept, not added twice.
          expect(File('${dir.path}/entries').lengthSync(), entries + 2 * 96);
          expect(await send(socket, 'turn\n$a\nx'), startsWith('ok '));
        },
      );

      test('the first for an assignment holds', () async {
        service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
        final a = ok(
          await send(
            socket,
            usersAssigned(trajectory1, mission1, 'loop-1', 'suit-1'),
          ),
        );
        await service.close();
        // Something with the logbook's own access adds a second one.
        LogbookService.openRecord(dir)!
          ..addEntry(bytesOf(uidsBody(a, 6001, 5001)))
          ..close();
        service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
        expect(await send(socket, 'turn\n$a\nx'), startsWith('ok '));
      });

      test('no sender may send one', () async {
        service = await startFinding({'loop-1': myUid, 'suit-1': 5001});
        expect(
          await send(socket, uidsBody('c1' * 32, myUid, 5001)),
          'refused kind users-assigned-uids for user $myUid',
        );
      });
    });

    test('a user it cannot find is refused, not skipped', () async {
      expect(
        await send(
          socket,
          usersAssigned(trajectory1, mission1, 'no-such-user-xq', '1'),
        ),
        'refused no-user no-such-user-xq',
      );
      expect(
        await send(
          socket,
          usersAssigned(trajectory1, mission1, '9001', 'no-such-user-xq'),
        ),
        'refused no-user no-such-user-xq',
      );
      // The overflow uid names no one user, so it can be no one's suit.
      expect(
        await send(socket, usersAssigned(trajectory1, mission1, me, '65534')),
        'refused no-user 65534',
      );
    });

    test('a trajectory is assigned once, ever', () async {
      ok(
        await send(
          socket,
          usersAssigned(trajectory1, mission1, '9001', '9002'),
        ),
      );
      expect(
        await send(
          socket,
          usersAssigned(trajectory1, mission2, '9003', '9004'),
        ),
        'refused users-assigned-again $trajectory1',
      );
      ok(await end(mission1));
      expect(
        await send(
          socket,
          usersAssigned(trajectory1, mission2, '9003', '9004'),
        ),
        'refused users-assigned-again $trajectory1',
      );
    });

    test('an open trajectory holds its users, in any mission', () async {
      ok(
        await send(
          socket,
          usersAssigned(trajectory1, mission1, '9001', '9002'),
        ),
      );
      // The loop user, or the suit, of an open trajectory: in its own mission or
      // another, and as either user.
      for (final (mission, loop, suit, inUse) in [
        (mission1, '9001', '9005', '9001'),
        (mission2, '9005', '9002', '9002'),
        (mission2, '9002', '9005', '9002'),
        (mission2, '9005', '9001', '9001'),
        (mission2, '9005', '9005', '9005'),
      ]) {
        expect(
          await send(socket, usersAssigned(trajectory2, mission, loop, suit)),
          'refused in-use $inUse',
        );
      }
      ok(
        await send(
          socket,
          usersAssigned(trajectory2, mission2, '9003', '9004'),
        ),
      );
    });

    test(
      'mission-ended closes every chain of its mission, and frees its users',
      () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final b = ok(
          await send(
            socket,
            usersAssigned(trajectory2, mission1, '9002', '9003'),
          ),
        );
        final c = ok(
          await send(
            socket,
            usersAssigned(trajectory3, mission2, '9004', '9005'),
          ),
        );
        final t = ok(await send(socket, 'turn\n$a\nt'));
        ok(await end(mission1));
        expect(
          await send(socket, 'turn\n$t\nx'),
          'refused mission-ended $mission1',
        );
        // b's chain is 9002's: a sender that does not own it is not told
        // its mission, ended or not.
        expect(await send(socket, 'turn\n$b\nx'), 'refused not-owner');
        expect(await send(socket, 'turn\n$c\nx'), 'refused not-owner');
        // Ended twice changes nothing.
        ok(await end(mission1));
        // Its users are free for a trajectory of another mission.
        ok(
          await send(
            socket,
            usersAssigned('a4' * 32, mission2, '9001', '9002'),
          ),
        );
      },
    );

    test(
      'reads the mission of mission-ended strictly, and only that',
      () async {
        for (final bad in [
          '{}',
          '{"mission":"${mission1.toUpperCase()}"}',
          '{"mission":"b1"}',
          '{"mission":1}',
          '{"mission":"$mission1","mission":"$mission2"}',
          '["mission"]',
          'not json',
        ]) {
          expect(await end(mission1, body: bad), 'refused mission-ended-body');
        }
        // The rest of the body is the docking station's to read, even with a
        // character a JSON string may not hold.
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        ok(
          await end(
            mission1,
            body: '{"mission":"$mission1","new":[1],"reason":"\\uffff"}',
          ),
        );
        expect(
          await send(socket, 'turn\n$a\nx'),
          'refused mission-ended $mission1',
        );
      },
    );

    test('mission-ended takes the tip check like any entry', () async {
      ok(await end(mission1));
      final first = decided!;
      ok(await end(mission2));
      expect(
        await send(socket, 'mission-ended\n$first\n{"mission":"$mission1"}'),
        'refused not-tip $decided',
      );
    });

    group('a hole that may have closed a trajectory', () {
      /// Deletes the bytes of entry [id], so a restart reads it as a hole.
      void lose(String id) =>
          File('${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}')
              .deleteSync();

      Future<void> restart() async {
        await service.close();
        service = await start(
          '$me users-assigned-to-trajectory mission-ended trajectory-closed reply-chunk turn proposed\n$table',
        );
      }

      for (final (what, ending, refusal) in [
        (
          'its close',
          'trajectory-closed\n-\n{"event":"${'e0' * 32}","by":"rules",'
              '"trajectory":"$trajectory1","mission":"$mission1","reading":{}}',
          'refused trajectory-closed $trajectory1',
        ),
        (
          'its mission\'s end',
          'mission-ended\n-\n{"event":"${'e0' * 32}","by":"person",'
              '"mission":"$mission1"}',
          'refused mission-ended $mission1',
        ),
      ]) {
        test(
          'holds a new attached chain while the lost entry may be $what',
          () async {
            final a = ok(
              await send(
                socket,
                usersAssigned(trajectory1, mission1, me, '9001'),
              ),
            );
            final t = ok(await send(socket, 'turn\n$a\nt'));
            final lost = ok(await send(socket, ending));
            lose(lost);
            await restart();
            expect(
              await send(socket, 'reply-chunk\n-\n$a\nx'),
              'refused hole $lost',
            );
            expect(await send(socket, 'turn\n$t\nx'), 'refused hole $lost');
            // Its bytes again: what it ended is ended.
            expect(await send(socket, ending), 'ok $lost');
            expect(await send(socket, 'reply-chunk\n-\n$a\nx'), refusal);
          },
        );
      }

      test('holds an assignment whose starting entries are not held while any hole may be a close', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final t = ok(await send(socket, 'turn\n$a\nt'));
        lose(t);
        await restart();
        final assign = usersAssigned(trajectory2, mission2, '9002', '9003');
        expect(await send(socket, assign), 'refused hole $t');
        expect(await send(socket, 'turn\n$a\nt'), 'ok $t');
        expect(await send(socket, assign), startsWith('ok '));
      });

      /// Ends a mission no test assigns a trajectory in: an entry that is
      /// neither a close nor an end of anything a test asks about.
      String unrelated(String tag) =>
          'mission-ended\n-\n{"event":"${'e0' * 32}","by":"person",'
          '"mission":"${tag * 32}"}';

      test('an entry the trajectory wrote after a hole shows it is not its '
          'close', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final h = ok(await send(socket, unrelated('c1')));
        ok(await send(socket, 'turn\n$a\nafter the hole'));
        lose(h);
        await restart();
        expect(await send(socket, 'reply-chunk\n-\n$a\nx'), startsWith('ok '));
      });

      test('an assignment is held only by a hole after the entry that '
          'started its trajectory or mission', () async {
        final before = ok(await send(socket, unrelated('c1')));
        // Stands in for the docking station's admission: its id names both.
        final started = ok(await send(socket, unrelated('c2')));
        final after = ok(await send(socket, unrelated('c3')));
        lose(before);
        lose(after);
        await restart();
        final assign = usersAssigned(started, started, me, '9001');
        expect(await send(socket, assign), 'refused hole $after');
        expect(await send(socket, unrelated('c3')), 'ok $after');
        expect(await send(socket, assign), startsWith('ok '));
      });

      test('tells a sender that does not own the trajectory not-owner, never '
          'the hole', () async {
        final a = ok(
          await send(
            socket,
            usersAssigned(trajectory1, mission1, '9001', '9002'),
          ),
        );
        final lost = ok(await close(trajectory1));
        lose(lost);
        await restart();
        expect(
          await send(socket, 'reply-chunk\n-\n$a\nx'),
          'refused not-owner',
        );
      });

      test(
        'a hole before the trajectory\'s start holds no new chain',
        () async {
          final early = ok(
            await send(
              socket,
              usersAssigned(trajectory2, mission2, me, '9002'),
            ),
          );
          final t = ok(await send(socket, 'turn\n$early\nt'));
          // Closed, so its loop user is free for the next.
          ok(await close(trajectory2));
          final a = ok(
            await send(
              socket,
              usersAssigned(trajectory1, mission1, me, '9001'),
            ),
          );
          lose(t);
          await restart();
          expect(
            await send(socket, 'reply-chunk\n-\n$a\nx'),
            startsWith('ok '),
          );
        },
      );
    });

    test(
      'trajectory-closed closes its trajectory\'s chains, and frees its users',
      () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final b = ok(
          await send(
            socket,
            usersAssigned(trajectory2, mission1, '9002', '9003'),
          ),
        );
        final t = ok(await send(socket, 'turn\n$a\nt'));
        final r = ok(await send(socket, 'reply-chunk\n-\n$a\nchunk'));
        ok(await close(trajectory1));
        for (final late in [
          'turn\n$t\nx',
          'reply-chunk\n$r\nx',
          'reply-chunk\n-\n$a\nx',
        ]) {
          expect(
            await send(socket, late),
            'refused trajectory-closed $trajectory1',
            reason: late,
          );
        }
        // Another trajectory of the same mission stays open.
        expect(await send(socket, 'turn\n$b\nx'), 'refused not-owner');
        // Closed twice changes nothing.
        ok(await close(trajectory1));
        // Its users are free again.
        ok(
          await send(
            socket,
            usersAssigned(trajectory3, mission2, '$myUid', '9001'),
          ),
        );
      },
    );

    test(
      'a trajectory closed before its users are assigned stays closed',
      () async {
        ok(await close(trajectory1));
        expect(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
          'refused trajectory-closed $trajectory1',
        );
        // Nothing was assigned, so the users were never held.
        ok(
          await send(socket, usersAssigned(trajectory2, mission1, me, '9001')),
        );
      },
    );

    test('no trajectory is assigned in an ended mission', () async {
      ok(await end(mission1));
      expect(
        await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        'refused mission-ended $mission1',
      );
      ok(await send(socket, usersAssigned(trajectory1, mission2, me, '9001')));
    });

    test(
      'reads the trajectory of trajectory-closed strictly, and only that',
      () async {
        for (final bad in [
          '{}',
          '{"trajectory":"${trajectory1.toUpperCase()}"}',
          '{"trajectory":"a1"}',
          '{"trajectory":1}',
          '{"trajectory":"$trajectory1","trajectory":"$trajectory2"}',
          '{"mission":"$mission1"}',
          '["trajectory"]',
          'not json',
        ]) {
          expect(
            await close(trajectory1, body: bad),
            'refused trajectory-closed-body',
            reason: bad,
          );
        }
        ok(
          await close(
            trajectory1,
            body: '{"trajectory":"$trajectory1","reason":"\\ud800"}',
          ),
        );
      },
    );

    group('an attached chain', () {
      test('names its parent, and its owner extends it', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final r = ok(await send(socket, 'reply-chunk\n-\n$a\nchunk 1'));
        expect(
          await send(socket, 'reply-chunk\n$r\nchunk 2'),
          startsWith('ok '),
        );
        // It is a chain of its own: the trajectory's chain goes on beside it.
        expect(await send(socket, 'turn\n$a\nt'), startsWith('ok '));
      });

      test('is refused unless its sender owns the parent', () async {
        final theirs = ok(
          await send(
            socket,
            usersAssigned(trajectory1, mission1, '9001', '9002'),
          ),
        );
        expect(
          await send(socket, 'reply-chunk\n-\n$theirs\nx'),
          'refused not-owner',
        );
        final unowned = ok(await send(socket, 'turn\n-\nt'));
        expect(
          await send(socket, 'reply-chunk\n-\n$unowned\nx'),
          'refused parent-unowned',
        );
        final unknown = 'c0' * 32;
        expect(
          await send(socket, 'reply-chunk\n-\n$unknown\nx'),
          'refused unknown $unknown',
        );
        for (final bad in ['reply-chunk\n-\nno parent', 'reply-chunk\n-\n']) {
          expect(await send(socket, bad), 'refused no-parent', reason: bad);
        }
      });

      test('closes with the mission', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final r = ok(await send(socket, 'reply-chunk\n-\n$a\nchunk'));
        ok(await end(mission1));
        expect(
          await send(socket, 'reply-chunk\n$r\nlate'),
          'refused mission-ended $mission1',
        );
        expect(
          await send(socket, 'reply-chunk\n-\n$a\nlate'),
          'refused mission-ended $mission1',
        );
      });

      test('a reader is told which trajectory owns each entry', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final t = ok(await send(socket, 'turn\n$a\nt'));
        final r = ok(await send(socket, 'reply-chunk\n-\n$a\nchunk'));
        final unowned = ok(await send(socket, 'turn\n-\nu'));
        Future<List<String>> lines(String request) async {
          final s = await Socket.connect(
            InternetAddress(readSocket.path, type: InternetAddressType.unix),
            0,
          );
          s.add(bytesOf('$request\n'));
          // Each entry line, read as a reader does: by its length, so the
          // bytes after it are skipped whatever they hold.
          final buffer = <int>[];
          final found = <String>[];
          await for (final chunk in s.timeout(const Duration(seconds: 5))) {
            buffer.addAll(chunk);
            while (true) {
              final nl = buffer.indexOf(0x0a);
              if (nl < 0) break;
              final line = utf8.decode(buffer.sublist(0, nl));
              if (line.startsWith('caught-up ')) {
                s.destroy();
                return found;
              }
              final end = nl + 1 + int.parse(line.split(' ')[4]);
              if (buffer.length < end) break;
              found.add(line);
              buffer.removeRange(0, end);
            }
          }
          return found;
        }

        const kinds = 'users-assigned-to-trajectory,turn,reply-chunk';
        final expected = [
          for (final (id, kind, previous, trajectory) in [
            (a, 'users-assigned-to-trajectory', '-', trajectory1),
            (t, 'turn', a, trajectory1),
            // An attached root is its parent's trajectory's, though its
            // previous is `-`.
            (r, 'reply-chunk', '-', trajectory1),
            (unowned, 'turn', '-', '-'),
          ])
            allOf(
              startsWith('entry $id $kind $previous '),
              endsWith(' $trajectory'),
              predicate<String>((l) => l.split(' ').length == 6, '6 words'),
            ),
        ];
        expect(await lines('subscribe $kinds from start'), expected);
        // `get` sends the same line, with the 96 bytes after it.
        for (final (i, id) in [a, t, r, unowned].indexed) {
          final line = (await lines('get $id')).single;
          final words = line.split(' ');
          expect(words, hasLength(7), reason: line);
          expect(words.sublist(0, 6).join(' '), expected[i]);
        }
      });

      test('only for kinds the table lists as attaching', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        // A kind that does not attach starts an unowned chain, body and all.
        expect(await send(socket, 'turn\n-\n$a\nx'), startsWith('ok '));
      });
    });

    test('a restart refuses exactly what the live service did', () async {
      final mine = ok(
        await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
      );
      final theirs = ok(
        await send(
          socket,
          usersAssigned(trajectory2, mission2, '9002', '9003'),
        ),
      );
      final r = ok(await send(socket, 'reply-chunk\n-\n$mine\nchunk'));
      await service.close();
      // Restarted with no attaching kinds: the attached chain was attached
      // under the table in force when it was added, and stays attached.
      service = await start(
        '$me users-assigned-to-trajectory mission-ended trajectory-closed reply-chunk turn proposed\n',
      );
      expect(await send(socket, 'turn\n$theirs\nx'), 'refused not-owner');
      expect(
        await send(
          socket,
          usersAssigned(trajectory2, mission1, '9004', '9005'),
        ),
        'refused users-assigned-again $trajectory2',
      );
      expect(
        await send(socket, usersAssigned('a4' * 32, mission1, '9002', '9005')),
        'refused in-use 9002',
      );
      ok(await end(mission1));
      await service.close();
      service = await start(
        '$me users-assigned-to-trajectory mission-ended trajectory-closed reply-chunk turn proposed\n',
      );
      expect(
        await send(socket, 'reply-chunk\n$r\nx'),
        'refused mission-ended $mission1',
      );
      expect(
        await send(socket, 'turn\n$mine\nx'),
        'refused mission-ended $mission1',
      );
      // With no attaching kinds, a reply-chunk root is unowned again.
      expect(await send(socket, 'reply-chunk\n-\n$mine\nx'), startsWith('ok '));
    });

    test('a restart reads back which trajectories were closed', () async {
      final mine = ok(
        await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
      );
      ok(await close(trajectory1));
      ok(await close(trajectory2));
      await service.close();
      service = await start(
        '$me users-assigned-to-trajectory mission-ended trajectory-closed reply-chunk turn proposed\n$table',
      );
      expect(
        await send(socket, 'turn\n$mine\nx'),
        'refused trajectory-closed $trajectory1',
      );
      expect(
        await send(
          socket,
          usersAssigned(trajectory2, mission1, '9002', '9003'),
        ),
        'refused trajectory-closed $trajectory2',
      );
      // trajectory1's users are free.
      ok(await send(socket, usersAssigned(trajectory3, mission1, me, '9001')));
    });

    group('a hole', () {
      final senders =
          '$me users-assigned-to-trajectory mission-ended trajectory-closed reply-chunk turn proposed\n$table';

      /// The file holding the bytes of entry [id].
      File objectOf(String id) =>
          File('${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}');

      Future<void> restart() async {
        await service.close();
        service = await start(senders);
      }

      test('at a chain\'s start keeps an attached root waiting for its '
          'bytes', () async {
        final a = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        final t = ok(await send(socket, 'turn\n$a\nt'));
        objectOf(a).deleteSync();
        await restart();
        expect(
          await send(socket, 'reply-chunk\n-\n$t\nchunk'),
          'refused hole $a',
        );
      });

      test('does not reopen what the entries after it closed', () async {
        final mine = ok(
          await send(socket, usersAssigned(trajectory1, mission1, me, '9001')),
        );
        decided = ok(await send(socket, 'turn\n-\nd1'));
        final lost = ok(await send(socket, 'turn\n$decided\nd2'));
        decided = lost;
        ok(await end(mission1));
        ok(await close(trajectory3));
        objectOf(lost).deleteSync();
        await restart();
        expect(
          await send(socket, 'turn\n$mine\nx'),
          'refused mission-ended $mission1',
        );
        expect(
          await send(
            socket,
            usersAssigned(trajectory3, mission2, '9002', '9003'),
          ),
          'refused trajectory-closed $trajectory3',
        );
      });

      test(
        'freezes the chain it starts and every chain whose tip is before it, '
        'until its bytes are sent again',
        () async {
          final a = ok(await send(socket, 'turn\n-\na'));
          const lostBytes = 'turn\n-\nx';
          final x = ok(await send(socket, lostBytes));
          final y = ok(await send(socket, 'turn\n$x\ny'));
          final c = ok(await send(socket, 'turn\n-\nc'));
          objectOf(x).writeAsStringSync('changed');
          await restart();
          expect(await send(socket, 'turn\n$a\nb'), 'refused hole $x');
          expect(await send(socket, 'turn\n$y\nz'), 'refused hole $x');
          // c came after the hole and named no entry, so x cannot be on it.
          final d = ok(await send(socket, 'turn\n$c\nd'));
          expect(await send(socket, lostBytes), 'ok $x');
          expect(
            utf8.decode(service.record.get(ObjectId.parse(x)!)!),
            lostBytes,
          );
          ok(await send(socket, 'turn\n$a\nb'));
          ok(await send(socket, 'turn\n$y\nz'));
          ok(await send(socket, 'turn\n$d\ne'));
          // Kept, no entry added: a second send is a duplicate again.
          expect(await send(socket, lostBytes), 'refused duplicate $x');
        },
      );

      test(
        'of the service\'s own started is kept again at the next start',
        () async {
          final a = ok(await send(socket, 'turn\n-\na'));
          await restart();
          final raw = File('${dir.path}/entries').readAsBytesSync();
          final started = RecordEntry.parse(
            Uint8List.sublistView(raw, raw.length - 96),
          )!.object.hex;
          objectOf(started).deleteSync();
          await restart();
          expect(objectOf(started).existsSync(), isTrue);
          ok(await send(socket, 'turn\n$a\nb'));
        },
      );
    });
  });

  group('the socket user', () {
    /// A reader that says, as Linux's `SO_PEERCRED` would, that the user on
    /// the other end of every socket is [uid].
    SocketUserReader socketUserIs(int uid) => SocketUserReader(
      kernel: Kernel.linux,
      readOption: (_, _) =>
          Uint8List(12)..buffer.asByteData().setUint32(4, uid, Endian.host),
      overflowUid: () => 65534,
    );

    Future<void> startWith(SocketUserReader reader) async {
      await service.close();
      service = await LogbookService.start(
        dir,
        SenderTable.parse(bytesOf('5001 turn\n')),
        socket,
        readSocket: readSocket,
        socketUserReader: reader,
      );
    }

    Future<void> startAs(int uid) => startWith(socketUserIs(uid));

    test('is who the reader it is given says', () async {
      await startAs(5001);
      expect(await send(socket, 'turn\n-\nhello'), startsWith('ok '));
    });

    test('is refused when it is not in the table', () async {
      await startAs(5002);
      expect(
        await send(socket, 'turn\n-\nhello'),
        'refused kind turn for user 5002',
      );
    });

    test(
      'is unknown, and refused with why, when it reads as the overflow uid',
      () async {
        await startAs(65534);
        expect(
          await send(socket, 'turn\n-\nhello'),
          'refused kind turn for user unknown: '
          'the kernel reported the overflow uid 65534',
        );
      },
    );

    test(
      'is unknown, and refused with why, when the kernel answers short',
      () async {
        await startWith(
          SocketUserReader(
            kernel: Kernel.linux,
            readOption: (_, _) => Uint8List(4),
            overflowUid: () => 65534,
          ),
        );
        expect(
          await send(socket, 'turn\n-\nhello'),
          'refused kind turn for user unknown: '
          'the kernel answered 4 bytes of a 12-byte struct',
        );
      },
    );

    test('is refused on one line when why spans several', () async {
      await startWith(
        SocketUserReader(
          kernel: Kernel.linux,
          readOption: (_, _) =>
              throw const SocketException('first line\nsecond line'),
          overflowUid: () => 65534,
        ),
      );
      expect(
        await send(socket, 'turn\n-\nhello'),
        'refused kind turn for user unknown: reading the peer credentials '
        'failed: SocketException: first line second line',
      );
    });
  });

  group('who may read', () {
    /// The user on the other end of the next socket, as Linux's
    /// `SO_PEERCRED` would say.
    var user = 5001;

    String ok(String answer) {
      expect(answer, startsWith('ok '));
      return answer.substring('ok '.length);
    }

    /// Sends [request] as [as].
    Future<String> sendAs(int as, String request) {
      user = as;
      return send(socket, request);
    }

    /// The first thing the read socket answers [request] from [as].
    Future<Object?> readAs(int as, String request) async {
      user = as;
      final reader = await Reader.open(readSocket, request);
      final first = await reader.next();
      await reader.close();
      return first;
    }

    /// Everything the read socket sends [as] for [request] up to `caught-up`,
    /// which ends the list.
    Future<List<Object>> subscribeAs(int as, String request) async {
      user = as;
      final reader = await Reader.open(readSocket, request);
      final got = <Object>[];
      for (var item = await reader.next(); item != null;) {
        got.add(item);
        if (item is String) break;
        item = await reader.next();
      }
      await reader.close();
      return got;
    }

    String? hashOf(Object item) => item is Frame ? item.hash : null;

    /// A service whose table is [table], in which a turn may follow a turn,
    /// and a witnessed a turn or a witnessed.
    Future<void> startReading(String table) async {
      await service.close();
      service = await LogbookService.start(
        dir,
        SenderTable.parse(
          bytesOf(
            '${table}extends: turn - turn\n'
            'extends: witnessed - turn witnessed\n',
          ),
        ),
        socket,
        readSocket: readSocket,
        uidOf: (name) => UserId.parse(int.parse(name)),
        socketUserReader: SocketUserReader(
          kernel: Kernel.linux,
          readOption: (_, _) =>
              Uint8List(12)
                ..buffer.asByteData().setUint32(4, user, Endian.host),
          overflowUid: () => 65534,
        ),
      );
    }

    group('by kind', () {
      late String t, w;

      setUp(() async {
        await startReading('5001 turn witnessed\nreads: 5002 turn\n');
        t = ok(await sendAs(5001, 'turn\n-\nt'));
        w = ok(await sendAs(5001, 'witnessed\n-\nw'));
      });

      test('sends a granted kind, and caught-up names the last entry the '
          'reader may see, not the head', () async {
        final got = await subscribeAs(5002, 'subscribe turn from start');
        expect(got.map(hashOf), [t, null]);
        expect(got.last, 'caught-up $t');
      });

      test('refuses a kind not granted, rather than sending less', () async {
        expect(
          await readAs(5002, 'subscribe turn,witnessed from start'),
          'refused not-granted witnessed',
        );
        expect(
          await readAs(5002, 'subscribe * from start'),
          'refused not-granted *',
        );
      });

      test('refuses a user no line names', () async {
        expect(
          await readAs(5009, 'subscribe turn from start'),
          'refused not-granted turn',
        );
      });

      test(
        'answers get of an entry it may not see as one never held',
        () async {
          expect(((await readAs(5002, 'get $t'))! as Frame).hash, t);
          expect(await readAs(5002, 'get $w'), 'none $w');
        },
      );

      test('answers tip of a chain it may not see as unknown', () async {
        expect(await readAs(5002, 'tip $t'), 'tip $t');
        expect(await readAs(5002, 'tip $w'), 'refused unknown $w');
      });

      test('answers tip as the last entry on the chain it may see, so an '
          'entry it may not see joining the chain changes nothing', () async {
        ok(await sendAs(5001, 'witnessed\n$t\nhidden'));
        expect(await readAs(5002, 'tip $t'), 'tip $t');
        final t2 = ok(await sendAs(5001, 'turn\n-\nnext'));
        expect(await readAs(5002, 'tip $t2'), 'tip $t2');
      });

      test('several reads: lines for one user add up, and * on any of them '
          'is every kind', () async {
        await startReading(
          '5001 turn witnessed\nreads: 5002 turn\nreads: 5002 witnessed\n',
        );
        final got = await subscribeAs(
          5002,
          'subscribe turn,witnessed from start',
        );
        expect(got.map(hashOf), [t, w, null]);
        expect(
          await readAs(5002, 'subscribe * from start'),
          'refused not-granted *',
        );
        await startReading(
          '5001 turn witnessed\nreads: 5002 turn\nreads: 5002 *\n'
          'reads: 5002 witnessed\n',
        );
        final every = await subscribeAs(5002, 'subscribe * from start');
        expect(
          every.whereType<Frame>().map((f) => f.kind),
          contains('started'),
        );
      });

      test('a reads: line can give started alone', () async {
        await startReading('5001 turn\nreads: 5002 started\n');
        final got = await subscribeAs(5002, 'subscribe started from start');
        expect(
          got.whereType<Frame>().map((f) => f.kind),
          everyElement('started'),
        );
        expect(got.whereType<Frame>(), isNotEmpty);
        expect(
          await readAs(5002, 'subscribe turn from start'),
          'refused not-granted turn',
        );
      });

      test('a reads: line that is not one stops the table', () {
        for (final (bad, why) in [
          ('reads:\n', 'has no kinds'),
          ('reads: 5002\n', 'reads no kinds'),
          ('reads: 5002 * turn\n', '* reads every kind, alone'),
          ('reads: 5002 not/a/kind\n', 'is not a kind'),
          ('reads: nobody-here turn\n', 'no user nobody-here'),
        ]) {
          expect(
            () => SenderTable.parse(
              bytesOf(bad),
              uidOf: (name) => switch (int.tryParse(name)) {
                final n? => UserId.parse(n),
                null => null,
              },
            ),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains(why),
              ),
            ),
            reason: bad,
          );
        }
      });

      test('refuses to start after an entry it may not see', () async {
        expect(
          await readAs(5002, 'subscribe turn from $w'),
          'refused unknown $w',
        );
      });

      test('get sends the 96 bytes only to a reader that sees every entry, '
          'since they name the entry before in the whole logbook', () async {
        Future<String> lastWord(int as, String id) async {
          user = as;
          final s = await Socket.connect(
            InternetAddress(readSocket.path, type: InternetAddressType.unix),
            0,
          );
          s.add(bytesOf('get $id\n'));
          final all = BytesBuilder();
          await s.forEach(all.add).timeout(const Duration(seconds: 5));
          s.destroy();
          final bytes = all.takeBytes();
          return utf8
              .decode(bytes.sublist(0, bytes.indexOf(0x0a)))
              .split(' ')
              .last;
        }

        expect(await lastWord(5002, t), '-');
        await startReading('5001 turn witnessed\nreads: 5002 *\n');
        expect(await lastWord(5002, t), hasLength(192));
      });

      test('tip of an entry whose bytes are lost is that entry', () async {
        File('${dir.path}/objects/${t.substring(0, 2)}/${t.substring(2)}')
            .deleteSync();
        await startReading('5001 turn witnessed\nreads: 5002 *\n');
        expect(await readAs(5002, 'tip $t'), 'tip $t');
        // The service is still answering.
        expect(await readAs(5002, 'tip $w'), 'tip $w');
      });

      test('tip of an entry in no chain says so, refusing no one', () async {
        // Not through the service: it reads the logbook back on start.
        service.record.add(bytesOf('no header'));
        final plain = ObjectId.of(bytesOf('no header')).hex;
        await startReading(
          '5001 turn witnessed\nreads: 5002 *\nreads: 5003 turn\n',
        );
        final before = count();
        expect(await readAs(5002, 'tip $plain'), 'nochain $plain');
        expect(count(), before, reason: 'no refusal is recorded');
        // A reader that may not see it is told what it is told of no entry.
        expect(await readAs(5003, 'tip $plain'), 'refused unknown $plain');
        // An entry the logbook does not hold is unknown even to `*`.
        final unknown = ObjectId.of(bytesOf('never written')).hex;
        expect(await readAs(5002, 'tip $unknown'), 'refused unknown $unknown');
      });

      test('tip of an entry with a kind that could not join its chain says '
          'nochain to a reader of that kind', () async {
        // After t on its chain, written past the service, so it is not t's
        // next: its previous is not a tip when the service reads it back.
        final t2 = ok(await sendAs(5001, 'turn\n$t\nt2'));
        service.record.add(bytesOf('turn\n$t\nfork'));
        final fork = ObjectId.of(bytesOf('turn\n$t\nfork')).hex;
        await startReading('5001 turn witnessed\nreads: 5002 turn\n');
        expect(await readAs(5002, 'tip $fork'), 'nochain $fork');
        expect(await readAs(5002, 'tip $t'), 'tip $t2');
      });

      test('* reads every kind, and the started entries', () async {
        await startReading('5001 turn witnessed\nreads: 5002 *\n');
        final got = await subscribeAs(5002, 'subscribe * from start');
        // The suite's own start, the start for this group, this one, each
        // with the kinds its users may send, and this subscription's record.
        expect(got.whereType<Frame>().map((f) => f.kind), [
          'started',
          'kinds-each-user-may-send',
          'started',
          'kinds-each-user-may-send',
          'turn',
          'witnessed',
          'started',
          'kinds-each-user-may-send',
          'read-accepted',
        ]);
      });

      test('refuses a user the kernel cannot name, with why', () async {
        expect(
          await readAs(65534, 'subscribe turn from start'),
          'refused user unknown: the kernel reported the overflow uid 65534',
        );
      });
    });

    group('a trajectory', () {
      final trajectory1 = 'a1' * 32;
      final mission = 'b1' * 32;
      late String a1, t1;

      setUp(() async {
        await startReading(
          '5001 users-assigned-to-trajectory turn\n5010 turn\n5011 turn\n',
        );
        a1 = ok(
          await sendAs(
            5001,
            'users-assigned-to-trajectory\n-\n{"trajectory":"$trajectory1",'
            '"mission":"$mission","loopUser":"5010","suit":"5020"}',
          ),
        );
        t1 = ok(await sendAs(5010, 'turn\n$a1\none'));
      });

      test('gives its suit and loop user nothing to read without a reads: '
          'line', () async {
        for (final as in [5010, 5020]) {
          expect(
            await readAs(as, 'subscribe turn from start'),
            'refused not-granted turn',
          );
          expect(await readAs(as, 'get $t1'), 'none $t1');
          expect(await readAs(as, 'tip $t1'), 'refused unknown $t1');
        }
      });

      test(
        "tells a sender the tip of its chain only when it may extend it",
        () async {
          // 5011 may send turn, but t1's chain is 5010's.
          expect(await sendAs(5011, 'turn\n$a1\nstale'), 'refused not-owner');
          // Its owner is told the tip, to try again after it.
          expect(await sendAs(5010, 'turn\n$a1\nstale'), 'refused not-tip $t1');
        },
      );
    });

    group('records', () {
      /// The JSON body of entry [n], which must be a read record of [kind].
      Map<String, Object?> record(int n, String kind) {
        final text = object(n);
        expect(text, startsWith('$kind\n-\n'));
        return jsonDecode(text.substring('$kind\n-\n'.length))
            as Map<String, Object?>; // cast-ok: the service writes an object
      }

      /// The id of the run's `started` entry: the last one.
      String startedOfThisRun() {
        for (var n = count(); n > 0; n--) {
          if (object(n).startsWith('started\n')) {
            return ObjectId.of(bytesOf(object(n))).hex;
          }
        }
        fail('no started entry');
      }

      setUp(() => startReading('5001 turn\nreads: 5002 turn\n'));

      test('an accepted subscription, naming its reader, kinds, start, count '
          "and this run's started entry", () async {
        await subscribeAs(5002, 'subscribe turn from start');
        final t = ok(await sendAs(5001, 'turn\n-\nt'));
        await subscribeAs(5002, 'subscribe turn from $t');
        final started = startedOfThisRun();
        expect(record(count() - 2, 'read-accepted'), {
          'started': started,
          'count': 1,
          'user': 5002,
          'kinds': ['turn'],
          'from': 'start',
        });
        expect(record(count(), 'read-accepted'), {
          'started': started,
          'count': 2,
          'user': 5002,
          'kinds': ['turn'],
          'from': t,
        });
      });

      test('a reader resubscribing in a loop, wherever from, is counted and '
          'recorded at 1, 2, 4, 8 and on', () async {
        final t = ok(await sendAs(5001, 'turn\n-\nt'));
        final before = count();
        for (var i = 0; i < 5; i++) {
          await subscribeAs(
            5002,
            'subscribe turn from ${i.isEven ? t : 'start'}',
          );
        }
        expect(
          [
            for (var n = before + 1; n <= count(); n++)
              record(n, 'read-accepted')['count'],
          ],
          [1, 2, 4],
        );
      });

      test('a reader is counted whatever kinds it asks for, so new names add '
          'no records', () async {
        await startReading('5001 turn\nreads: 5002 *\n');
        final before = count();
        // A `*` reader may name any kind, held or not.
        for (var i = 1; i <= 5; i++) {
          await subscribeAs(5002, 'subscribe made-up-$i from start');
        }
        expect(
          [
            for (var n = before + 1; n <= count(); n++)
              record(n, 'read-accepted')['count'],
          ],
          [1, 2, 4],
        );
      });

      test('a subscription whose record fails is refused and not counted, so '
          'no subscription streams without a record', () async {
        setObjectsWritable(false);
        addTearDown(() => setObjectsWritable(true));
        for (var i = 0; i < 3; i++) {
          expect(await subscribeAs(5002, 'subscribe turn from start'), [
            'failed the read could not be recorded',
          ]);
        }
        setObjectsWritable(true);
        // No failed try added anything, so the log is whole, and the first
        // that succeeds writes the count-1 record.
        expect(service.record.check(), isA<Intact>());
        final got = await subscribeAs(5002, 'subscribe turn from start');
        expect(got.last, startsWith('caught-up'));
        expect(record(count(), 'read-accepted')['count'], 1);
      });

      test('while records fail, a refusal is still answered, and the log '
          'grows by nothing', () async {
        final entries = File('${dir.path}/entries');
        setObjectsWritable(false);
        addTearDown(() => setObjectsWritable(true));
        final before = entries.lengthSync();
        for (var i = 0; i < 5; i++) {
          expect(
            await readAs(5002, 'subscribe started from start'),
            'refused not-granted started',
          );
        }
        // A record that cannot be kept adds no entry line, so failing
        // storage grows the log by nothing.
        expect(entries.lengthSync() - before, 0);
      });

      test('a refusal, counted, and recorded at 1, 2, 4, 8 and on', () async {
        final before = count();
        for (var i = 0; i < 5; i++) {
          await readAs(5002, 'subscribe started from start');
        }
        expect(count(), before + 3);
        expect(
          [
            for (var n = before + 1; n <= count(); n++)
              record(n, 'read-refused')['count'],
          ],
          [1, 2, 4],
        );
        expect(record(before + 1, 'read-refused'), {
          'started': startedOfThisRun(),
          'user': 5002,
          'refused': 'not-granted',
          'kind': 'started',
          'count': 1,
        });
      });

      test('refusals naming entries are counted together, without the ids, '
          'so probing many ids adds few records', () async {
        final before = count();
        final ids = [
          for (var i = 0; i < 8; i++) ObjectId.of(bytesOf('probe $i')).hex,
        ];
        for (final id in ids) {
          expect(await readAs(5002, 'get $id'), 'none $id');
          expect(await readAs(5002, 'tip $id'), 'refused unknown $id');
        }
        // Sixteen refusals of one kind: records at 1, 2, 4, 8 and 16.
        expect(count(), before + 5);
        for (var n = before + 1; n <= count(); n++) {
          for (final id in ids) {
            expect(object(n), isNot(contains(id)));
          }
        }
        expect(record(count(), 'read-refused'), containsPair('count', 16));
      });

      test('kinds a reader is refused are counted together, so naming new '
          'kinds adds few records', () async {
        final before = count();
        for (var i = 0; i < 8; i++) {
          expect(
            await readAs(5002, 'subscribe made-up-$i from start'),
            'refused not-granted made-up-$i',
          );
        }
        // Eight refusals of one kind: records at 1, 2, 4 and 8, each naming
        // the kind it was written for.
        expect(count(), before + 4);
        expect(record(count(), 'read-refused'), {
          'started': startedOfThisRun(),
          'user': 5002,
          'refused': 'not-granted',
          'kind': 'made-up-7',
          'count': 8,
        });
      });

      test('a reader that sends its request after the service closed is '
          'answered nothing, and nothing is recorded', () async {
        user = 5002;
        final late = await Socket.connect(
          InternetAddress(readSocket.path, type: InternetAddressType.unix),
          0,
        );
        // The service has accepted it before it closes.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final held = count();
        await service.close();
        // The service may already have ended the connection: then the
        // write itself fails, which is answering nothing too.
        try {
          late.add(bytesOf('subscribe started from start\n'));
          await late.flush();
        } on SocketException {
          // Ended before the request could be sent.
        }
        final answer = BytesBuilder();
        await late
            .forEach(answer.add)
            .timeout(const Duration(seconds: 5))
            .catchError((Object _) {});
        late.destroy();
        expect(answer.takeBytes(), isEmpty);
        service = await start('$me turn\n');
        // Its start's two entries are the only ones since.
        expect(count(), held + 2);
      });

      test('a user the kernel cannot name is recorded as no user', () async {
        await readAs(65534, 'subscribe turn from start');
        final got = record(count(), 'read-refused');
        expect(got['user'], isNull);
        expect(got['refused'], 'user-unknown');
        expect(got['why'], contains('overflow uid'));
      });

      test('a restart counts again, and its records are new entries', () async {
        await readAs(5002, 'subscribe started from start');
        await startReading('5001 turn\nreads: 5002 turn\n');
        final before = count();
        await readAs(5002, 'subscribe started from start');
        expect(count(), before + 1);
        expect(record(count(), 'read-refused')['count'], 1);
      });

      test('no sender may send a kind only the service writes', () {
        for (final kind in [
          'started',
          'users-assigned-uids',
          'read-accepted',
          'read-refused',
        ]) {
          expect(
            () => SenderTable.parse(
              bytesOf('5001 $kind\n'),
              uidOf: (name) => UserId.parse(int.parse(name)),
            ),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains('only the service writes $kind'),
              ),
            ),
          );
        }
      });
    });
  });

  test('a read socket another service listens on stops the start, which '
      'unbinds its own write socket and leaves the other service be', () async {
    final otherDir = Directory.systemTemp.createTempSync('service_test_other');
    final otherSocket = File('${otherDir.path}.sock');
    addTearDown(() => otherDir.deleteSync(recursive: true));
    await expectLater(
      LogbookService.start(
        otherDir,
        SenderTable.parse(bytesOf(withReader('$me turn\n'))),
        otherSocket,
        readSocket: readSocket,
      ),
      throwsStateError,
    );
    expectClosed(otherDir);
    expect(otherSocket.existsSync(), isFalse);
    final reader = await Reader.open(readSocket, 'subscribe turn from start');
    expect(await reader.next(), startsWith('caught-up '));
    await reader.close();
  });

  test('a socket file it may not connect to stops the start, and is not '
      'removed: it may be a live service', () async {
    final held = File('${dir.path}.held.sock');
    final live = await ServerSocket.bind(
      InternetAddress(held.path, type: InternetAddressType.unix),
      0,
    );
    Process.runSync('chmod', ['000', held.path]);
    addTearDown(() async {
      await live.close();
      if (held.existsSync()) held.deleteSync();
    });
    final otherDir = Directory.systemTemp.createTempSync('service_test_held');
    addTearDown(() => otherDir.deleteSync(recursive: true));
    await expectLater(
      LogbookService.start(
        otherDir,
        SenderTable.parse(bytesOf(withReader('$me turn\n'))),
        held,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('cannot tell whether a service listens'),
        ),
      ),
    );
    expect(held.existsSync(), isTrue);
    expectClosed(otherDir);
  });

  group('the read socket open to others', () {
    test('stops the service from starting, and leaves no socket', () async {
      await service.close();
      await expectLater(
        LogbookService.start(
          dir,
          SenderTable.parse(bytesOf(withReader('$me turn\n'))),
          socket,
          readSocket: readSocket,
          othersMayConnect: (_) => true,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('outside its group may connect to ${readSocket.path}'),
          ),
        ),
      );
      expect(socket.existsSync(), isFalse);
      expect(readSocket.existsSync(), isFalse);
      // Nothing was added: the check comes before the logbook is read.
      final record = LogbookService.openRecord(dir)!;
      expect((record.check() as Intact).count, 2);
      record.close();
      service = await start('$me turn\n');
    });

    test('a start that fails after binding leaves no socket', () async {
      await service.close();
      // Unreadable, so reading it back fails once both sockets are bound.
      final entries = '${dir.path}/entries';
      Process.runSync('chmod', ['000', entries]);
      addTearDown(() => Process.runSync('chmod', ['600', entries]));
      await expectLater(
        LogbookService.start(
          dir,
          SenderTable.parse(bytesOf(withReader('$me turn\n'))),
          socket,
          readSocket: readSocket,
          othersMayConnect: (_) {
            // Both are bound by the time the mode is asked about.
            expect(socket.existsSync(), isTrue);
            expect(readSocket.existsSync(), isTrue);
            return false;
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(socket.existsSync(), isFalse);
      expect(readSocket.existsSync(), isFalse);
      Process.runSync('chmod', ['600', entries]);
      service = await start('$me turn\n');
    });

    test(
      'a start that fails releases both listeners even when a socket '
      'file cannot be removed, and its own error is the one thrown',
      () async {
        await service.close();
        final sockets = Directory('${dir.path}-sockets')..createSync();
        addTearDown(() {
          Process.runSync('chmod', ['700', sockets.path]);
          sockets.deleteSync(recursive: true);
        });
        final write = File('${sockets.path}/w.sock');
        final read = File('${sockets.path}/r.sock');
        await expectLater(
          LogbookService.start(
            dir,
            SenderTable.parse(bytesOf(withReader('$me turn\n'))),
            write,
            readSocket: read,
            othersMayConnect: (_) {
              // Neither file can be removed from here on.
              Process.runSync('chmod', ['500', sockets.path]);
              throw const FileSystemException('cannot stat');
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        // Both files are left, but nothing listens on either.
        for (final socket in [write, read]) {
          expect(socket.existsSync(), isTrue);
          await expectLater(
            Socket.connect(
              InternetAddress(socket.path, type: InternetAddressType.unix),
              0,
            ),
            throwsA(isA<SocketException>()),
          );
        }
        Process.runSync('chmod', ['700', sockets.path]);
        expectClosed(dir);
        // The next start replaces the files nothing listens on.
        final again = await LogbookService.start(
          dir,
          SenderTable.parse(bytesOf(withReader('$me turn\n'))),
          write,
          readSocket: read,
          othersMayConnect: (_) => false,
        );
        await again.close();
        service = await start('$me turn\n');
      },
    );

    test('a mode check that throws leaves no socket', () async {
      await service.close();
      await expectLater(
        LogbookService.start(
          dir,
          SenderTable.parse(bytesOf(withReader('$me turn\n'))),
          socket,
          readSocket: readSocket,
          othersMayConnect: (_) =>
              throw const FileSystemException('cannot stat'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(socket.existsSync(), isFalse);
      expect(readSocket.existsSync(), isFalse);
      expectClosed(dir);
      service = await start('$me turn\n');
    });

    test('is a mode giving others write, which connecting takes', () {
      final file = File('${dir.path}/mode')..writeAsStringSync('');
      for (final (mode, open) in [
        ('770', false),
        ('775', false),
        ('772', true),
        ('777', true),
      ]) {
        Process.runSync('chmod', [mode, file.path]);
        expect(otherUsersMayConnect(file), open, reason: mode);
      }
    });
  });

  group('extends: and once:', () {
    String ok(String answer) {
      expect(answer, startsWith('ok '));
      return answer.substring('ok '.length);
    }

    const sends =
        'whatsapp-event whatsapp-translated teams-translated '
        'docking-station-set-up users-assigned-to-trajectory';

    Future<void> restart(String rules) async {
      await service.close();
      service = await start('$me $sends turn\n$rules');
    }

    /// Deletes the bytes of entry [id], so a restart reads it as a hole.
    void lose(String id) =>
        File('${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}')
            .deleteSync();

    test(
      'a chain no trajectory owns takes only what a line lets follow',
      () async {
        await restart('extends: whatsapp-translated whatsapp-event\n');
        final e = ok(await send(socket, 'whatsapp-event\n-\nhi'));
        // Another source's translator cannot take the event's tip.
        expect(
          await send(socket, 'teams-translated\n$e\nsquat'),
          'refused kind-may-not-follow',
        );
        final a1 = ok(await send(socket, 'whatsapp-translated\n$e\nhello'));
        // An answer is the last word: no line lets anything follow it.
        expect(
          await send(socket, 'whatsapp-translated\n$a1\nagain'),
          'refused kind-may-not-follow',
        );
        // A second answer to the event, other bytes: not its tip any more.
        expect(
          await send(socket, 'whatsapp-translated\n$e\nhowdy'),
          'refused not-tip $a1',
        );
        expect(
          await send(socket, 'whatsapp-translated\n$e\nhello'),
          'refused duplicate $a1',
        );
      },
    );

    test('a kind a line names is a root only when the line says -', () async {
      await restart('extends: whatsapp-translated whatsapp-event\n');
      expect(
        await send(socket, 'whatsapp-translated\n-\nno event'),
        'refused kind-may-not-be-root',
      );
      // No line names it, so it roots freely.
      ok(await send(socket, 'whatsapp-event\n-\nhi'));
      // A second line for the kind adds to the first.
      await restart(
        'extends: whatsapp-translated whatsapp-event\n'
        'extends: whatsapp-translated -\n',
      );
      ok(await send(socket, 'whatsapp-translated\n-\nno event'));
    });

    test('a chain a trajectory owns keeps its own rule', () async {
      await restart('');
      final assigned = ok(
        await send(
          socket,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"${'a1' * 32}","mission":"${'b1' * 32}",'
          '"loopUser":"$me","suit":"9001"}',
        ),
      );
      // No line lets a turn follow an assignment; the loop user still may.
      ok(await send(socket, 'turn\n$assigned\nmine'));
    });

    test(
      'an attaching root attaches whatever a line says of its kind',
      () async {
        await service.close();
        // The line names reply-chunk without `-`: as an attaching root it is
        // still the attach rules' to judge, never refused as a root.
        service = await start(
          '$me $sends reply-chunk turn\n'
          'attaching: reply-chunk\n'
          'extends: reply-chunk whatsapp-event\n',
        );
        final assigned = ok(
          await send(
            socket,
            'users-assigned-to-trajectory\n-\n'
            '{"trajectory":"${'a1' * 32}","mission":"${'b1' * 32}",'
            '"loopUser":"$me","suit":"9001"}',
          ),
        );
        ok(await send(socket, 'reply-chunk\n-\n$assigned\nchunk'));
      },
    );

    test(
      "no sender extends the service's own started chain, whatever the table",
      () async {
        // A table that lets a turn follow anything it may name.
        await restart('extends: turn - turn whatsapp-event\n');
        final started = ObjectId.of(bytesOf(object(count()))).hex;
        expect(
          await send(socket, 'turn\n$started\nsquat'),
          'refused not-owner',
        );
        // Read back after a restart, it is still the service's.
        await restart('extends: turn - turn whatsapp-event\n');
        expect(
          await send(socket, 'turn\n$started\nsquat'),
          'refused not-owner',
        );
      },
    );

    test('a once kind holds one entry', () async {
      await restart('once: docking-station-set-up\n');
      final first = ok(await send(socket, 'docking-station-set-up\n-\nv1'));
      expect(
        await send(socket, 'docking-station-set-up\n-\nv1'),
        'refused duplicate $first',
      );
      expect(
        await send(socket, 'docking-station-set-up\n-\nv2'),
        'refused once-kind-again',
      );
      await restart('once: docking-station-set-up\n');
      expect(
        await send(socket, 'docking-station-set-up\n-\nv2'),
        'refused once-kind-again',
      );
    });

    test('a once kind waits while any bytes are lost, since they may be its '
        'first', () async {
      await restart('once: docking-station-set-up\n');
      const lostBytes = 'turn\n-\nlost';
      final hole = ok(await send(socket, lostBytes));
      lose(hole);
      await restart('once: docking-station-set-up\n');
      expect(
        await send(socket, 'docking-station-set-up\n-\nv1'),
        'refused hole $hole',
      );
      // Another kind is not held up.
      ok(await send(socket, 'whatsapp-event\n-\nhi'));
      expect(await send(socket, lostBytes), 'ok $hole');
      ok(await send(socket, 'docking-station-set-up\n-\nv1'));
      // A known first answers before any later hole.
      final later = ok(await send(socket, 'turn\n-\nlater'));
      lose(later);
      await restart('once: docking-station-set-up\n');
      expect(
        await send(socket, 'docking-station-set-up\n-\nv2'),
        'refused once-kind-again',
      );
    });

    test('a table cannot name a kind the service places', () {
      for (final bad in [
        'extends: users-assigned-to-trajectory -\n',
        'extends: users-assigned-uids -\n',
        'extends: flight-director-decision-on-action -\n',
        'extends: outcome-of-proposed-action flight-director-decision-on-action\n',
        'extends: read-accepted -\n',
        'extends: turn\n',
        'extends: turn not/a/kind\n',
        'extends: started -\n',
        // Nor as a kind followed: `started` and every kind the service places.
        'extends: turn started\n',
        'extends: turn users-assigned-to-trajectory\n',
        'extends: turn users-assigned-uids\n',
        'extends: turn flight-director-decision-on-action\n',
        'extends: turn outcome-of-proposed-action\n',
        'extends: turn read-accepted\n',
        'extends: turn - read-refused\n',
        'extends: take -\n',
        'extends: driver-version-expected - driver-version-expected\n',
        'extends: turn driver-version-expected\n',
        'once: driver-version-expected\n',
        'once: users-assigned-to-trajectory\n',
        'once: flight-director-decision-on-action\n',
        'once: read-refused\n',
        'once: not/a/kind\n',
      ]) {
        expect(
          () => SenderTable.parse(bytesOf(bad)),
          throwsFormatException,
          reason: bad,
        );
      }
      // The closing kinds are the docking station's to chain.
      SenderTable.parse(
        bytesOf('extends: mission-ended - trajectory-closed\nonce: turn\n'),
      );
    });
  });

  group('the sender table', () {
    test('refuses a kind it cannot hold, and a user it cannot find', () {
      for (final bad in [
        '$me started\n',
        '$me users-assigned-uids\n',
        'attaching: users-assigned-uids\n',
        '$me tu/rn\n',
        '$me -\n',
        '$me\n',
        'no-such-user-here turn\n',
        // Looked up as a name, never read as an option to `id`.
        '-r turn\n',
      ]) {
        expect(
          () => SenderTable.parse(bytesOf(bad)),
          throwsFormatException,
          reason: bad,
        );
      }
    });

    test('refuses an id the kernel uses for a user it does not know', () {
      for (final bad in [
        '65534 turn\n',
        'nobody turn\n',
        '4294967294 turn\n',
        '4294967295 turn\n',
      ]) {
        expect(
          () => SenderTable.parse(bytesOf(bad)),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              startsWith('line 1: no user '),
            ),
          ),
          reason: bad,
        );
      }
    });

    test('keeps its own copy of the bytes, which no one can change, so the '
        'started entry records the table it enforces', () {
      final given = bytesOf('$me turn\n');
      final table = SenderTable.parse(given);
      given.fillRange(0, given.length, 0x78);
      expect(utf8.decode(table.bytes), '$me turn\n');
      expect(() => table.bytes[0] = 0x78, throwsUnsupportedError);
    });

    test('refuses an attaching kind no entry of which could attach', () {
      for (final kind in ['event-admitted-to-mission', 'mission-ended']) {
        for (final line in ['attaching: $kind', 'attaches-as: $kind 1']) {
          expect(
            () => SenderTable.parse(bytesOf('1 $kind\n$line\n')),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                'line 2: $kind cannot attach',
              ),
            ),
            reason: line,
          );
        }
      }
    });

    test('takes an attaches-as: line whose users are exactly those given '
        'the kind, wherever it stands', () {
      SenderTable.parse(bytesOf('attaches-as: piece 1 2\n1 piece\n2 piece\n'));
      SenderTable.parse(bytesOf('1 piece\n2 piece\nattaches-as: piece 1 2\n'));
      for (final (bad, why) in [
        ('attaches-as:\n', 'has no kinds'),
        ('attaches-as: piece\n1 piece\n', 'names no users'),
        ('attaches-as: piece 1\n', 'user 1 may not send piece'),
        ('attaches-as: piece 1\n1 piece\n2 piece\n', 'user 2 may send piece'),
        ('2 piece\n1 piece\nattaches-as: piece 1\n', 'user 2 may send piece'),
        ('attaches-as: piece 1 x-no-one\n1 piece\n', 'no user x-no-one'),
        (
          'attaches-as: piece 1\nattaches-as: piece 1\n1 piece\n',
          'named twice',
        ),
        ('attaches-as: piece 1\nattaching: piece\n1 piece\n', 'on attaching:'),
        ('attaching: piece\nattaches-as: piece 1\n1 piece\n', 'on attaching:'),
        for (final kind in [
          'users-assigned-to-trajectory',
          'mission-ended',
          'trajectory-closed',
          'flight-director-decision-on-action',
          'take',
          'driver-version-expected',
          'outcome-of-proposed-action',
        ])
          ('attaches-as: $kind 1\n1 $kind\n', 'cannot attach'),
        for (final kind in ['started', 'kinds-each-user-may-send'])
          ('attaches-as: $kind 1\n', 'only the service writes'),
      ]) {
        expect(
          () => SenderTable.parse(bytesOf(bad)),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(why),
            ),
          ),
          reason: bad,
        );
      }
    });

    test('takes comments and blank lines', () {
      SenderTable.parse(bytesOf('# who may write what\n\n$me turn\n'));
    });

    test('lists the kinds that attach, on a line of their own', () {
      SenderTable.parse(bytesOf('attaching: reply-chunk x\n$me turn\n'));
      for (final bad in [
        'attaching:\n',
        'attaching: tu/rn\n',
        'attaching: users-assigned-to-trajectory\n',
        'attaching: mission-ended\n',
        'attaching: trajectory-closed\n',
        'attaching: started\n',
        'attaching: read-accepted\n',
        'attaching: read-refused\n',
      ]) {
        expect(
          () => SenderTable.parse(bytesOf(bad)),
          throwsFormatException,
          reason: bad,
        );
      }
    });
  });

  group('dispatch through the logbook', () {
    const loop = 5001, flightDirector = 5002, driver = 5003;
    const table =
        '$loop users-assigned-to-trajectory proposed turn reply-chunk\n'
        '$flightDirector flight-director-decision-on-action '
        'outcome-of-proposed-action mission-ended trajectory-closed\n'
        '$driver outcome-of-proposed-action\n'
        'attaching: reply-chunk\n';
    final trajectory = 'a1' * 32, mission = 'b1' * 32;

    /// The user on the other end of the next socket.
    var user = loop;

    Future<String> sendAs(int as, String request) {
      user = as;
      return send(socket, request);
    }

    String ok(String answer) {
      expect(answer, startsWith('ok '));
      return answer.substring('ok '.length);
    }

    Future<void> restart() async {
      await service.close();
      service = await LogbookService.start(
        dir,
        SenderTable.parse(bytesOf(table)),
        socket,
        uidOf: (name) => UserId.parse(int.parse(name)),
        socketUserReader: SocketUserReader(
          kernel: Kernel.linux,
          readOption: (_, _) =>
              Uint8List(12)
                ..buffer.asByteData().setUint32(4, user, Endian.host),
          overflowUid: () => 65534,
        ),
      );
    }

    /// A proposal on a fresh trajectory of the loop's.
    Future<String> propose({String id = '', String m = ''}) async {
      final assigned = ok(
        await sendAs(
          loop,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"${id.isEmpty ? trajectory : id}",'
          '"mission":"${m.isEmpty ? mission : m}",'
          '"loopUser":"$loop","suit":"5004"}',
        ),
      );
      return ok(await sendAs(loop, 'proposed\n$assigned\nfetch a page'));
    }

    String allow(String on) =>
        'flight-director-decision-on-action\n-\n$on\ndriver web\n'
        'valid-until 1764900000000\n\nallowed';
    String deny(String on) =>
        'flight-director-decision-on-action\n-\n$on\n\ndenied';
    String outcome(String after, String what) =>
        'outcome-of-proposed-action\n$after\n$what';

    Future<String> closeTrajectory(String id) => sendAs(
      flightDirector,
      'trajectory-closed\n-\n{"event":"${'e0' * 32}","by":"rules",'
      '"trajectory":"$id","mission":"$mission","reading":{}}',
    );

    setUp(() async {
      user = loop;
      await restart();
    });

    test('a decision attaches to its proposal, once', () async {
      final p = await propose();
      final d = ok(await sendAs(flightDirector, allow(p)));
      expect(await sendAs(flightDirector, deny(p)), 'refused decided-again $p');
      expect(await sendAs(flightDirector, allow(p)), 'refused duplicate $d');
      // A decision on the decision chain is a second decision on p.
      expect(
        await sendAs(flightDirector, deny(p).replaceFirst('\n-\n', '\n$d\n')),
        'refused decided-again $p',
      );
    });

    test('a decision on an entry of a decision chain is a second decision on '
        'its proposal', () async {
      final p = await propose();
      final d = ok(await sendAs(flightDirector, allow(p)));
      expect(await sendAs(flightDirector, deny(d)), 'refused decided-again $p');
      final o = ok(await sendAs(flightDirector, outcome(d, 'nothing ran')));
      expect(
        await sendAs(flightDirector, allow(o)),
        'refused decided-again $p',
      );
    });

    test('a decision stays registered when the bytes of its trajectory are '
        'lost', () async {
      final assigned = ok(
        await sendAs(
          loop,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"$trajectory","mission":"$mission",'
          '"loopUser":"$loop","suit":"5004"}',
        ),
      );
      final p = ok(await sendAs(loop, 'proposed\n$assigned\nfetch a page'));
      final d = ok(await sendAs(flightDirector, allow(p)));
      for (final lost in [assigned, p]) {
        File('${dir.path}/objects/${lost.substring(0, 2)}/${lost.substring(2)}')
            .deleteSync();
        await restart();
        expect(
          await sendAs(driver, outcome(d, 'ran it')),
          'refused not-owner',
          reason: 'lost $lost',
        );
        expect(
          await sendAs(flightDirector, '${deny(p)} again'),
          'refused decided-again $p',
          reason: 'lost $lost',
        );
      }
    });

    /// Deletes the bytes of entry [id], so a restart reads it as a hole.
    void lose(String id) =>
        File('${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}')
            .deleteSync();

    test('a lost decision still holds its proposal and its chain', () async {
      final p = await propose();
      final d = ok(await sendAs(flightDirector, allow(p)));
      lose(d);
      await restart();
      expect(
        await sendAs(flightDirector, '${deny(p)} again'),
        'refused hole $d',
      );
      expect(await sendAs(driver, outcome(d, 'ran it')), 'refused hole $d');
      // Naming it as previous waits on its bytes too: whether it was a
      // decision is in them.
      expect(
        await sendAs(flightDirector, deny(p).replaceFirst('\n-\n', '\n$d\n')),
        'refused hole $d',
      );
    });

    test('an attached chain whose trajectory is lost answers hole, never as '
        'unowned', () async {
      final assigned = ok(
        await sendAs(
          loop,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"$trajectory","mission":"$mission",'
          '"loopUser":"$loop","suit":"5004"}',
        ),
      );
      final r = ok(await sendAs(loop, 'reply-chunk\n-\n$assigned\nchunk 1'));
      lose(assigned);
      await restart();
      // Read as unowned, any sender of reply-chunk could extend it.
      expect(
        await sendAs(loop, 'reply-chunk\n$r\nchunk 2'),
        'refused hole $assigned',
      );
      expect(
        await sendAs(loop, 'reply-chunk\n-\n$r\nchunk on it'),
        'refused hole $assigned',
      );
      expect(await sendAs(flightDirector, deny(r)), 'refused hole $assigned');
    });

    test('a decision on an entry whose trajectory is lost waits for its '
        'bytes', () async {
      final assigned = ok(
        await sendAs(
          loop,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"$trajectory","mission":"$mission",'
          '"loopUser":"$loop","suit":"5004"}',
        ),
      );
      final p = ok(await sendAs(loop, 'proposed\n$assigned\nfetch a page'));
      lose(assigned);
      await restart();
      expect(await sendAs(flightDirector, allow(p)), 'refused hole $assigned');
    });

    test(
      "a chain attached to a decision is its proposal's trajectory's",
      () async {
        final p = await propose();
        final d = ok(await sendAs(flightDirector, allow(p)));
        ok(await sendAs(loop, 'reply-chunk\n-\n$d\nchunk 1'));
        ok(await closeTrajectory(trajectory));
        expect(
          await sendAs(loop, 'reply-chunk\n-\n$d\nchunk 2'),
          'refused trajectory-closed $trajectory',
        );
        // A deny on an entry on no chain joins no trajectory.
        service.record.add(bytesOf('no header'));
        final plain = ObjectId.of(bytesOf('no header')).hex;
        await restart();
        final denied = ok(await sendAs(flightDirector, deny(plain)));
        expect(
          await sendAs(loop, 'reply-chunk\n-\n$denied\nchunk'),
          'refused parent-unowned',
        );
      },
    );

    test('a chain attached to a decision whose trajectory is lost answers '
        'hole', () async {
      final assigned = ok(
        await sendAs(
          loop,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"$trajectory","mission":"$mission",'
          '"loopUser":"$loop","suit":"5004"}',
        ),
      );
      final p = ok(await sendAs(loop, 'proposed\n$assigned\nfetch a page'));
      final d = ok(await sendAs(flightDirector, allow(p)));
      lose(assigned);
      await restart();
      expect(
        await sendAs(loop, 'reply-chunk\n-\n$d\nchunk'),
        'refused hole $assigned',
      );
    });

    test('a deny attaches to an entry of any kind', () async {
      final p = await propose();
      final turn = ok(await sendAs(loop, 'turn\n$p\nnot a proposal'));
      ok(await sendAs(flightDirector, deny(turn)));
      expect(
        await sendAs(flightDirector, '${deny(turn)} again'),
        'refused decided-again $turn',
      );
    });

    test('a decision is refused what an attached root is', () async {
      final unowned = ok(await sendAs(loop, 'turn\n-\nloose'));
      expect(
        await sendAs(flightDirector, allow(unowned)),
        'refused parent-unowned',
      );
      // A deny dispatches nothing, so an entry no trajectory owns takes one.
      ok(await sendAs(flightDirector, deny(unowned)));
      final unknown = 'c0' * 32;
      expect(
        await sendAs(flightDirector, allow(unknown)),
        'refused unknown $unknown',
      );
      for (final bad in [
        'flight-director-decision-on-action\n-\nno parent',
        'flight-director-decision-on-action\n-\n',
        'flight-director-decision-on-action\n-\n$unknown\ndriver web\nallowed',
        'flight-director-decision-on-action\n-\n$unknown\ndriver w b\nvalid-until 1\n',
        'flight-director-decision-on-action\n-\n$unknown\ndriver web\nvalid-until -1\n',
        // A head with no empty line after it.
        'flight-director-decision-on-action\n-\n$unknown\ndriver web\n'
            'valid-until 1\nallowed',
        'flight-director-decision-on-action\n-\n$unknown\ndenied',
      ]) {
        expect(
          await sendAs(flightDirector, bad),
          'refused decision-body',
          reason: bad,
        );
      }
    });

    test('a decision names no previous outside a decision chain', () async {
      final p = await propose();
      final c = ok(await closeTrajectory('a9' * 32));
      expect(
        await sendAs(flightDirector, deny(p).replaceFirst('\n-\n', '\n$c\n')),
        'refused decision-not-root',
      );
      // On the service's own chain too: the dispatch rule answers first.
      final at = [for (var i = count(); i > 0; i--) i]
          .firstWhere((i) => object(i).startsWith('started\n'));
      final started = ObjectId.of(bytesOf(object(at))).hex;
      expect(
        await sendAs(
          flightDirector,
          deny(p).replaceFirst('\n-\n', '\n$started\n'),
        ),
        'refused decision-not-root',
      );
      expect(
        await sendAs(flightDirector, outcome(started, 'ran it')),
        'refused outcome-not-root',
      );
    });

    test('an outcome is never a root, and extends only a decision', () async {
      expect(
        await sendAs(flightDirector, outcome('-', 'root outcome')),
        'refused outcome-not-root',
      );
      expect(
        await sendAs(driver, outcome('-', 'root outcome')),
        'refused outcome-not-root',
      );
      final p = await propose();
      final loose = ok(await sendAs(loop, 'turn\n-\nloose'));
      expect(
        await sendAs(driver, outcome(loose, 'ran it')),
        'refused outcome-not-root',
      );
      expect(
        await sendAs(flightDirector, outcome(p, 'ran it')),
        'refused outcome-not-root',
      );
    });

    test(
      'a deny attaches to an entry on no chain; an Allow does not',
      () async {
        // Not through the service, which refuses a request with no header.
        service.record.add(bytesOf('no header'));
        final plain = ObjectId.of(bytesOf('no header')).hex;
        await restart();
        expect(
          await sendAs(flightDirector, allow(plain)),
          'refused parent-unowned',
        );
        ok(await sendAs(flightDirector, deny(plain)));
        expect(
          await sendAs(flightDirector, '${deny(plain)} again'),
          'refused decided-again $plain',
        );
      },
    );

    test('only a user that may send decisions extends a decision', () async {
      final p = await propose();
      final d = ok(await sendAs(flightDirector, allow(p)));
      expect(await sendAs(driver, outcome(d, 'ran it')), 'refused not-owner');
      ok(await sendAs(flightDirector, outcome(d, 'nothing ran: expired')));
    });

    test('close refuses an Allow, but not a deny or the flight director\'s '
        'ending', () async {
      final p1 = await propose();
      final d = ok(await sendAs(flightDirector, allow(p1)));
      final p2 = ok(await sendAs(loop, 'proposed\n$p1\nanother'));
      final p3 = ok(await sendAs(loop, 'proposed\n$p2\na third'));
      ok(await closeTrajectory(trajectory));
      expect(
        await sendAs(flightDirector, allow(p2)),
        'refused trajectory-closed $trajectory',
      );
      ok(await sendAs(flightDirector, deny(p3)));
      ok(await sendAs(flightDirector, outcome(d, 'nothing ran: closed')));
    });

    test('a decision is refused while a hole may be one on its '
        'proposal', () async {
      final p = await propose();
      final lost = ok(await sendAs(loop, 'turn\n-\nlost later'));
      File('${dir.path}/objects/${lost.substring(0, 2)}/${lost.substring(2)}')
          .deleteSync();
      await restart();
      expect(await sendAs(flightDirector, deny(p)), 'refused hole $lost');
      // Before any final word: on a loose entry too.
      final loose = ok(await sendAs(loop, 'turn\n-\nloose'));
      final early = ok(await sendAs(loop, 'turn\n-\nearly'));
      final lostAfter = ok(await sendAs(loop, 'turn\n-\nlost after'));
      lose(lostAfter);
      await restart();
      expect(
        await sendAs(flightDirector, allow(loose)),
        'refused hole $lostAfter',
      );
      expect(
        await sendAs(flightDirector, deny(early)),
        'refused hole $lostAfter',
      );
    });

    test('a restart refuses exactly what the live service did', () async {
      final p = await propose();
      final d = ok(await sendAs(flightDirector, allow(p)));
      ok(await closeTrajectory(trajectory));
      await restart();
      expect(await sendAs(flightDirector, deny(p)), 'refused decided-again $p');
      expect(await sendAs(driver, outcome(d, 'ran it')), 'refused not-owner');
      expect(
        await sendAs(flightDirector, outcome('-', 'root')),
        'refused outcome-not-root',
      );
      ok(await sendAs(flightDirector, outcome(d, 'nothing ran: closed')));
    });

    test('a table cannot list a decision as attaching', () {
      expect(
        () => SenderTable.parse(
          bytesOf('attaching: flight-director-decision-on-action\n'),
        ),
        throwsFormatException,
      );
    });
  });

  group('drivers', () {
    const loop = 5001,
        flightDirector = 5002,
        web = 5003,
        files = 5006,
        other = 5007;
    const table =
        '$loop users-assigned-to-trajectory proposed model-request\n'
        '$flightDirector flight-director-decision-on-action '
        'outcome-of-proposed-action trajectory-closed driver-version-expected\n'
        '$web driver-process-serving driver-process-stopped take '
        'outcome-of-proposed-action\n'
        '$files driver-process-serving driver-process-stopped take '
        'outcome-of-proposed-action\n'
        '$other driver-process-serving take\n'
        'driver: web $web=web-driver.service\n'
        'driver: files $files=file-driver@suit-3.service\n'
        'driver-reads: web model-request\n';
    final trajectory = 'a1' * 32, mission = 'b1' * 32;

    /// The user on the other end of the next socket, either one.
    var user = loop;

    /// The `valid-until` of every `Allow` here, in milliseconds.
    const validUntil = 1764900000000;

    /// The logbook's clock: before [validUntil] unless a test moves it.
    var now = DateTime.fromMillisecondsSinceEpoch(validUntil - 1000);

    /// What the next socket's process reads as: its pid, the unit it runs
    /// in (each user's own `driver:` unit unless a test says otherwise, and
    /// none for a user no line names), and the version its slice names.
    var pid = 100;
    var unitOf = <int, String>{};
    var running = 'a' * 40;
    var readable = true;

    /// The pids whose processes have ended, and those whose life cannot be
    /// read.
    final ended = <int>{};
    final unknown = <int>{};

    /// The version [sha] running in [unit], read from the cgroup infra puts
    /// it in: a suit's template unit under intersyntactic.slice, any other
    /// under system.slice.
    DriverVersion versionOf(String sha, String unit) {
      final parent = unit.contains('@') ? 'intersyntactic' : 'system';
      return DriverVersion.parse(
        '0::/$parent.slice/$parent-version_${sha}_${'c' * 12}.slice/$unit',
      )!;
    }

    DriverProcessReading readProcess(Socket _) {
      final unit = unitOf[user];
      if (!readable || unit == null) {
        return const DriverProcessUnread(.notInAVersionSlice);
      }
      return DriverProcessRead.of(
        _FakeProcess(pid, ended, unknown),
        versionOf(running, unit),
      )!;
    }

    Future<void> startWith(String table) async {
      await service.close();
      service = await LogbookService.start(
        dir,
        SenderTable.parse(bytesOf(table)),
        socket,
        readSocket: readSocket,
        uidOf: (name) => UserId.parse(int.parse(name)),
        socketUserReader: SocketUserReader(
          kernel: Kernel.linux,
          readOption: (_, _) =>
              Uint8List(12)
                ..buffer.asByteData().setUint32(4, user, Endian.host),
          overflowUid: () => 65534,
        ),
        readDriverProcess: readProcess,
        now: () => now,
      );
    }

    Future<String> sendAs(int as, String request) {
      user = as;
      return send(socket, request);
    }

    String ok(String answer) {
      expect(answer, startsWith('ok '));
      return answer.substring('ok '.length);
    }

    /// The first thing the read socket answers [request] from [as].
    Future<Object?> readAs(int as, String request) async {
      user = as;
      final reader = await Reader.open(readSocket, request);
      final first = await reader.next();
      await reader.close();
      return first;
    }

    /// The ids the read socket sends [as] for [request], up to `caught-up`,
    /// or the line it answers instead.
    Future<Object> subscribeAs(int as, String request) async {
      user = as;
      final reader = await Reader.open(readSocket, request);
      final got = <String>[];
      for (var item = await reader.next(); item != null;) {
        if (item is! Frame) {
          await reader.close();
          return item.toString().startsWith('caught-up') ? got : item;
        }
        got.add(item.hash);
        item = await reader.next();
      }
      await reader.close();
      return got;
    }

    /// Whether `get` reaches [entry] for [as].
    Future<bool> getsAs(int as, String entry) async =>
        await readAs(as, 'get $entry') is Frame;

    Future<void> restart() => startWith(table);

    late String proposal, request;

    /// An `Allow` on [on] to [driver], listing [reads] for its driver to
    /// read.
    String allow(String on, String driver, {List<String> reads = const []}) =>
        'flight-director-decision-on-action\n-\n$on\ndriver $driver\n'
        'valid-until $validUntil\n'
        '${[for (final read in reads) 'reads $read\n'].join()}\nallowed';

    setUp(() async {
      user = loop;
      now = DateTime.fromMillisecondsSinceEpoch(validUntil - 1000);
      pid = 100;
      unitOf = {
        web: 'web-driver.service',
        files: 'file-driver@suit-3.service',
        other: 'other.service',
      };
      running = 'a' * 40;
      readable = true;
      ended.clear();
      unknown.clear();
      await restart();
      final assigned = ok(
        await sendAs(
          loop,
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"$trajectory","mission":"$mission",'
          '"loopUser":"$loop","suit":"5004"}',
        ),
      );
      proposal = ok(await sendAs(loop, 'proposed\n$assigned\ncall a model'));
      request = ok(await sendAs(loop, 'model-request\n$proposal\nhello'));
    });

    group('live text', () {
      String livePermission(String on, {String driver = 'files'}) =>
          'flight-director-decision-on-action\n-\n$on\ndriver $driver\n'
          'valid-until $validUntil\nlive-text\n\nwhere it goes';
      String take(String on, int as) =>
          'take\n$on\nuser $as\nnonce ${'d' * 32}\n';
      String live(String call, String text) =>
          'live $call ${bytesOf(text).length}\n$text';

      /// The model call's `Allow`, taken by web; the live permission on it,
      /// taken by files; and the two takes.
      late String call, permission, callTake, permissionTake;

      Future<LiveListener> listen([int as = files]) async {
        user = as;
        return LiveListener.open(readSocket, permission);
      }

      setUp(() async {
        for (final driver in ['web', 'files']) {
          ok(
            await sendAs(
              flightDirector,
              'driver-version-expected\n-\ndriver $driver\n'
              'version $running-${'c' * 12}\n',
            ),
          );
        }
        call = ok(await sendAs(flightDirector, allow(proposal, 'web')));
        permission = ok(await sendAs(flightDirector, livePermission(call)));
        callTake = ok(await sendAs(web, take(call, web)));
        pid = 200;
        permissionTake = ok(await sendAs(files, take(permission, files)));
        pid = 100;
      });

      /// A listener on [permission] from the process that took it.
      Future<LiveListener> listening() async {
        pid = 200;
        final listener = await listen();
        expect(await listener.next(), 'listening');
        pid = 100;
        return listener;
      }

      test(
        'goes to the listener as it is sent, and is never recorded',
        () async {
          final before = count();
          final listener = await listening();
          expect(await sendAs(web, live(call, 'Hel')), 'passed');
          expect(await listener.next(), 'text Hel');
          expect(await sendAs(web, live(call, 'Hello\nthé')), 'passed');
          expect(await listener.next(), 'text Hello\nthé');
          expect(await sendAs(web, live(call, '')), 'passed');
          expect(await listener.next(), 'text ');
          expect(count(), before);
          for (final file in dir.listSync(recursive: true).whereType<File>()) {
            expect(
              latin1.decode(file.readAsBytesSync()),
              isNot(contains('Hello')),
              reason: file.path,
            );
          }
          await listener.close();
        },
      );

      test('is dropped while nobody listens', () async {
        expect(await sendAs(web, live(call, 'a')), 'nobody-listening');
        final listener = await listening();
        expect(await sendAs(web, live(call, 'ab')), 'passed');
        expect(await listener.next(), 'text ab');
        await listener.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(await sendAs(web, live(call, 'abc')), 'nobody-listening');
        // The same process may listen again on the same take.
        final again = await listening();
        expect(await sendAs(web, live(call, 'abcd')), 'passed');
        expect(await again.next(), 'text abcd');
        await again.close();
      });

      test('has nobody listening for a call with no live permission', () async {
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        ok(await sendAs(web, take(other, web)));
        expect(await sendAs(web, live(other, 'a')), 'nobody-listening');
      });

      test('comes only from the live process of the user that took the '
          'call', () async {
        final listener = await listening();
        // Another driver's user hears the same as for no call at all.
        expect(await sendAs(files, live(call, 'a')), 'refused unknown $call');
        // A user of no driver hears the same whether or not the call exists.
        for (final as in [loop, flightDirector, other]) {
          for (final id in [call, 'f' * 64]) {
            expect(
              await sendAs(as, live(id, 'a')),
              'refused not-a-user-of-the-driver',
            );
          }
        }
        pid = 101;
        expect(
          await sendAs(web, live(call, 'a')),
          'refused taking-driver-process-alive',
        );
        unitOf[web] = 'other.service';
        expect(
          await sendAs(web, live(call, 'a')),
          'refused not-in-the-driver-unit',
        );
        unitOf[web] = 'web-driver.service';
        ended.add(100);
        expect(await sendAs(web, live(call, 'from the next')), 'passed');
        expect(await listener.next(), 'text from the next');
        await listener.close();
      });

      test('names the call by its Allow alone', () async {
        // The live permission is an Allow files took, but not a call.
        pid = 200;
        for (final id in [permission, permissionTake, proposal]) {
          expect(
            await sendAs(files, live(id, 'a')),
            'refused unknown $id',
            reason: id,
          );
        }
        pid = 100;
        expect(
          await sendAs(web, live(callTake, 'a')),
          'refused unknown $callTake',
        );
        expect(
          await sendAs(web, live('f' * 64, 'a')),
          'refused unknown ${'f' * 64}',
        );
      });

      test('waits for the take', () async {
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        expect(await sendAs(web, live(other, 'a')), 'refused not-owner');
      });

      test('is refused when it is not whole, not text or too long', () async {
        final listener = await listening();
        for (final bad in [
          'live $call 5\nHell',
          'live $call 3\nHell',
          'live $call\nHell',
          'live ',
        ]) {
          expect(
            await sendAs(web, bad),
            'refused live-text-request',
            reason: bad,
          );
        }
        expect(await sendAs(web, live(call, 'a' * 65536)), 'passed');
        expect(await listener.next(), 'text ${'a' * 65536}');
        expect(await sendAs(web, live(call, 'a' * 65537)), 'refused too-large');
        await listener.close();
      });

      test('ends when the call has its outcome', () async {
        final listener = await listening();
        expect(await sendAs(web, live(call, 'all of it')), 'passed');
        ok(await sendAs(web, 'outcome-of-proposed-action\n$callTake\nran'));
        expect(await listener.next(), 'text all of it');
        expect(await listener.next(), 'ended');
        expect(await listener.next(), isNull);
        expect(await sendAs(web, live(call, 'more')), 'refused not-owner');
        // Its driver still owes the permission an outcome, and hears that
        // the text has ended if it listens again.
        final late = await listening();
        expect(await late.next(), 'ended');
        pid = 200;
        ok(
          await sendAs(
            files,
            'outcome-of-proposed-action\n$permissionTake\nshown',
          ),
        );
        expect(
          await readAs(files, 'listen $permission'),
          'refused not-taken $permission',
        );
      });

      test('ends when the permission has its outcome', () async {
        final listener = await listening();
        pid = 200;
        ok(
          await sendAs(
            files,
            'outcome-of-proposed-action\n$permissionTake\nstopped',
          ),
        );
        expect(await listener.next(), 'ended');
        pid = 100;
        expect(await sendAs(web, live(call, 'a')), 'nobody-listening');
      });

      test('ends when the trajectory closes', () async {
        final listener = await listening();
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"event":"${'e0' * 32}","by":"rules",'
            '"trajectory":"$trajectory","mission":"$mission","reading":{}}',
          ),
        );
        expect(await listener.next(), 'ended');
        expect(
          await sendAs(web, live(call, 'a')),
          'refused trajectory-closed $trajectory',
        );
        expect(await (await listening()).next(), 'ended');
      });

      test('ends when the call expired untaken', () async {
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        permission = ok(await sendAs(flightDirector, livePermission(other)));
        pid = 200;
        ok(await sendAs(files, take(permission, files)));
        final listener = await listening();
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        ok(
          await sendAs(
            flightDirector,
            'outcome-of-proposed-action\n$other\nexpired',
          ),
        );
        expect(await listener.next(), 'ended');
      });

      test('is heard only by the live process of the user that took the '
          'permission', () async {
        expect(
          await readAs(web, 'listen $permission'),
          'refused unknown $permission',
        );
        expect(
          await readAs(loop, 'listen $permission'),
          'refused unknown $permission',
        );
        // files took it from 200, which is alive.
        expect(
          await readAs(files, 'listen $permission'),
          'refused not-taken $permission',
        );
        unitOf[files] = 'other.service';
        expect(
          await readAs(files, 'listen $permission'),
          'refused unknown $permission',
        );
        unitOf[files] = 'file-driver@suit-3.service';
        ended.add(200);
        expect(await readAs(files, 'listen $permission'), 'listening');
      });

      test('is heard on a live permission alone, taken', () async {
        expect(await readAs(web, 'listen $call'), 'refused unknown $call');
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        permission = ok(await sendAs(flightDirector, livePermission(other)));
        pid = 200;
        expect(
          await readAs(files, 'listen $permission'),
          'refused not-taken $permission',
        );
        expect(
          await readAs(files, 'listen ${'f' * 64}'),
          'refused unknown ${'f' * 64}',
        );
        expect(await readAs(files, 'listen x'), 'refused not-a-request');
      });

      test('goes to the newest connection alone, however lately the last one '
          'was left', () async {
        final left = await listening();
        final listener = await listening();
        expect(await left.next(), isNull);
        expect(await sendAs(web, live(call, 'a')), 'passed');
        expect(await listener.next(), 'text a');
        await listener.close();
      });

      test('is neither passed nor heard while the outcome of its permission '
          'is lost', () async {
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        permission = ok(await sendAs(flightDirector, livePermission(other)));
        pid = 200;
        final taken = ok(await sendAs(files, take(permission, files)));
        final listener = await listening();
        pid = 200;
        final lost = ok(
          await sendAs(files, 'outcome-of-proposed-action\n$taken\nshown'),
        );
        expect(await listener.next(), 'ended');
        pid = 100;
        ok(await sendAs(web, take(other, web)));
        await service.close();
        File('${dir.path}/objects/${lost.substring(0, 2)}/${lost.substring(2)}')
            .deleteSync();
        await restart();
        expect(await sendAs(web, live(other, 'a')), 'nobody-listening');
        pid = 200;
        expect(await readAs(files, 'listen $permission'), 'refused hole $lost');
      });

      test('has not ended while the take of its permission is lost', () async {
        await service.close();
        File object(String id) => File(
          '${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}',
        );
        final lostTake = object(permissionTake).readAsBytesSync();
        // An entry before the call, which holds nothing of it up.
        object(request).deleteSync();
        await restart();
        final listener = await listening();
        object(permissionTake).deleteSync();
        // Healing one entry reads the whole logbook back.
        ok(await sendAs(loop, 'model-request\n$proposal\nhello'));
        pid = 200;
        expect(
          await readAs(files, 'listen $permission'),
          'refused hole $permissionTake',
        );
        ok(await sendAs(files, utf8.decode(lostTake)));
        pid = 100;
        expect(await sendAs(web, live(call, 'a')), 'passed');
        expect(await listener.next(), 'text a');
        await listener.close();
      });

      test('a slow listener holds up no one, and hears the newest', () async {
        final listener = await listening();
        listener.pause();
        for (var n = 0; n < 60; n++) {
          final text = '$n '.padRight(65536, '.');
          expect(await sendAs(web, live(call, text)), 'passed');
        }
        ok(await sendAs(loop, 'proposed\n$request\nstill written'));
        ok(await sendAs(web, 'outcome-of-proposed-action\n$callTake\nran'));
        listener.resume();
        final heard = <int>[];
        while (true) {
          final next = await listener.next();
          if (next == 'ended') break;
          heard.add(int.parse(next!.split(' ')[1]));
        }
        expect(heard.last, 59);
        expect(heard.length, lessThan(60));
        expect(heard, [...heard]..sort());
      });

      test(
        'goes on after a restart of the service, from a new listener',
        () async {
          final listener = await listening();
          await restart();
          expect(await listener.next(), isNull);
          expect(await sendAs(web, live(call, 'a')), 'nobody-listening');
          final again = await listening();
          expect(await sendAs(web, live(call, 'ab')), 'passed');
          expect(await again.next(), 'text ab');
          await again.close();
        },
      );

      test('after a restart, is one process of each driver user to send and to '
          'hear', () async {
        await restart();
        final listener = await listening();
        expect(await sendAs(web, live(call, 'a')), 'passed');
        await listener.close();
        pid = 101;
        expect(
          await sendAs(web, live(call, 'a')),
          'refused taking-driver-process-alive',
        );
        pid = 201;
        expect(
          await readAs(files, 'listen $permission'),
          'refused not-taken $permission',
        );
      });

      test('is heard by the user that took the permission, not another of its '
          'driver', () async {
        const second = 5008;
        await startWith(
          '$table$second take\n'
          'driver: files $second=file-driver@suit-4.service\n',
        );
        unitOf[second] = 'file-driver@suit-4.service';
        pid = 300;
        expect(
          await readAs(second, 'listen $permission'),
          'refused not-taken $permission',
        );
      });

      test('comes from the user that took the call, not another of its '
          'driver', () async {
        const second = 5008;
        await startWith(
          '$table$second take\ndriver: web $second=web-driver-2.service\n',
        );
        unitOf[second] = 'web-driver-2.service';
        pid = 300;
        expect(await sendAs(second, live(call, 'a')), 'refused not-owner');
      });

      test('is not passed once the permission has its outcome, though a slow '
          'listener has yet to hear it ended', () async {
        final listener = await listening();
        listener.pause();
        for (var n = 0; n < 60; n++) {
          expect(await sendAs(web, live(call, 'x' * 65536)), 'passed');
        }
        pid = 200;
        ok(
          await sendAs(
            files,
            'outcome-of-proposed-action\n$permissionTake\nstopped',
          ),
        );
        pid = 100;
        expect(await sendAs(web, live(call, 'late')), 'nobody-listening');
        listener.resume();
        var last = '';
        for (var next = await listener.next(); next != 'ended';) {
          last = next!;
          next = await listener.next();
        }
        expect(last, isNot(contains('late')));
      });

      test('is refused while a lost entry may have ended it', () async {
        final lost = ok(await sendAs(loop, 'proposed\n$request\nlost'));
        final listener = await listening();
        await listener.close();
        await service.close();
        File('${dir.path}/objects/${lost.substring(0, 2)}/${lost.substring(2)}')
            .deleteSync();
        await restart();
        expect(await sendAs(web, live(call, 'a')), 'refused hole $lost');
        ok(await sendAs(loop, 'proposed\n$request\nlost'));
        expect(await sendAs(web, live(call, 'a')), 'nobody-listening');
      });

      test('a call has one live permission, on its own Allow', () async {
        expect(
          await sendAs(flightDirector, livePermission(call, driver: 'web')),
          'refused decided-again $call',
        );
        expect(
          await sendAs(flightDirector, livePermission(call)),
          'refused duplicate $permission',
        );
        final denied = ok(
          await sendAs(
            flightDirector,
            'flight-director-decision-on-action\n-\n$request\n\ndenied',
          ),
        );
        for (final on in [permission, callTake, proposal, denied, request]) {
          expect(
            await sendAs(flightDirector, livePermission(on)),
            'refused live-text-not-on-an-allow',
            reason: on,
          );
        }
        // An Allow or a deny on an Allow is what it was before.
        for (final body in [allow(call, 'files'), allow(permission, 'web')]) {
          expect(
            await sendAs(flightDirector, body),
            startsWith('refused decided-again '),
          );
        }
      });

      test('no live permission is given once the trajectory closed', () async {
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"event":"${'e0' * 32}","by":"rules",'
            '"trajectory":"$trajectory","mission":"$mission","reading":{}}',
          ),
        );
        expect(
          await sendAs(flightDirector, livePermission(other)),
          'refused trajectory-closed $trajectory',
        );
      });

      test("passes between is_logbook_client's two ends", () async {
        final writer = LogbookWriter(socket.path);
        final reader = LogbookReader(readSocket.path);
        user = files;
        pid = 200;
        final heard = StreamIterator(
          reader.listenForLiveText(ObjectId.parse(permission)!),
        );
        Future<LiveTextHeard> next() async {
          expect(
            await heard.moveNext().timeout(const Duration(seconds: 5)),
            isTrue,
          );
          return heard.current;
        }

        expect(await next(), isA<ListeningForLiveText>());
        user = web;
        pid = 100;
        Future<LiveTextAnswer> pass(String text) async => switch (await writer
            .passLiveText(ObjectId.parse(call)!, LiveText.of(text)!)) {
          LiveTextAnswered(:final answer) => answer,
          LiveTextUnanswered(:final why) => fail(why),
        };
        expect(await pass('Hé'), isA<LiveTextPassed>());
        expect((await next() as LiveTextArrived).text.text, 'Hé');
        expect(await pass(''), isA<LiveTextPassed>());
        expect((await next() as LiveTextArrived).text.text, '');
        ok(await sendAs(web, 'outcome-of-proposed-action\n$callTake\nran'));
        expect(await next(), isA<LiveTextEnded>());
        expect(await heard.moveNext(), isFalse);
        expect(
          await pass('late'),
          isA<LiveTextRefused>().having(
            (r) => r.refusal,
            'refusal',
            const RefusedWithoutDetail(.notOwner),
          ),
        );
        // files, from a process that is not its live one.
        user = files;
        await expectLater(
          reader.listenForLiveText(ObjectId.parse(permission)!),
          emitsError(isA<ReadRefused>()),
        );
        // A service that goes away has not ended the text.
        final other = ok(await sendAs(flightDirector, allow(request, 'web')));
        permission = ok(await sendAs(flightDirector, livePermission(other)));
        pid = 200;
        ok(await sendAs(files, take(permission, files)));
        final cut = expectLater(
          reader.listenForLiveText(ObjectId.parse(permission)!),
          emitsInOrder([
            isA<ListeningForLiveText>(),
            emitsError(isA<ReadUnreachable>()),
            emitsDone,
          ]),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await restart();
        await cut;
      });
    });

    group('driver-process-serving and -stopped', () {
      for (final kind in ['driver-process-serving', 'driver-process-stopped']) {
        test('$kind comes only from a user of the driver it names', () async {
          ok(await sendAs(web, '$kind\n-\ndriver web\nrun 1'));
          ok(await sendAs(files, '$kind\n-\ndriver files\nrun 1'));
          expect(
            await sendAs(files, '$kind\n-\ndriver web\nrun 2'),
            'refused not-a-user-of-the-driver',
          );
          expect(
            await sendAs(web, '$kind\n-\ndriver files\nrun 2'),
            'refused not-a-user-of-the-driver',
          );
        });

        test('$kind needs a whole driver line first', () async {
          for (final body in ['', 'run 1', 'driver\n', 'driver w b\n']) {
            expect(
              await sendAs(web, '$kind\n-\n$body'),
              'refused driver-line',
              reason: body,
            );
          }
        });
      }

      test('a user no driver: line names speaks for no driver', () async {
        expect(
          await sendAs(other, 'driver-process-serving\n-\ndriver web\nrun 1'),
          'refused not-a-user-of-the-driver',
        );
      });
    });

    group('reading', () {
      test("a driver's users subscribe to its own decision chains alone", () async {
        final toWeb = ok(await sendAs(flightDirector, allow(proposal, 'web')));
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        final webOutcome = ok(
          await sendAs(
            flightDirector,
            'outcome-of-proposed-action\n$toWeb\nnone',
          ),
        );
        final toFiles = ok(
          await sendAs(flightDirector, allow(request, 'files')),
        );
        const kinds =
            'flight-director-decision-on-action,take,outcome-of-proposed-action';
        expect(await subscribeAs(web, 'subscribe $kinds from start'), [
          toWeb,
          webOutcome,
        ]);
        expect(await subscribeAs(files, 'subscribe $kinds from start'), [
          toFiles,
        ]);
        expect(await getsAs(web, toFiles), isFalse);
        expect(await getsAs(files, webOutcome), isFalse);
        expect(await readAs(web, 'tip $toWeb'), 'tip $webOutcome');
      });

      test('a deny is no driver\'s', () async {
        final denied = ok(
          await sendAs(
            flightDirector,
            'flight-director-decision-on-action\n-\n$proposal\n\ndenied',
          ),
        );
        expect(await getsAs(web, denied), isFalse);
        expect(await getsAs(files, denied), isFalse);
      });

      test('a user no driver: line names reads no decision', () async {
        ok(await sendAs(flightDirector, allow(proposal, 'web')));
        expect(
          await readAs(
            other,
            'subscribe flight-director-decision-on-action from start',
          ),
          'refused not-granted flight-director-decision-on-action',
        );
      });

      test("driver-reads: kinds are reached by get, from an Allow to the "
          'driver that lists them, until the trajectory closes', () async {
        expect(await getsAs(web, request), isFalse);
        ok(
          await sendAs(
            flightDirector,
            allow(proposal, 'web', reads: [request]),
          ),
        );
        expect(await getsAs(web, request), isTrue);
        // Never by subscribing: that grant starts after what it covers.
        expect(
          await readAs(web, 'subscribe model-request from start'),
          'refused not-granted model-request',
        );
        // Another driver's line, or none, reaches nothing.
        expect(await getsAs(files, request), isFalse);
        expect(await getsAs(web, proposal), isFalse);
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
          ),
        );
        expect(await getsAs(web, request), isFalse);
      });

      test("a driver-reads: kind on another driver's decision chain stays "
          "that driver's", () async {
        final toFiles = ok(
          await sendAs(flightDirector, allow(request, 'files')),
        );
        ok(await sendAs(flightDirector, allow(proposal, 'web')));
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        // The flight director may extend a decision chain with any kind it may send.
        await startWith(
          table.replaceFirst('trajectory-closed', 'model-request'),
        );
        final onFiles = ok(
          await sendAs(flightDirector, 'model-request\n$toFiles\nfiles only'),
        );
        expect(await getsAs(files, onFiles), isTrue);
        expect(await getsAs(web, onFiles), isFalse);
      });

      test('ending the mission ends the driver-reads: grant', () async {
        ok(
          await sendAs(
            flightDirector,
            allow(proposal, 'web', reads: [request]),
          ),
        );
        expect(await getsAs(web, request), isTrue);
        await startWith(
          table.replaceFirst('trajectory-closed', 'mission-ended'),
        );
        ok(
          await sendAs(
            flightDirector,
            'mission-ended\n-\n{"mission":"$mission"}',
          ),
        );
        expect(await getsAs(web, request), isFalse);
      });

      test('an Allow to another driver opens no driver-reads: grant', () async {
        ok(
          await sendAs(
            flightDirector,
            allow(proposal, 'files', reads: [request]),
          ),
        );
        expect(await getsAs(web, request), isFalse);
      });

      test('driver-reads: reaches only what an Allow to the driver lists, '
          'never the rest of its trajectory', () async {
        // Another request on the trajectory, allowed to another driver, and
        // one never decided.
        final second = ok(
          await sendAs(loop, 'proposed\n$request\ncall another model'),
        );
        final toFiles = ok(
          await sendAs(loop, 'model-request\n$second\nfor files'),
        );
        final undecided = ok(
          await sendAs(loop, 'model-request\n$toFiles\nnever decided'),
        );
        ok(
          await sendAs(
            flightDirector,
            allow(second, 'files', reads: [toFiles]),
          ),
        );
        ok(
          await sendAs(
            flightDirector,
            allow(proposal, 'web', reads: [request]),
          ),
        );
        expect(await getsAs(web, request), isTrue);
        expect(await getsAs(web, toFiles), isFalse);
        expect(await getsAs(web, undecided), isFalse);
        // An Allow that lists nothing reaches nothing.
        final third = ok(await sendAs(loop, 'proposed\n$undecided\nask again'));
        ok(await sendAs(flightDirector, allow(third, 'web')));
        expect(await getsAs(web, undecided), isFalse);
      });

      test('an Allow lists only entries on its own trajectory', () async {
        // 5010 is another trajectory's loop user.
        await startWith('${table}5010 model-request\n');
        final elsewhere = ok(
          await sendAs(
            loop,
            'users-assigned-to-trajectory\n-\n'
            '{"trajectory":"${'e' * 64}","mission":"$mission",'
            '"loopUser":"5010","suit":"5020"}',
          ),
        );
        final theirs = ok(
          await sendAs(5010, 'model-request\n$elsewhere\nnot yours'),
        );
        final unknownEntry = 'f' * 64;
        expect(
          await sendAs(
            flightDirector,
            allow(proposal, 'web', reads: [unknownEntry]),
          ),
          'refused unknown $unknownEntry',
        );
        expect(
          await sendAs(flightDirector, allow(proposal, 'web', reads: [theirs])),
          'refused reads-not-on-trajectory $theirs',
        );
        // A decision's chain is its driver's alone.
        final toFiles = ok(
          await sendAs(
            flightDirector,
            allow(request, 'files', reads: [request]),
          ),
        );
        expect(
          await sendAs(
            flightDirector,
            allow(proposal, 'web', reads: [toFiles]),
          ),
          'refused reads-not-on-trajectory $toFiles',
        );
        // A lost entry may be on any chain. It comes before the proposal,
        // so only the listing waits on it.
        final later = ok(
          await sendAs(loop, 'proposed\n$request\ncall a model again'),
        );
        File(
          '${dir.path}/objects/${theirs.substring(0, 2)}/${theirs.substring(2)}',
        ).deleteSync();
        await restart();
        expect(
          await sendAs(flightDirector, allow(later, 'web', reads: [theirs])),
          'refused hole $theirs',
        );
        ok(await sendAs(flightDirector, allow(later, 'web', reads: [request])));
      });

      test("an Allow lists no entry of the service's chain or of a chain no "
          'trajectory owns', () async {
        expect(object(1), startsWith('started\n'));
        final started = ObjectId.of(bytesOf(object(1))).hex;
        final serving = ok(
          await sendAs(web, 'driver-process-serving\n-\ndriver web\nrun 1'),
        );
        for (final read in [started, serving]) {
          expect(
            await sendAs(flightDirector, allow(proposal, 'web', reads: [read])),
            'refused reads-not-on-trajectory $read',
          );
        }
      });

      test('an Allow lists no entry of a chain whose owner is lost', () async {
        await startWith('${table}5010 model-request\n');
        final elsewhere = ok(
          await sendAs(
            loop,
            'users-assigned-to-trajectory\n-\n'
            '{"trajectory":"${'e' * 64}","mission":"$mission",'
            '"loopUser":"5010","suit":"5020"}',
          ),
        );
        final theirs = ok(
          await sendAs(5010, 'model-request\n$elsewhere\nnot yours'),
        );
        final later = ok(
          await sendAs(loop, 'proposed\n$request\ncall a model again'),
        );
        File(
          '${dir.path}/objects/${elsewhere.substring(0, 2)}/'
          '${elsewhere.substring(2)}',
        ).deleteSync();
        await restart();
        expect(
          await sendAs(flightDirector, allow(later, 'web', reads: [theirs])),
          'refused hole $elsewhere',
        );
      });

      group('what is admitted to a trajectory', () {
        const station = 5008, relay = 5009, otherLoop = 5010;
        const admitting =
            '$station event-admitted-to-mission\n'
            '$relay teams-event\n'
            '$otherLoop proposed model-request\n'
            'extends: event-admitted-to-mission - event-admitted-to-mission\n';
        final withAdmissions =
            table.replaceFirst(
              'driver-reads: web model-request\n',
              'driver-reads: web model-request event-admitted-to-mission '
                  'teams-event\n',
            ) +
            admitting;

        /// Another trajectory of the mission, whose loop user is [otherLoop],
        /// and a proposal on it.
        Future<String> proposalOn(String id) async {
          final assigned = ok(
            await sendAs(
              loop,
              'users-assigned-to-trajectory\n-\n'
              '{"trajectory":"$id","mission":"$mission",'
              '"loopUser":"$otherLoop","suit":"5020"}',
            ),
          );
          return ok(
            await sendAs(otherLoop, 'proposed\n$assigned\ncall a model'),
          );
        }

        String admission(String event, {String? to, String previous = '-'}) =>
            'event-admitted-to-mission\n$previous\n'
            '${jsonEncode({'by': 'rules', 'event': event, 'trajectory': ?to})}';

        String starting(String event) =>
            'event-admitted-to-mission\n-\n'
            '${jsonEncode({'event': event, 'startsTrajectory': true})}';

        void lose(String entry) => File(
          '${dir.path}/objects/${entry.substring(0, 2)}/${entry.substring(2)}',
        ).deleteSync();

        late String said;

        setUp(() async {
          await startWith(withAdmissions);
          said = ok(await sendAs(relay, 'teams-event\n-\nhello'));
        });

        test('is read by the driver of an Allow that lists it, until the '
            'trajectory closes, and after a restart', () async {
          final first = ok(await sendAs(station, admission(said)));
          final admitted = ok(
            await sendAs(
              station,
              admission(said, to: trajectory, previous: first),
            ),
          );
          expect(await getsAs(web, said), isFalse);
          ok(
            await sendAs(
              flightDirector,
              allow(proposal, 'web', reads: [admitted, said]),
            ),
          );
          for (var start = 0; start < 2; start++) {
            expect(await getsAs(web, admitted), isTrue);
            expect(await getsAs(web, said), isTrue);
            expect(await getsAs(files, said), isFalse);
            await startWith(withAdmissions);
          }
          ok(
            await sendAs(
              flightDirector,
              'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
            ),
          );
          expect(await getsAs(web, admitted), isFalse);
          expect(await getsAs(web, said), isFalse);
        });

        test('includes the admission that started it, whose id is the '
            "trajectory's", () async {
          final started = ok(await sendAs(station, starting(said)));
          final on = await proposalOn(started);
          expect(
            await sendAs(flightDirector, allow(proposal, 'web', reads: [said])),
            'refused reads-not-on-trajectory $said',
          );
          ok(
            await sendAs(
              flightDirector,
              allow(on, 'web', reads: [started, said]),
            ),
          );
          expect(await getsAs(web, started), isTrue);
          expect(await getsAs(web, said), isTrue);
        });

        test('goes one hop: what the admitted entry names is never '
            'granted', () async {
          // The entry admitted to the trajectory is itself an admission, the
          // one kind of entry whose `event` the logbook would follow.
          final inner = ok(await sendAs(station, admission(said)));
          ok(
            await sendAs(
              station,
              admission(inner, to: trajectory, previous: inner),
            ),
          );
          expect(
            await sendAs(flightDirector, allow(proposal, 'web', reads: [said])),
            'refused reads-not-on-trajectory $said',
          );
          ok(
            await sendAs(
              flightDirector,
              allow(proposal, 'web', reads: [inner]),
            ),
          );
          expect(await getsAs(web, inner), isTrue);
          expect(await getsAs(web, said), isFalse);
        });

        test('is nothing an admission to another trajectory, or to none, '
            'names', () async {
          final toNone = ok(await sendAs(station, admission(said)));
          final elsewhere = ok(
            await sendAs(
              station,
              admission(said, to: 'e' * 64, previous: toNone),
            ),
          );
          for (final read in [toNone, elsewhere, said]) {
            expect(
              await sendAs(
                flightDirector,
                allow(proposal, 'web', reads: [read]),
              ),
              'refused reads-not-on-trajectory $read',
            );
          }
        });

        test("is never an entry on another trajectory's chain, a decision's "
            "or the service's", () async {
          final theirs = await proposalOn('e' * 64);
          final toFiles = ok(
            await sendAs(flightDirector, allow(request, 'files')),
          );
          final started = ObjectId.of(bytesOf(object(1))).hex;
          var previous = '-';
          for (final read in [theirs, toFiles, started]) {
            previous = ok(
              await sendAs(
                station,
                admission(read, to: trajectory, previous: previous),
              ),
            );
            expect(
              await sendAs(
                flightDirector,
                allow(proposal, 'web', reads: [read]),
              ),
              'refused reads-not-on-trajectory $read',
            );
          }
        });

        test('is read on the trajectory whose Allow lists it, not on another '
            'it is admitted to', () async {
          final first = ok(
            await sendAs(station, admission(said, to: trajectory)),
          );
          final other = 'e' * 64;
          ok(
            await sendAs(station, admission(said, to: other, previous: first)),
          );
          final on = await proposalOn(other);
          ok(
            await sendAs(flightDirector, allow(proposal, 'web', reads: [said])),
          );
          expect(await getsAs(web, said), isTrue);
          ok(
            await sendAs(
              flightDirector,
              'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
            ),
          );
          // The other trajectory is open, but no Allow on it lists the entry.
          expect(await getsAs(web, said), isFalse);
          ok(await sendAs(flightDirector, allow(on, 'web', reads: [said])));
          expect(await getsAs(web, said), isTrue);
        });

        test('needs its kind on the driver-reads: line', () async {
          await startWith(table + admitting);
          final admitted = ok(
            await sendAs(station, admission(said, to: trajectory)),
          );
          ok(
            await sendAs(
              flightDirector,
              allow(proposal, 'web', reads: [admitted, said]),
            ),
          );
          expect(await getsAs(web, admitted), isFalse);
          expect(await getsAs(web, said), isFalse);
        });

        test('waits on a lost admission, which may name it', () async {
          final admitting = admission(said, to: trajectory);
          final admitted = ok(await sendAs(station, admitting));
          final later = ok(
            await sendAs(loop, 'proposed\n$request\ncall a model again'),
          );
          lose(admitted);
          await startWith(withAdmissions);
          expect(
            await sendAs(flightDirector, allow(later, 'web', reads: [said])),
            'refused hole $admitted',
          );
          ok(await sendAs(station, admitting));
          ok(await sendAs(flightDirector, allow(later, 'web', reads: [said])));
          expect(await getsAs(web, said), isTrue);
        });

        test('is refused when the admission says it badly', () async {
          for (final body in [
            'not json',
            '{}',
            '{"event":"x"}',
            '{"event":"$said","trajectory":"x"}',
            '{"event":"$said","startsTrajectory":false}',
            '{"event":"$said","startsTrajectory":true,'
                '"trajectory":"$trajectory"}',
          ]) {
            expect(
              await sendAs(station, 'event-admitted-to-mission\n-\n$body'),
              'refused event-admitted-to-mission-body',
              reason: body,
            );
          }
        });
      });

      test('a restart reads the grants back', () async {
        final toWeb = ok(
          await sendAs(
            flightDirector,
            allow(proposal, 'web', reads: [request]),
          ),
        );
        await restart();
        expect(await getsAs(web, toWeb), isTrue);
        expect(await getsAs(web, request), isTrue);
        expect(await getsAs(files, toWeb), isFalse);
      });
    });

    group('takes', () {
      /// A take by [as] with [nonce] (one hex digit, repeated), after
      /// [decision].
      String take(String decision, int as, {String nonce = '1'}) =>
          'take\n$decision\nuser $as\nnonce ${nonce * 32}\n';
      String outcome(String after, String what) =>
          'outcome-of-proposed-action\n$after\n$what';
      String expectVersion(
        String sha, {
        String after = '-',
        String driver = 'web',
      }) =>
          'driver-version-expected\n$after\n'
          'driver $driver\nversion $sha-${'c' * 12}\n';

      /// The trajectory chain's tip, which the next proposal extends.
      late String tip;

      /// The `driver-version-expected` set up writes, expecting a.
      late String expectedA;

      /// An `Allow` to web on a fresh proposal of the trajectory's.
      Future<String> allowed() async {
        final p = ok(await sendAs(loop, 'proposed\n$tip\nanother'));
        tip = p;
        return ok(
          await sendAs(flightDirector, allow(p, 'web', reads: [request])),
        );
      }

      setUp(() async {
        tip = request;
        expectedA = ok(await sendAs(flightDirector, expectVersion('a' * 40)));
      });

      test('a take from the unit at the expected version hands the chain to '
          'its user', () async {
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        expect(
          await sendAs(flightDirector, outcome(t, 'nothing ran')),
          'refused not-owner',
        );
        expect(await sendAs(files, outcome(t, 'ran it')), 'refused not-owner');
        ok(await sendAs(web, outcome(t, 'ran it')));
        // The same bytes again: its own earlier take landed.
        expect(await sendAs(web, take(d, web)), 'refused duplicate $t');
      });

      group('attaches-as:', () {
        const station = 5008;
        const pieces = ['model-text-piece', 'model-text-retracted'];
        const ask = 'ask-whether-to-go-on';
        const readable = '${table}reads: $flightDirector *\n';
        final given =
            '$readable'
            '$web ${pieces.join(' ')}\n$files ${pieces.join(' ')}\n'
            '$station $ask\n'
            'attaches-as: ${pieces.first} $web $files\n'
            'attaches-as: ${pieces.last} $web $files\n'
            'attaches-as: $ask $station\n';
        String piece(String on, {String kind = 'model-text-piece'}) =>
            '$kind\n-\n$on\n{"text":"hi"}';
        String close() =>
            'trajectory-closed\n-\n{"trajectory":"$trajectory","outcome":"x"}';

        /// The trajectory the read socket says [entry] belongs to.
        Future<String> trajectoryOf(String entry) async =>
            switch (await readAs(flightDirector, 'get $entry')) {
              final Frame frame => frame.trajectory,
              final other => fail('$other'),
            };

        /// An `Allow` to files on a fresh proposal, taken by it.
        Future<String> takenByFiles() async {
          tip = ok(await sendAs(loop, 'proposed\n$tip\nfor files'));
          final d = ok(await sendAs(flightDirector, allow(tip, 'files')));
          pid = 200;
          ok(await sendAs(files, take(d, files)));
          pid = 100;
          return d;
        }

        setUp(() async {
          await startWith(given);
          ok(
            await sendAs(
              flightDirector,
              expectVersion('a' * 40, driver: 'files'),
            ),
          );
        });

        test('each driver attaches both kinds under the call it took, '
            'and under no other', () async {
          final webs = await allowed();
          expect(await sendAs(web, piece(webs)), 'refused not-owner');
          final t = ok(await sendAs(web, take(webs, web)));
          final filess = await takenByFiles();
          for (final kind in pieces) {
            final p = ok(await sendAs(web, piece(webs, kind: kind)));
            expect(await trajectoryOf(p), trajectory);
            // The flight director can rule on it: an Allow needs an entry a
            // trajectory owns.
            ok(await sendAs(flightDirector, allow(p, 'web')));
            expect(
              await sendAs(web, piece(filess, kind: kind)),
              'refused not-owner',
            );
            pid = 200;
            ok(await sendAs(files, piece(filess, kind: kind)));
            expect(
              await sendAs(files, '${piece(webs, kind: kind)} files'),
              'refused not-owner',
            );
            pid = 100;
          }
          // Pieces end nothing: the take still takes its outcome.
          ok(await sendAs(web, outcome(t, 'ran it')));
        });

        test('nothing attaches once something follows the take', () async {
          final d = await allowed();
          final t = ok(await sendAs(web, take(d, web)));
          ok(await sendAs(web, piece(d)));
          ok(await sendAs(web, outcome(t, 'ran it')));
          expect(await sendAs(web, piece(d)), startsWith('refused dup'));
          expect(
            await sendAs(web, piece(d, kind: pieces.last)),
            'refused not-owner',
          );
        });

        test('a driver attaches nowhere but under its take', () async {
          final denied = ok(
            await sendAs(
              flightDirector,
              'flight-director-decision-on-action\n-\n$request\n\ndenied',
            ),
          );
          for (final on in [proposal, request, denied]) {
            expect(await sendAs(web, piece(on)), 'refused not-owner');
          }
          expect(await sendAs(web, piece(expectedA)), 'refused parent-unowned');
          expect(
            await sendAs(web, piece('ab' * 32)),
            'refused unknown ${'ab' * 32}',
          );
          expect(
            await sendAs(web, 'model-text-piece\n-\nhi'),
            'refused no-parent',
          );
        });

        test('only as a root, so none ends the take', () async {
          final d = await allowed();
          final t = ok(await sendAs(web, take(d, web)));
          final p = ok(await sendAs(web, piece(d)));
          for (final previous in [t, p]) {
            expect(
              await sendAs(web, 'model-text-piece\n$previous\n$d\nx'),
              'refused kind-may-not-follow',
            );
          }
          ok(await sendAs(web, outcome(t, 'ran it')));
        });

        test('only from the driver\'s live process, in its unit', () async {
          final d = await allowed();
          ok(await sendAs(web, take(d, web)));
          pid = 101;
          expect(
            await sendAs(web, piece(d)),
            'refused taking-driver-process-alive',
          );
          unitOf[web] = 'agent.service';
          expect(await sendAs(web, piece(d)), 'refused not-in-the-driver-unit');
          // A rerun, once the first process has ended.
          unitOf[web] = 'web-driver.service';
          ended.add(100);
          ok(await sendAs(web, piece(d)));
        });

        test('not once the table gives its user another driver', () async {
          final d = await allowed();
          ok(await sendAs(web, take(d, web)));
          await startWith(
            given.replaceFirst(
              'driver: web $web=web-driver.service',
              'driver: web 5009=other-web.service\n'
                  'driver: moved $web=web-driver.service',
            ),
          );
          expect(
            await sendAs(web, piece(d)),
            'refused not-a-user-of-the-driver',
          );
        });

        test('nothing attaches once the trajectory closes, and the take '
            'still ends', () async {
          final d = await allowed();
          final t = ok(await sendAs(web, take(d, web)));
          ok(await sendAs(flightDirector, close()));
          expect(
            await sendAs(web, piece(d)),
            'refused trajectory-closed $trajectory',
          );
          ok(await sendAs(web, outcome(t, 'ran it')));
        });

        test('a restart keeps the taker and what attached', () async {
          final d = await allowed();
          ok(await sendAs(web, take(d, web)));
          final p = ok(await sendAs(web, piece(d)));
          // A table without the lines: the piece stays the trajectory's.
          await startWith(readable);
          expect(await trajectoryOf(p), trajectory);
          await startWith(given);
          expect(await sendAs(files, piece(d)), 'refused duplicate $p');
          ok(await sendAs(web, piece(d, kind: pieces.last)));
          expect(await sendAs(files, '${piece(d)} there'), 'refused not-owner');
        });

        test(
          'a hole after the take holds it: the outcome may be lost',
          () async {
            final d = await allowed();
            final t = ok(await sendAs(web, take(d, web)));
            final o = ok(await sendAs(web, outcome(t, 'ran it')));
            // The trajectory goes on, so only the take's own chain is in doubt.
            tip = ok(await sendAs(loop, 'proposed\n$tip\nmore'));
            await service.close();
            File('${dir.path}/objects/${o.substring(0, 2)}/${o.substring(2)}')
                .deleteSync();
            await startWith(given);
            expect(await sendAs(web, piece(d)), 'refused hole $o');
          },
        );

        test(
          'a hole that may be the take holds its driver, and heals',
          () async {
            final d = await allowed();
            final t = ok(await sendAs(web, take(d, web)));
            await service.close();
            final lost = File(
              '${dir.path}/objects/${t.substring(0, 2)}/${t.substring(2)}',
            );
            lost.deleteSync();
            await startWith(given);
            expect(await sendAs(web, piece(d)), 'refused hole $t');
            expect(await sendAs(files, piece(d)), 'refused not-owner');
            expect(await sendAs(web, take(d, web)), 'ok $t');
            ok(await sendAs(web, piece(d)));
          },
        );

        test('still goes through the attach rules when this run\'s started '
            'is lost', () async {
          final started = [
            for (var n = 1; n <= count(); n++)
              if (object(n).startsWith('started\n')) object(n),
          ].last;
          final id = ObjectId.of(bytesOf(started)).hex;
          File('${dir.path}/objects/${id.substring(0, 2)}/${id.substring(2)}')
              .deleteSync();
          // A write that fails makes the service read the logbook back, where
          // the last `started` it can read has no attaches-as: line.
          setObjectsWritable(false);
          expect(
            await sendAs(loop, 'proposed\n$tip\nfails'),
            isNot(startsWith('ok ')),
          );
          setObjectsWritable(true);
          expect(await sendAs(web, piece(expectedA)), 'refused parent-unowned');
        });

        test('the docking station attaches to a deny, once', () async {
          final denied = ok(
            await sendAs(
              flightDirector,
              'flight-director-decision-on-action\n-\n$request\n\nhops spent',
            ),
          );
          final a = ok(await sendAs(station, '$ask\n-\n$denied\n'));
          expect(await trajectoryOf(a), trajectory);
          expect(
            await sendAs(station, '$ask\n-\n$denied\n'),
            'refused duplicate $a',
          );
          final d = await allowed();
          expect(await sendAs(station, '$ask\n-\n$d\n'), 'refused not-owner');
          ok(await sendAs(web, take(d, web)));
          expect(await sendAs(station, '$ask\n-\n$d\n'), 'refused not-owner');
          expect(
            await sendAs(loop, '$ask\n-\n$denied\n'),
            startsWith('refused'),
          );
          ok(await sendAs(flightDirector, close()));
          expect(
            await sendAs(station, '$ask\n-\n$denied\nlate'),
            'refused trajectory-closed $trajectory',
          );
        });
      });

      test('a take follows an Allow and nothing else', () async {
        final d = await allowed();
        expect(
          await sendAs(web, 'take\n-\nuser $web\nnonce ${'1' * 32}\n'),
          'refused kind-may-not-be-root',
        );
        expect(
          await sendAs(web, take(proposal, web)),
          'refused kind-may-not-follow',
        );
        final t = ok(await sendAs(web, take(d, web)));
        expect(
          await sendAs(web, take(t, web, nonce: '2')),
          'refused kind-may-not-follow',
        );
        final denied = ok(
          await sendAs(
            flightDirector,
            'flight-director-decision-on-action\n-\n$request\n\ndenied',
          ),
        );
        expect(
          await sendAs(web, take(denied, web)),
          'refused not-a-user-of-the-driver',
        );
      });

      test('a take comes from a user of the Allow\'s driver', () async {
        final d = await allowed();
        expect(
          await sendAs(files, take(d, files)),
          'refused not-a-user-of-the-driver',
        );
        expect(
          await sendAs(other, take(d, other)),
          'refused not-a-user-of-the-driver',
        );
      });

      test('a take that lost the race hears not-tip, before anything else '
          'about it', () async {
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        pid = 101;
        expect(
          await sendAs(web, 'take\n$d\nnot a take body'),
          'refused not-tip $t',
        );
      });

      test('a take names its sender in a whole take body', () async {
        final d = await allowed();
        for (final bad in [
          'take\n$d\n',
          'take\n$d\nuser $web\n',
          'take\n$d\nuser $web\nnonce ${'1' * 32}\nmore\n',
          'take\n$d\nuser $web\nnonce ${'G' * 32}\n',
        ]) {
          expect(await sendAs(web, bad), 'refused take-body', reason: bad);
        }
        expect(
          await sendAs(web, take(d, files)),
          'refused take-user-not-sender',
        );
      });

      test('a take is accepted until valid-until, by the logbook\'s clock, '
          'and never after', () async {
        final d = await allowed();
        now = DateTime.fromMillisecondsSinceEpoch(validUntil);
        ok(await sendAs(web, take(d, web)));
        final late = await allowed();
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        expect(await sendAs(web, take(late, web)), 'refused expired');
      });

      test('a lost driver-version-expected after the latest readable one '
          'refuses takes until it heals', () async {
        final expectB = expectVersion('b' * 40, after: expectedA);
        final b = ok(await sendAs(flightDirector, expectB));
        final d = await allowed();
        File('${dir.path}/objects/${b.substring(0, 2)}/${b.substring(2)}')
            .deleteSync();
        await restart();
        // The older readable entry expects a, which web runs.
        expect(await sendAs(web, take(d, web)), 'refused hole $b');
        ok(await sendAs(flightDirector, expectB));
        expect(await sendAs(web, take(d, web)), 'refused wrong-version');
      });

      test('expired comes before a hole, which only a lost decision '
          'answers', () async {
        final d = await allowed();
        final lost = ok(await sendAs(loop, 'proposed\n-\nlost later'));
        File('${dir.path}/objects/${lost.substring(0, 2)}/${lost.substring(2)}')
            .deleteSync();
        await restart();
        expect(await sendAs(web, take(d, web)), 'refused hole $lost');
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        expect(await sendAs(web, take(d, web)), 'refused expired');
        File('${dir.path}/objects/${d.substring(0, 2)}/${d.substring(2)}')
            .deleteSync();
        await restart();
        expect(await sendAs(web, take(d, web)), 'refused hole $d');
      });

      test('closing refuses a take, but not the outcome of one', () async {
        final d1 = await allowed();
        final d2 = await allowed();
        final t = ok(await sendAs(web, take(d1, web)));
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
          ),
        );
        expect(
          await sendAs(web, take(d2, web, nonce: '2')),
          'refused trajectory-closed $trajectory',
        );
        ok(await sendAs(web, outcome(t, 'ran it')));
      });

      test('a take comes from inside the unit its user\'s driver: line '
          'names', () async {
        final d = await allowed();
        unitOf[web] = 'web-driver@other.service';
        expect(
          await sendAs(web, take(d, web)),
          'refused not-in-the-driver-unit',
        );
        unitOf[web] = 'web-driver.service';
        readable = false;
        expect(
          await sendAs(web, take(d, web)),
          'refused not-in-the-driver-unit',
        );
        readable = true;
        // A process that has ended since it sent: its take never lands.
        ended.add(pid);
        expect(
          await sendAs(web, take(d, web)),
          'refused not-in-the-driver-unit',
        );
      });

      test('while the process that took is alive, no other process of its '
          'user writes for it', () async {
        final d1 = await allowed();
        final d2 = await allowed();
        final t1 = ok(await sendAs(web, take(d1, web)));
        pid = 101;
        expect(
          await sendAs(web, take(d2, web, nonce: '2')),
          'refused taking-driver-process-alive',
        );
        expect(
          await sendAs(web, outcome(t1, 'stopped partway')),
          'refused taking-driver-process-alive',
        );
        // Its life unreadable is never its end.
        unknown.add(100);
        expect(
          await sendAs(web, take(d2, web, nonce: '2')),
          'refused taking-driver-process-alive',
        );
        unknown.clear();
        ended.add(100);
        // The next life finishes the old take, and takes for itself.
        ok(await sendAs(web, outcome(t1, 'stopped partway')));
        ok(await sendAs(web, take(d2, web, nonce: '2')));
        // A third process, while the second lives.
        pid = 102;
        expect(
          await sendAs(web, take(await allowed(), web, nonce: '3')),
          'refused taking-driver-process-alive',
        );
      });

      test('a driver\'s serving and stopped are never held up by its user\'s '
          'live process', () async {
        // file_driver's bin/stopped writes once and exits, with no retry.
        ok(await sendAs(web, take(await allowed(), web)));
        pid = 101;
        unknown.add(100);
        for (final kind in [
          'driver-process-stopped',
          'driver-process-serving',
        ]) {
          ok(await sendAs(web, '$kind\n-\ndriver web\nrun 1'));
        }
        unknown.clear();
        ok(await sendAs(web, 'driver-process-stopped\n-\ndriver web\nrun 2'));
      });

      test('after a restart, a user\'s first write sets its live '
          'process', () async {
        final d1 = await allowed();
        final d2 = await allowed();
        final t1 = ok(await sendAs(web, take(d1, web)));
        await restart();
        expect(
          await sendAs(flightDirector, outcome(t1, 'nothing ran')),
          'refused not-owner',
        );
        pid = 200;
        ok(await sendAs(web, outcome(t1, 'stopped partway')));
        pid = 201;
        expect(
          await sendAs(web, take(d2, web, nonce: '2')),
          'refused taking-driver-process-alive',
        );
      });

      test('a second root for a driver lands, and the later holds', () async {
        // web's first is expectedA, as two deploys racing to write it leave.
        ok(await sendAs(flightDirector, expectVersion('b' * 40)));
        final d = await allowed();
        expect(await sendAs(web, take(d, web)), 'refused wrong-version');
        // Read back on start: the later root still holds.
        await restart();
        expect(await sendAs(web, take(d, web)), 'refused wrong-version');
        running = 'b' * 40;
        ok(await sendAs(web, take(d, web)));
      });

      test('a take runs the latest version expected for its driver', () async {
        final d = await allowed();
        ok(
          await sendAs(
            flightDirector,
            expectVersion('b' * 40, after: expectedA),
          ),
        );
        expect(await sendAs(web, take(d, web)), 'refused wrong-version');
        running = 'b' * 40;
        ok(await sendAs(web, take(d, web)));
        // No expectation for a driver: nothing it runs is expected.
        final toFiles = ok(
          await sendAs(
            flightDirector,
            allow(
              tip = ok(await sendAs(loop, 'proposed\n$tip\nfor files')),
              'files',
            ),
          ),
        );
        expect(
          await sendAs(files, take(toFiles, files)),
          'refused wrong-version',
        );
        await restart();
        final again = await allowed();
        ok(await sendAs(web, take(again, web, nonce: '2')));
      });

      test('a driver-version-expected is two whole lines', () async {
        for (final bad in [
          'driver web\n',
          'driver web\nversion ${'a' * 40}\n',
          'driver web\nversion ${'a' * 40}-${'c' * 12}\nmore\n',
        ]) {
          expect(
            await sendAs(flightDirector, 'driver-version-expected\n-\n$bad'),
            'refused driver-version-expected-body',
            reason: bad,
          );
        }
      });

      test('a driver-version-expected after another rolls back to a version '
          'expected before', () async {
        final d = await allowed();
        final b = ok(
          await sendAs(
            flightDirector,
            expectVersion('b' * 40, after: expectedA),
          ),
        );
        expect(await sendAs(web, take(d, web)), 'refused wrong-version');
        // As a root again, a's bytes are the first entry's.
        expect(
          await sendAs(flightDirector, expectVersion('a' * 40)),
          'refused duplicate $expectedA',
        );
        expect(
          await sendAs(
            flightDirector,
            expectVersion('a' * 40, after: expectedA),
          ),
          'refused not-tip $b',
        );
        ok(await sendAs(flightDirector, expectVersion('a' * 40, after: b)));
        ok(await sendAs(web, take(d, web)));
        // Read back on start: the rollback is still the latest.
        await restart();
        final again = await allowed();
        ok(await sendAs(web, take(again, web, nonce: '2')));
      });

      test('a driver-version-expected follows only another of its '
          "driver's", () async {
        // Another driver's versions are their own chain, so a deploy that
        // writes after its driver's newest is never left behind a tip.
        expect(
          await sendAs(
            flightDirector,
            expectVersion('b' * 40, after: expectedA, driver: 'files'),
          ),
          'refused kind-may-not-follow',
        );
        final filesA = ok(
          await sendAs(
            flightDirector,
            expectVersion('a' * 40, driver: 'files'),
          ),
        );
        ok(
          await sendAs(
            flightDirector,
            expectVersion('b' * 40, after: filesA, driver: 'files'),
          ),
        );
        final webB = ok(
          await sendAs(
            flightDirector,
            expectVersion('b' * 40, after: expectedA),
          ),
        );
        // Read back on start: which driver each version names.
        await restart();
        expect(
          await sendAs(
            flightDirector,
            expectVersion('c' * 40, after: webB, driver: 'files'),
          ),
          'refused kind-may-not-follow',
        );
        ok(await sendAs(flightDirector, expectVersion('c' * 40, after: webB)));
        final d = await allowed();
        // A chain no trajectory owns, as the versions' is.
        final serving = ok(
          await sendAs(web, 'driver-process-serving\n-\ndriver web\nrun 1'),
        );
        for (final previous in [serving, request, d, proposal]) {
          expect(
            await sendAs(
              flightDirector,
              expectVersion('b' * 40, after: previous),
            ),
            'refused kind-may-not-follow',
            reason: previous,
          );
        }
      });

      test('a driver-version-expected is never on a chain its sender '
          'owns', () async {
        await startWith(
          table.replaceFirst(
            '$web driver-process-serving',
            '$web driver-version-expected driver-process-serving',
          ),
        );
        final t = ok(await sendAs(web, take(await allowed(), web)));
        expect(
          await sendAs(
            web,
            'driver-version-expected\n$t\n'
            'driver web\nversion ${'b' * 40}-${'c' * 12}\n',
          ),
          'refused kind-may-not-follow',
        );
      });

      test('the flight director ends an untaken Allow only once no take can '
          'land', () async {
        final d = await allowed();
        expect(
          await sendAs(flightDirector, outcome(d, 'nothing ran: expired')),
          'refused not-yet',
        );
        now = DateTime.fromMillisecondsSinceEpoch(validUntil);
        expect(
          await sendAs(flightDirector, outcome(d, 'nothing ran: expired')),
          'refused not-yet',
        );
        now = DateTime.fromMillisecondsSinceEpoch(validUntil + 1);
        ok(await sendAs(flightDirector, outcome(d, 'nothing ran: expired')));
        now = DateTime.fromMillisecondsSinceEpoch(validUntil - 1000);
        final closing = await allowed();
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
          ),
        );
        ok(
          await sendAs(flightDirector, outcome(closing, 'nothing ran: closed')),
        );
        // A deny's ending waits on nothing.
        final denied = ok(
          await sendAs(
            flightDirector,
            'flight-director-decision-on-action\n-\n$request\n\ndenied',
          ),
        );
        ok(
          await sendAs(flightDirector, outcome(denied, 'nothing ran: denied')),
        );
      });

      test('once its user leaves the driver, the flight director ends a take and the '
          'user cannot', () async {
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        await startWith(
          table
              .replaceFirst('driver: web $web=web-driver.service\n', '')
              .replaceFirst('driver-reads: web model-request\n', ''),
        );
        expect(
          await sendAs(web, outcome(t, 'ran it')),
          'refused not-a-user-of-the-driver',
        );
        ok(await sendAs(flightDirector, outcome(t, 'stopped partway')));
      });

      test(
        'a driver user reads its chains only from inside its unit',
        () async {
          final d = await allowed();
          expect(await getsAs(web, d), isTrue);
          expect(await getsAs(web, request), isTrue);
          unitOf[web] = 'web-driver@other.service';
          expect(await getsAs(web, d), isFalse);
          expect(await getsAs(web, request), isFalse);
          unitOf[web] = 'web-driver.service';
          readable = false;
          expect(await getsAs(web, d), isFalse);
        },
      );

      // A deploy's probe leans on this: a driver user with no Allow ever
      // subscribes from inside its unit only if the kernel reads that unit.
      test('a driver user subscribes to decision chains only from inside its '
          'unit, Allow or none', () async {
        const kinds = 'flight-director-decision-on-action';
        expect(
          await subscribeAs(files, 'subscribe $kinds from start'),
          <String>[],
        );
        unitOf[files] = 'file-driver@suit-4.service';
        expect(
          await subscribeAs(files, 'subscribe $kinds from start'),
          'refused not-granted $kinds',
        );
        unitOf[files] = 'file-driver@suit-3.service';
        readable = false;
        expect(
          await subscribeAs(files, 'subscribe $kinds from start'),
          'refused not-granted $kinds',
        );
        readable = true;
        ended.add(pid);
        expect(
          await subscribeAs(files, 'subscribe $kinds from start'),
          'refused not-granted $kinds',
        );
      });

      test('an open take keeps driver-reads: past close, until its '
          'outcome', () async {
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
          ),
        );
        expect(await getsAs(web, request), isTrue);
        await restart();
        expect(await getsAs(web, request), isTrue);
        pid = 300;
        ok(await sendAs(web, outcome(t, 'ran it')));
        expect(await getsAs(web, request), isFalse);
        await restart();
        expect(await getsAs(web, request), isFalse);
      });

      test('a lost entry after a take may be what ended it, so driver-reads: '
          'gives nothing until it heals', () async {
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        ok(
          await sendAs(
            flightDirector,
            'trajectory-closed\n-\n{"trajectory":"$trajectory"}',
          ),
        );
        final ranIt = outcome(t, 'ran it');
        final o = ok(await sendAs(web, ranIt));
        File('${dir.path}/objects/${o.substring(0, 2)}/${o.substring(2)}')
            .deleteSync();
        await restart();
        expect(await getsAs(web, request), isFalse);
        ok(await sendAs(web, ranIt));
        expect(await getsAs(web, request), isFalse);
      });

      test('a lost entry after the trajectory starts may be its close, so '
          'driver-reads: gives nothing until it heals', () async {
        await allowed();
        expect(await getsAs(web, request), isTrue);
        final closing = 'trajectory-closed\n-\n{"trajectory":"$trajectory"}';
        final c = ok(await sendAs(flightDirector, closing));
        File('${dir.path}/objects/${c.substring(0, 2)}/${c.substring(2)}')
            .deleteSync();
        await restart();
        expect(await getsAs(web, request), isFalse);
        ok(await sendAs(flightDirector, closing));
        expect(await getsAs(web, request), isFalse);
      });

      test('a user of another driver hears not-a-user-of-the-driver, not '
          'the tip, once a take has moved it', () async {
        final d = await allowed();
        ok(await sendAs(web, take(d, web)));
        expect(
          await sendAs(files, take(d, files)),
          'refused not-a-user-of-the-driver',
        );
      });

      test('an entry of any kind after a take ends it, one that closes '
          'included', () async {
        final closing = table.replaceFirst(
          '$web driver-process-serving',
          '$web trajectory-closed driver-process-serving',
        );
        await startWith(closing);
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        ok(
          await sendAs(
            web,
            'trajectory-closed\n$t\n{"trajectory":"$trajectory"}',
          ),
        );
        expect(await getsAs(web, request), isFalse);
        await startWith(closing);
        expect(await getsAs(web, request), isFalse);
      });

      test('every entry on a decision\'s chain, after its take and outcome '
          'too, is its proposal\'s trajectory\'s, on subscribe and get', () async {
        // A driver subscribes to its chains' decisions, takes and outcomes
        // alone, so a reader of every kind subscribes here.
        await startWith(
          '${table.replaceFirst('$web driver-process-serving', '$web model-text driver-process-serving')}'
          'reads: $flightDirector *\n',
        );
        final d = await allowed();
        final t = ok(await sendAs(web, take(d, web)));
        final o = ok(await sendAs(web, outcome(t, 'ran it')));
        // An outcome need not be the chain's last entry: its driver may go
        // on reporting what it began.
        final later = ok(await sendAs(web, 'model-text\n$o\nmore'));
        final chain = [d, t, o, later];

        user = flightDirector;
        final reader = await Reader.open(
          readSocket,
          'subscribe flight-director-decision-on-action,take,'
          'outcome-of-proposed-action,model-text from start',
        );
        final subscribed = <String, String>{};
        for (var item = await reader.next(); item is Frame;) {
          subscribed[item.hash] = item.trajectory;
          item = await reader.next();
        }
        await reader.close();
        expect(subscribed, {for (final e in chain) e: trajectory});
        for (final e in chain) {
          final got = await readAs(web, 'get $e');
          expect((got! as Frame).trajectory, trajectory, reason: e);
        }
      });
    });

    test('the table refuses a driver: or driver-reads: line it cannot '
        'enforce', () {
      for (final bad in [
        'driver: web\n',
        'driver: w|b 5003=a.service\n',
        'driver: web 5003\n',
        'driver: web 5003=a.service=b.service\n',
        'driver: web 5003=a.socket\n',
        'driver: web 5003=A.service\n',
        'driver: web 5003=a b.service\n',
        r'driver: web 5003=a\x2db.service'
            '\n',
        'driver: web 5003=file-driver@.service\n',
        'driver: web 5003=@worker.service\n',
        'driver: web 5003=a@b@c.service\n',
        'driver: web 5003=.service\n',
        // A unit runs one user.
        'driver: web 5003=a.service 5004=a.service\n',
        'driver: web 5003=a.service\ndriver: files 5004=a.service\n',
        'driver: web 65534=a.service\n',
        // A user serves one driver, in one unit.
        'driver: web 5003=a.service\ndriver: files 5003=b.service\n',
        'driver: web 5003=a.service 5003=b.service\n',
        'driver: web 5003=a.service\ndriver-reads: files model-request\n',
        'driver: web 5003=a.service\ndriver-reads: web\n',
        'driver: web 5003=a.service\ndriver-reads: web *\n',
        for (final kind in [
          'take',
          'flight-director-decision-on-action',
          'outcome-of-proposed-action',
          'users-assigned-uids',
          'started',
          'mission-ended',
          'trajectory-closed',
        ])
          'driver: web 5003=a.service\ndriver-reads: web $kind\n',
      ]) {
        expect(
          () => SenderTable.parse(
            bytesOf(bad),
            uidOf: (name) => UserId.parse(int.parse(name)),
          ),
          throwsFormatException,
          reason: bad,
        );
      }
      final parsed = SenderTable.parse(
        bytesOf(
          'driver-reads: web model-request\n'
          'driver: web 5003=a.service\n'
          'driver: web 5005=file-driver@suit-3.service\n',
        ),
        uidOf: (name) => UserId.parse(int.parse(name)),
      );
      expect(
        parsed.driverOf(UserId.parse(5005)!)?.unit.value,
        'file-driver@suit-3.service',
      );
      expect(parsed.driverOf(UserId.parse(5003)!)?.driver.name, 'web');
      expect(parsed.driverOf(UserId.parse(5004)!), isNull);
    });

    group('suit drivers', () {
      /// The suit the files driver works in: the set-up trajectory's. The
      /// driver's own user, files, is not the suit.
      const suit = 5004;
      const suitTable =
          '${table}suit-driver: files=$suit\n'
          'driver-reads: files model-request\n';
      String take(String decision, int as, {String nonce = '1'}) =>
          'take\n$decision\nuser $as\nnonce ${nonce * 32}\n';
      String outcome(String after, String what) =>
          'outcome-of-proposed-action\n$after\n$what';
      String closed(String id) => 'trajectory-closed\n-\n{"trajectory":"$id"}';
      String assigned(String id, int suit, {String? inMission}) =>
          'users-assigned-to-trajectory\n-\n'
          '{"trajectory":"$id","mission":"${inMission ?? mission}",'
          '"loopUser":"$loop","suit":"$suit"}';

      setUp(() async {
        await startWith(suitTable);
        ok(
          await sendAs(
            flightDirector,
            'driver-version-expected\n-\ndriver files\n'
            'version ${'a' * 40}-${'c' * 12}\n',
          ),
        );
      });

      test("an Allow to a suit driver is taken only when its trajectory's "
          "suit is the driver's", () async {
        final mine = ok(await sendAs(flightDirector, allow(proposal, 'files')));
        ok(await sendAs(files, take(mine, files)));
        ok(await sendAs(flightDirector, closed(trajectory)));
        final elsewhere = 'a2' * 32;
        final assignedElsewhere = ok(
          await sendAs(loop, assigned(elsewhere, 5008)),
        );
        final p = ok(
          await sendAs(loop, 'proposed\n$assignedElsewhere\nanother suit'),
        );
        final d = ok(await sendAs(flightDirector, allow(p, 'files')));
        expect(
          await sendAs(files, take(d, files, nonce: '2')),
          'refused not-owner',
        );
        // Without the line, the driver takes it.
        await restart();
        ok(await sendAs(files, take(d, files, nonce: '2')));
      });

      group('a file driver re-running a take', () {
        late String a, assignedA, t, onA, untaken;

        /// Trajectory a, assigned the suit, with a take of a files Allow
        /// that lists a model-request on a, and a closes.
        setUp(() async {
          ok(await sendAs(flightDirector, closed(trajectory)));
          a = 'a2' * 32;
          assignedA = ok(await sendAs(loop, assigned(a, suit)));
          final p = ok(await sendAs(loop, 'proposed\n$assignedA\nread'));
          onA = ok(await sendAs(loop, 'model-request\n$p\nread these'));
          final d = ok(
            await sendAs(flightDirector, allow(p, 'files', reads: [onA])),
          );
          t = ok(await sendAs(files, take(d, files)));
          final q = ok(await sendAs(loop, 'proposed\n$onA\nlater'));
          untaken = ok(await sendAs(flightDirector, allow(q, 'files')));
          ok(await sendAs(flightDirector, closed(a)));
          // The process that took has ended; a new one writes for it.
          ended.add(pid);
          pid = 101;
        });

        test('reports on a closed trajectory while its suit is no later '
            "trajectory's", () async {
          // The open take keeps a's reads its driver's, and the take its.
          expect(await getsAs(files, onA), isTrue);
          expect(
            await sendAs(flightDirector, outcome(t, 'nothing ran')),
            'refused not-owner',
          );
          final o = ok(await sendAs(files, outcome(t, 'stopped partway')));
          ok(await sendAs(files, outcome(o, 'and more')));
        });

        test('writes nothing more for it once its suit is a later '
            "trajectory's", () async {
          expect(await getsAs(files, onA), isTrue);
          ok(await sendAs(loop, assigned('a3' * 32, suit)));
          expect(
            await sendAs(files, outcome(t, 'read the new files')),
            'refused trajectory-closed $a',
          );
          // Its suit is the later trajectory's now, so a's Allows are not its
          // driver's to take.
          expect(
            await sendAs(files, take(untaken, files, nonce: '2')),
            'refused not-owner',
          );
          // Nor does the take hold the earlier trajectory's reads open, and
          // nothing else ends it: the flight director speaks for no driver.
          expect(await getsAs(files, onA), isFalse);
          expect(
            await sendAs(flightDirector, outcome(t, 'may have run')),
            'refused not-owner',
          );
          await startWith(suitTable);
          expect(
            await sendAs(files, outcome(t, 'read the new files')),
            'refused trajectory-closed $a',
          );
        });

        test('a lost assignment of its own trajectory holds the take until '
            'it heals', () async {
          File(
            '${dir.path}/objects/${assignedA.substring(0, 2)}/'
            '${assignedA.substring(2)}',
          ).deleteSync();
          await startWith(suitTable);
          expect(
            await sendAs(files, outcome(t, 'ran it')),
            'refused hole $assignedA',
          );
          ok(await sendAs(loop, assigned(a, suit)));
          // Healed: a closed, its suit no later trajectory's, so the
          // driver reports.
          ok(await sendAs(files, outcome(t, 'ran it')));
        });

        test('a lost later assignment holds the take until it heals', () async {
          final later = ok(await sendAs(loop, assigned('a3' * 32, suit)));
          File(
            '${dir.path}/objects/${later.substring(0, 2)}/'
            '${later.substring(2)}',
          ).deleteSync();
          await startWith(suitTable);
          expect(
            await sendAs(files, outcome(t, 'ran it')),
            'refused hole $later',
          );
          ok(await sendAs(loop, assigned('a3' * 32, suit)));
          expect(
            await sendAs(files, outcome(t, 'ran it')),
            'refused trajectory-closed $a',
          );
        });
      });

      test('a take whose mission ended says so once its suit is a later '
          "trajectory's", () async {
        await startWith(
          suitTable.replaceFirst('trajectory-closed', 'mission-ended'),
        );
        final p = ok(await sendAs(loop, 'proposed\n$request\nread'));
        final d = ok(await sendAs(flightDirector, allow(p, 'files')));
        final t = ok(await sendAs(files, take(d, files)));
        ok(
          await sendAs(
            flightDirector,
            'mission-ended\n-\n{"mission":"$mission"}',
          ),
        );
        ok(await sendAs(loop, assigned('a3' * 32, suit, inMission: 'b2' * 32)));
        expect(
          await sendAs(files, outcome(t, 'ran it')),
          'refused mission-ended $mission',
        );
      });

      test('under one-user:, open trajectories share the suit, and each '
          'takes its own Allows', () async {
        await startWith(
          '${table}suit-driver: files=$files\none-user: $files\n'
          '$files proposed\n',
        );
        String both(String id) =>
            'users-assigned-to-trajectory\n-\n'
            '{"trajectory":"$id","mission":"$mission",'
            '"loopUser":"$files","suit":"$files"}';
        final assignedA = ok(await sendAs(loop, both('a2' * 32)));
        final pA = ok(await sendAs(files, 'proposed\n$assignedA\nread'));
        final dA = ok(await sendAs(flightDirector, allow(pA, 'files')));
        final assignedB = ok(await sendAs(loop, both('a3' * 32)));
        final pB = ok(await sendAs(files, 'proposed\n$assignedB\nread'));
        final dB = ok(await sendAs(flightDirector, allow(pB, 'files')));
        final tA = ok(await sendAs(files, take(dA, files)));
        ok(await sendAs(files, take(dB, files, nonce: '2')));
        ok(await sendAs(files, outcome(tA, 'ran it')));
      });

      test('suit-driver: pairs a driver a driver: line names with a suit', () {
        SenderTable parse(String text) => SenderTable.parse(
          bytesOf(text),
          uidOf: (name) => UserId.parse(int.parse(name)),
        );
        final filesDriver = DriverName.parse('files')!;
        final webDriver = DriverName.parse('web')!;
        expect(parse(suitTable).suitOf(filesDriver), UserId.parse(suit));
        expect(parse(table).suitOf(filesDriver), isNull);
        final two = parse(
          '${table}suit-driver: web=5008\nsuit-driver: files=$suit\n',
        );
        expect(two.suitOf(webDriver), UserId.parse(5008));
        expect(two.suitOf(filesDriver), UserId.parse(suit));
        for (final bad in [
          'suit-driver: nobody=$suit',
          'suit-driver: no/driver=$suit',
          'suit-driver: files',
          'suit-driver: files=$suit=$suit',
          'suit-driver: files=65534',
          'suit-driver:',
          'suit-driver: files=$suit files=5008',
        ]) {
          expect(
            () => parse('$table$bad\n'),
            throwsFormatException,
            reason: bad,
          );
        }
      });

      test('with a suit-driver: line, one user alone may send '
          'users-assigned-to-trajectory', () {
        SenderTable parse(String text) => SenderTable.parse(
          bytesOf(text),
          uidOf: (name) => UserId.parse(int.parse(name)),
        );
        expect(
          () => parse('$suitTable$other users-assigned-to-trajectory\n'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'line 11: a second user sends users-assigned-to-trajectory',
            ),
          ),
        );
        // The same user on two lines is still one, and without the line
        // a table is read as before.
        parse('$suitTable$loop users-assigned-to-trajectory\n');
        parse('$table$other users-assigned-to-trajectory\n');
      });
    });
  });
}

/// A process as a test says it is: [pid], ended once [ended] holds it, and
/// unreadable while [unknown] does. Every connection gets its own, sharing
/// those sets, as pidfds of one process would.
final class _FakeProcess implements DriverProcess {
  _FakeProcess(this.pid, this.ended, this.unknown);

  final int pid;
  final Set<int> ended;
  final Set<int> unknown;

  @override
  ProcessLife life() => unknown.contains(pid)
      ? const LifeUnknown()
      : ended.contains(pid)
      ? const Ended()
      : Alive(pid);

  @override
  void close() {}
}
