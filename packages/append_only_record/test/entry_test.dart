import 'dart:io';
import 'dart:typed_data';

import 'package:is_append_only_record/is_append_only_record.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:test/test.dart';

void main() {
  group('RecordEntry', () {
    final entry = RecordEntry(
      EntryHash.origin,
      FileSetId.fromDigest(Uint8List(32)..fillRange(0, 32, 1))!,
      ObjectId.of(Uint8List.fromList('hello'.codeUnits)),
    );

    test('encodes as previous, code and object, 32 bytes each', () {
      final bytes = entry.encode();
      expect(bytes.length, RecordEntry.length);
      expect(bytes.sublist(0, 32), EntryHash.origin.bytes);
      expect(bytes.sublist(32, 64), List.filled(32, 1));
      expect(bytes.sublist(64), entry.object.bytes);
    });

    test('reads back what it encodes', () {
      final read = RecordEntry.parse(entry.encode())!;
      expect(
        [read.previous, read.code, read.object],
        [entry.previous, entry.code, entry.object],
      );
    });

    test('reads nothing but 96 bytes', () {
      expect(RecordEntry.parse(Uint8List(95)), isNull);
      expect(RecordEntry.parse(Uint8List(97)), isNull);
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
