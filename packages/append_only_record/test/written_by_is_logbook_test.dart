import 'dart:convert';
import 'dart:io';

import 'package:is_append_only_record/is_append_only_record.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:test/test.dart';

import 'test_writer.dart';

/// A logbook is_logbook 0.17.4 wrote, four entries of `first`, `second`,
/// `first` again and a two-line third, under the code hash approved for it.
final _written = Directory('test/fixtures/logbook_0_17_4');
final _head = EntryHash.parse(
  'cce29b88a6615b6ce2197f338ce4a1ffd9a7306e4b9da0bc89301b64deeb9073',
)!;
final _isLogbookCode = FileSetId.parse(
  '883d643699b3e1fc18c08a18de687e6a1b9b342b966ead53af412a5f8aa2a964',
)!;

void main() {
  late Directory dir;
  late AppendOnlyRecord record;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('written_by_is_logbook');
    for (final file in _written.listSync(recursive: true).whereType<File>()) {
      final to = File(
        '${dir.path}/${file.path.substring(_written.path.length + 1)}',
      );
      to.parent.createSync(recursive: true);
      file.copySync(to.path);
    }
    record = openForTest(dir)!;
  });
  tearDown(() {
    record.close();
    dir.deleteSync(recursive: true);
  });

  test('a logbook is_logbook wrote checks intact, with the same head', () {
    final check = record.check() as Intact;
    expect(check.count, 4);
    expect(check.head, _head);
  });

  test('its entries read back as is_logbook laid them out', () {
    final raw = File('${dir.path}/entries').readAsBytesSync();
    var previous = EntryHash.origin;
    final texts = <String>[];
    for (var at = 0; at < raw.length; at += RecordEntry.length) {
      final bytes = raw.sublist(at, at + RecordEntry.length);
      final entry = RecordEntry.parse(bytes)!;
      expect(entry.previous, previous);
      expect(entry.code, _isLogbookCode);
      texts.add(utf8.decode(record.get(entry.object)!));
      previous = EntryHash.of(bytes);
    }
    expect(texts, [
      'first',
      'second',
      'first',
      'a longer third entry\nwith two lines',
    ]);
  });

  test('an entry added to it chains from its head', () {
    record.add(utf8.encode('added after'));
    final check = record.check() as Intact;
    expect(check.count, 5);
    final raw = File('${dir.path}/entries').readAsBytesSync();
    final last = RecordEntry.parse(
      raw.sublist(raw.length - RecordEntry.length),
    )!;
    expect(last.previous, _head);
    expect(last.code, record.codeHash);
  });
}
