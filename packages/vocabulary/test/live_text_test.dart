import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  final call = ObjectId.of(utf8.encode('an allow'));
  Uint8List bytes(String s) => utf8.encode(s);

  group('LiveText', () {
    test('holds any whole text, and reads back the same', () {
      for (final text in ['', 'hello\nthere', 'é😀', '\uFEFFmarked', '\x00']) {
        final live = LiveText.of(text)!;
        expect(live.bytes, utf8.encode(text));
        final read = LiveText.parse(live.bytes)!;
        expect(read.text, text);
        expect(read, live);
      }
    });

    test('is at most 64 KiB of UTF-8, not of characters', () {
      expect(LiveText.of('a' * 65536), isNotNull);
      expect(LiveText.of('a' * 65537), isNull);
      expect(LiveText.of('é' * 32768), isNotNull);
      expect(LiveText.of('é' * 32769), isNull);
      expect(LiveText.parse(Uint8List(65536)), isNotNull);
      expect(LiveText.parse(Uint8List(65537)), isNull);
    });

    test('holds no half of a surrogate pair, and no bytes that are not '
        'UTF-8', () {
      expect(LiveText.of('a\uD83D'), isNull);
      expect(LiveText.of('\uDE00a'), isNull);
      expect(LiveText.parse(Uint8List.fromList([0xc3])), isNull);
      expect(LiveText.parse(Uint8List.fromList([0xed, 0xa0, 0x80])), isNull);
    });

    test('keeps its own bytes', () {
      final given = bytes('hi');
      final live = LiveText.parse(given)!;
      given[0] = 0;
      expect(live.bytes, bytes('hi'));
      expect(() => live.bytes[0] = 0, throwsUnsupportedError);
    });
  });

  group('LiveTextRequest', () {
    test('is its line and the text', () {
      final request = LiveTextRequest(call, LiveText.of('é\nb')!);
      expect(request.encode(), bytes('live ${call.hex} 4\né\nb'));
      final read = LiveTextRequest.parse(request.encode())!;
      expect(read.call, call);
      expect(read.text.text, 'é\nb');
    });

    test('is at most maxBytes long', () {
      final longest = LiveTextRequest(call, LiveText.of('a' * 65536)!);
      expect(longest.encode().length, LiveTextRequest.maxBytes);
    });

    test('is nothing else', () {
      for (final request in [
        '',
        'live',
        'live ${call.hex} 2',
        'live ${call.hex} 2\n',
        'live ${call.hex} 2\na',
        'live ${call.hex} 2\nabc',
        'live ${call.hex} 02\nab',
        'live ${call.hex} -1\nab',
        'live ${call.hex}\nab',
        'live ${call.hex} 2 \nab',
        'live ${call.hex.toUpperCase()} 2\nab',
        'live  2\nab',
        'Live ${call.hex} 2\nab',
      ]) {
        expect(LiveTextRequest.parse(bytes(request)), isNull, reason: request);
      }
      final notText = Uint8List.fromList([
        ...bytes('live ${call.hex} 1\n'),
        0xff,
      ]);
      expect(LiveTextRequest.parse(notText), isNull);
    });

    test('is told from an entry by its first word', () {
      expect(LiveTextRequest.starts(bytes('live ')), isTrue);
      expect(LiveTextRequest.starts(bytes('live\n-\nbody')), isFalse);
      expect(LiveTextRequest.starts(bytes('live-text\n-\n')), isFalse);
      expect(Kind.read('live x'), isNull);
    });
  });

  test('LiveTextAnswer reads back every line it writes, and no other', () {
    for (final answer in [
      const LiveTextPassed(),
      const NobodyListening(),
      const LiveTextRefused(RefusedWithoutDetail(.notOwner)),
      LiveTextRefused(RefusedHole(call)),
    ]) {
      final read = LiveTextAnswer.parse(answer.toLine())!;
      expect(read.runtimeType, answer.runtimeType);
      expect(read.toLine(), answer.toLine());
    }
    for (final line in ['', 'passed ', 'ok ${call.hex}', 'failed x', 'no']) {
      expect(LiveTextAnswer.parse(line), isNull, reason: line);
    }
  });

  group('a live permission', () {
    final driver = DriverName.parse('xflow-driver')!;
    final until = DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true);

    test('has a live-text line after valid-until', () {
      final body = DecisionBody(
        call,
        AllowHead(driver, until, reads: {call}, liveText: true),
        bytes('where'),
      );
      expect(
        utf8.decode(body.encode()),
        '${call.hex}\ndriver xflow-driver\nvalid-until 1000\nlive-text\n'
        'reads ${call.hex}\n\nwhere',
      );
      final head = DecisionBody.parse(body.encode())!.head as AllowHead;
      expect(head.liveText, isTrue);
      expect(head.reads, [call]);
    });

    test('is not what an Allow is without the line', () {
      final body = DecisionBody(
        call,
        AllowHead(driver, until, reads: {}),
        bytes('live-text\n'),
      );
      expect(
        (DecisionBody.parse(body.encode())!.head as AllowHead).liveText,
        isFalse,
      );
    });

    test('has the line in no other place, once', () {
      for (final head in [
        'live-text\n',
        'live-text\ndriver web\nvalid-until 1\n',
        'driver web\nlive-text\nvalid-until 1\n',
        'driver web\nvalid-until 1\nlive-text\nlive-text\n',
        'driver web\nvalid-until 1\nlive-text \n',
        'driver web\nvalid-until 1\nreads ${call.hex}\nlive-text\n',
      ]) {
        expect(
          DecisionBody.parse(bytes('${call.hex}\n$head\n')),
          isNull,
          reason: head,
        );
      }
    });
  });
}
