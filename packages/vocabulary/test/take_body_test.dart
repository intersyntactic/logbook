import 'dart:convert';
import 'dart:typed_data';

import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  group('TakeNonce', () {
    test('is sixteen bytes, read back from its hex', () {
      final n = TakeNonce.generate();
      expect(n.bytes.length, TakeNonce.length);
      expect(TakeNonce.parse(n.hex), n);
    });

    test('refuses hex of the wrong length or case', () {
      for (final bad in ['', 'ab', 'A' * 32, 'g' * 32, '0' * 34]) {
        expect(TakeNonce.parse(bad), isNull, reason: bad);
      }
    });

    test('changing the bytes it hands out leaves it unchanged', () {
      final n = TakeNonce.parse('0' * 32)!;
      n.bytes[0] = 0xff;
      expect(n.bytes, List.filled(TakeNonce.length, 0));
      expect(n.hex, '0' * 32);
    });
  });

  group('TakeBody', () {
    final nonce = TakeNonce.generate();
    final user = UserId.parse(1001)!;

    test('is exactly the user and nonce lines, read back', () {
      final body = TakeBody(user, nonce).encode();
      expect(utf8.decode(body), 'user 1001\nnonce ${nonce.hex}\n');
      final read = TakeBody.parse(body)!;
      expect(read, TakeBody(user, nonce));
      expect(read.hashCode, TakeBody(user, nonce).hashCode);
      expect(read, isNot(TakeBody(user, TakeNonce.generate())));
    });

    test('refuses extra lines, a refused uid and a missing newline', () {
      for (final bad in [
        'user 1001\nnonce ${nonce.hex}\nmore\n',
        'user 65534\nnonce ${nonce.hex}\n',
        'user 4294967296\nnonce ${nonce.hex}\n',
        'user 01001\nnonce ${nonce.hex}\n',
        'user 1001\nnonce ${nonce.hex}',
        'nonce ${nonce.hex}\nuser 1001\n',
        'user 1001\r\nnonce ${nonce.hex}\n',
        'xxxxx1001\nnonce ${nonce.hex}\n',
        'user 1001\nxxxxxx${nonce.hex}\n',
        'user 1001\nnonce ${nonce.hex}é\n',
      ]) {
        expect(TakeBody.parse(bytes(bad)), isNull, reason: bad);
      }
    });
  });
}
