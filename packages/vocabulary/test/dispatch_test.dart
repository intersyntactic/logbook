import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  final proposal = ObjectId.of(Uint8List.fromList('proposal'.codeUnits));
  final driver = DriverName.parse('web-request')!;
  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  test('the new kinds parse as kinds a sender may write', () {
    for (final k in [
      Kind.flightDirectorDecisionOnAction,
      Kind.take,
      Kind.outcomeOfProposedAction,
      Kind.driverVersionExpected,
      Kind.driverProcessServing,
      Kind.driverProcessStopped,
    ]) {
      expect(Kind.parse(k.name), k);
    }
  });

  group('DriverHeadedBody', () {
    test('is the driver line, then the rest', () {
      final body = DriverHeadedBody(driver, bytes('{"run":"r"}\n'));
      final encoded = body.encode();
      expect(utf8.decode(encoded), 'driver web-request\n{"run":"r"}\n');
      final read = DriverHeadedBody.parse(encoded)!;
      expect(read.driver, driver);
      expect(utf8.decode(read.rest), '{"run":"r"}\n');
    });

    test('keeps an empty rest', () {
      final read = DriverHeadedBody.parse(bytes('driver web-request\n'))!;
      expect(read.driver, driver);
      expect(read.rest, isEmpty);
    });

    test('keeps its own copy of the rest, which cannot be changed', () {
      final buffer = bytes('driver web-request\nab\n');
      final read = DriverHeadedBody.parse(buffer)!;
      buffer[buffer.length - 2] = 0x7a;
      expect(utf8.decode(read.rest), 'ab\n');
      expect(() => read.rest[0] = 0x7a, throwsUnsupportedError);
    });

    test('refuses a body whose first line is not a whole driver line', () {
      for (final bad in [
        '',
        'driver web-request',
        'driver \n',
        'driver web request\n',
        'driver  web-request\n',
        'Driver web-request\n',
        'pool web-request\n',
        '{"driver":"web-request"}\n',
        'driver wéb\n',
      ]) {
        expect(DriverHeadedBody.parse(bytes(bad)), isNull, reason: bad);
      }
    });
  });

  group('AttachedBody', () {
    test('reads back the parent and the rest', () {
      final body = AttachedBody(proposal, bytes('hello\n')).encode();
      final read = AttachedBody.parse(body)!;
      expect(read.parent, proposal);
      expect(utf8.decode(read.rest), 'hello\n');
    });

    test('refuses a first line that is not an id', () {
      expect(AttachedBody.parse(bytes('nope\nrest')), isNull);
      expect(AttachedBody.parse(bytes(proposal.hex)), isNull);
    });
  });

  group('DriverName', () {
    test('refuses spaces, empty names and other characters', () {
      for (final bad in ['', 'a b', 'a/b', 'drïver']) {
        expect(DriverName.parse(bad), isNull, reason: bad);
      }
    });
  });

  group('DecisionBody', () {
    final until = DateTime.utc(2026, 12, 5, 2, 30, 0, 123);

    // A new head breaks every switch that names each head, so it ships as
    // a minor release (0.2.x -> 0.3.0), never a patch. This test fails to
    // compile until the head is added here.
    test('a switch over a head names every head', () {
      bool allows(DecisionHead head) => switch (head) {
        AllowHead() => true,
        DenyHead() => false,
      };
      expect(allows(DenyHead.deny), isFalse);
    });

    final request = ObjectId.of(bytes('request'));
    final piece = ObjectId.of(bytes('piece'));

    // A body of [head]'s lines, the empty line ending the head, then a rest.
    DecisionBody? withHead(String head) =>
        DecisionBody.parse(bytes('${proposal.hex}\n$head\nrest'));

    test(
      'an Allow is parent, driver, valid-until, reads, empty line, rest',
      () {
        final body = DecisionBody(
          proposal,
          AllowHead(driver, until, reads: {request, piece}),
          bytes('human line\n{"json":1}'),
        ).encode();
        expect(
          utf8.decode(body),
          '${proposal.hex}\ndriver web-request\n'
          'valid-until ${until.millisecondsSinceEpoch}\n'
          'reads ${request.hex}\nreads ${piece.hex}\n'
          '\nhuman line\n{"json":1}',
        );
        final read = DecisionBody.parse(body)!;
        expect(read.proposal, proposal);
        final head = read.head as AllowHead; // cast-ok: asserting the case read
        expect(head.driver, driver);
        expect(head.validUntil, until);
        expect(head.validUntil.isUtc, isTrue);
        expect(head.reads, [request, piece]);
        expect(utf8.decode(read.rest), 'human line\n{"json":1}');
      },
    );

    test('an Allow may list no reads', () {
      final body = DecisionBody(
        proposal,
        AllowHead(driver, until, reads: {}),
        bytes('t@1 -> allow\n'),
      ).encode();
      final read = DecisionBody.parse(body)!;
      final head = read.head as AllowHead; // cast-ok: asserting the case read
      expect(head.reads, isEmpty);
      expect(utf8.decode(read.rest), 't@1 -> allow\n');
    });

    test('any line in an Allow head after valid-until must be a reads', () {
      for (final reads in [
        'reads \n',
        'reads ${request.hex.toUpperCase()}\n',
        'reads ${request.hex.substring(1)}\n',
        'reads ${request.hex} \n',
        'reads  ${request.hex}\n',
        'reads ${request.hex}\nreads ${request.hex}\n',
        'human line\n',
        'reads ${request.hex}\nhuman line\n',
        'driver web-request\n',
      ]) {
        expect(
          withHead('driver web-request\nvalid-until 5\n$reads'),
          isNull,
          reason: reads,
        );
      }
    });

    test('a body with no empty line ending the head is refused', () {
      for (final body in [
        '${proposal.hex}\n',
        '${proposal.hex}\nt@1 -> deny',
        '${proposal.hex}\ndriver web-request\nvalid-until 5\n',
        '${proposal.hex}\ndriver web-request\nvalid-until 5\n'
            'reads ${request.hex}',
      ]) {
        expect(DecisionBody.parse(bytes(body)), isNull, reason: body);
      }
    });

    test('an AllowHead keeps its own copy of the reads', () {
      final reads = {request};
      final head = AllowHead(driver, until, reads: reads);
      reads.add(piece);
      expect(head.reads, [request]);
      expect(() => head.reads.add(piece), throwsUnsupportedError);
    });

    test('a rest changed after construction does not change the body', () {
      final rest = bytes('t@1 -> deny\n');
      final body = DecisionBody(proposal, DenyHead.deny, rest);
      rest[0] = 'x'.codeUnitAt(0);
      expect(utf8.decode(body.rest), 't@1 -> deny\n');
      expect(() => body.rest[0] = 0x78, throwsUnsupportedError);
    });

    test('a valid-until past what a DateTime holds is refused', () {
      expect(
        withHead('driver web-request\nvalid-until 9999999999999999\n'),
        isNull,
      );
    });

    test('an AllowHead refuses an instant before 1970', () {
      expect(
        () => AllowHead(driver, DateTime.utc(1969, 12, 31), reads: {}),
        throwsArgumentError,
      );
    });

    test('a rest made of head lines reads back as the rest, not the head', () {
      for (final (head, rest) in [
        (DenyHead.deny as DecisionHead, 'driver web-request\nvalid-until 5\n'),
        (DenyHead.deny, 'reads ${piece.hex}\n'),
        (AllowHead(driver, until, reads: {request}), 'reads ${piece.hex}\n'),
        (AllowHead(driver, until, reads: {}), '\n\ndriver other\n'),
      ]) {
        final read = DecisionBody.parse(
          DecisionBody(proposal, head, bytes(rest)).encode(),
        )!;
        expect(read.head.runtimeType, head.runtimeType, reason: rest);
        if ((read.head, head) case (
          AllowHead(reads: final got),
          AllowHead(reads: final wrote),
        )) {
          expect(got, wrote, reason: rest);
        }
        expect(utf8.decode(read.rest), rest, reason: rest);
      }
    });

    test('a deny is parent, empty line, then the rest', () {
      final body = DecisionBody(
        proposal,
        DenyHead.deny,
        bytes('t@1 reads x -> deny\n'),
      ).encode();
      expect(utf8.decode(body), '${proposal.hex}\n\nt@1 reads x -> deny\n');
      final read = DecisionBody.parse(body)!;
      expect(read.head, DenyHead.deny);
      expect(utf8.decode(read.rest), 't@1 reads x -> deny\n');
    });

    test('a head that is not empty and not a whole Allow is refused', () {
      for (final head in [
        'driver web-request\n',
        'driver web-request\nvalid-until soon\n',
        'driver web-request\nvalid-until 01\n',
        'driver web-request\nvalid-until -5\n',
        'driver a b\nvalid-until 5\n',
        'valid-until 5\ndriver web-request\n',
        't@1 -> deny\n',
        'reads ${request.hex}\n',
      ]) {
        expect(withHead(head), isNull, reason: head);
      }
    });

    test('a non-ASCII head line is refused', () {
      for (final head in [
        'driver wéb\nvalid-until 5\n',
        'driver web-request\nvalid-until 5\nreads é\n',
      ]) {
        expect(withHead(head), isNull, reason: head);
      }
    });

    test('an AllowHead keeps its instant as UTC milliseconds', () {
      final local = DateTime.fromMicrosecondsSinceEpoch(1000999);
      final head = AllowHead(driver, local, reads: {});
      expect(head.validUntil.isUtc, isTrue);
      expect(head.validUntil.millisecondsSinceEpoch, 1000);
    });
  });
}
