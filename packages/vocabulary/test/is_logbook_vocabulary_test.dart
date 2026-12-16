import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  group('Kind', () {
    test('parse takes what a sender may write', () {
      expect(Kind.parse('turn')?.name, 'turn');
      expect(Kind.parse('reply-chunk_2.x'), isNotNull);
      expect(Kind.parse('mission-ended'), Kind.missionEnded);
    });

    test('parse refuses the service kinds, -, an empty name and other '
        'characters', () {
      for (final bad in [
        'started',
        'users-assigned-uids',
        'read-accepted',
        'read-refused',
        '-',
        '',
        'tu/rn',
        'tu rn',
        'tü',
      ]) {
        expect(Kind.parse(bad), isNull, reason: bad);
      }
    });

    test('read takes the service kinds as their own statics as well, and '
        'nothing else parse refuses', () {
      expect(Kind.read('started'), same(Kind.started));
      expect(Kind.read('users-assigned-uids'), same(Kind.usersAssignedUids));
      expect(Kind.read('read-accepted'), same(Kind.readAccepted));
      expect(Kind.read('read-refused'), same(Kind.readRefused));
      expect(Kind.read('turn'), Kind.parse('turn'));
      for (final bad in ['-', '', 'tu/rn']) {
        expect(Kind.read(bad), isNull, reason: bad);
      }
    });

    test('is its name', () {
      expect(
        '${Kind.usersAssignedToTrajectory}',
        'users-assigned-to-trajectory',
      );
      expect('${Kind.trajectoryClosed}', 'trajectory-closed');
      expect('${Kind.usersAssignedUids}', 'users-assigned-uids');
      expect('${Kind.readAccepted}', 'read-accepted');
      expect('${Kind.readRefused}', 'read-refused');
    });

    test('knows the kinds only the service writes', () {
      for (final kind in [
        Kind.started,
        Kind.usersAssignedUids,
        Kind.readAccepted,
        Kind.readRefused,
        Kind.read('read-refused')!,
      ]) {
        expect(kind.writtenOnlyByService, isTrue, reason: '$kind');
      }
      for (final kind in [
        Kind.usersAssignedToTrajectory,
        Kind.take,
        Kind.outcomeOfProposedAction,
        Kind.parse('turn')!,
      ]) {
        expect(kind.writtenOnlyByService, isFalse, reason: '$kind');
      }
    });

    test('parse returns a SenderWritableKind, the static for a known name', () {
      final SenderWritableKind? turn = Kind.parse('turn');
      expect(turn, isNotNull);
      expect(Kind.parse('take'), same(Kind.take));
      expect(Kind.read('take'), same(Kind.take));
    });

    test('every static in kind.dart reads back as itself, with its own '
        'writer', () async {
      final kindFile = await Isolate.resolvePackageUri(
        Uri.parse('package:is_logbook_vocabulary/src/kind.dart'),
      );
      final source = File.fromUri(kindFile!).readAsStringSync();
      final statics = RegExp(
        r"static final \w+ = (Kind|SenderWritableKind)\._\(\s*'([^']+)'",
      ).allMatches(source).toList();
      expect(statics, hasLength(13));
      for (final m in statics) {
        final name = m[2]!;
        final kind = Kind.read(name);
        expect(kind, isNotNull, reason: name);
        // A name missing from the lookup would read back as a fresh object.
        expect(Kind.read(name), same(kind), reason: name);
        expect(kind!.writtenOnlyByService, m[1] == 'Kind', reason: name);
      }
    });
  });

  group('LogbookEntry', () {
    final entry = LogbookEntry(
      EntryHash.origin,
      FileSetId.fromDigest(Uint8List(32)..fillRange(0, 32, 1))!,
      ObjectId.of(Uint8List.fromList('hello'.codeUnits)),
    );

    test('encodes as previous, code and object, 32 bytes each', () {
      final bytes = entry.encode();
      expect(bytes.length, LogbookEntry.length);
      expect(bytes.sublist(0, 32), EntryHash.origin.bytes);
      expect(bytes.sublist(32, 64), List.filled(32, 1));
      expect(bytes.sublist(64), entry.object.bytes);
    });

    test('reads back what it encodes', () {
      final read = LogbookEntry.parse(entry.encode())!;
      expect(
        [read.previous, read.code, read.object],
        [entry.previous, entry.code, entry.object],
      );
    });

    test('reads nothing but 96 bytes', () {
      expect(LogbookEntry.parse(Uint8List(95)), isNull);
      expect(LogbookEntry.parse(Uint8List(97)), isNull);
    });
  });

  test("the origin is the sha256 of the format's name", () {
    final r = Process.runSync('bash', [
      '-c',
      "printf 'is_logbook/1' | shasum -a 256",
    ]);
    expect(EntryHash.origin.hex, (r.stdout as String).substring(0, 64));
  });
}
