import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));
  final started = ObjectId.of(bytes('started\n-\n'));
  final fd = UserId.parse(1001)!;
  final airlock = UserId.parse(70)!;
  final decision = Kind.flightDirectorDecisionOnAction;
  final proposal = Kind.parse('proposed-action')!;
  final post = Kind.parse('post')!;

  final table = KindsEachUserMaySend.of(started, {
    fd: {decision, post},
    airlock: {proposal, post},
  });

  test('is a kind only the service writes, so no table line grants it', () {
    expect(Kind.parse('kinds-each-user-may-send'), isNull);
    expect(Kind.read('kinds-each-user-may-send'), Kind.kindsEachUserMaySend);
    expect(Kind.kindsEachUserMaySend.writtenOnlyByService, isTrue);
  });

  test('says who may send a kind, and every kind someone may', () {
    expect(table.sendersOf(decision), {fd});
    expect(table.sendersOf(post), {fd, airlock});
    expect(table.sendersOf(Kind.take), isEmpty);
    expect(table.sendable, {decision, post, proposal});
    expect(table.kindsOf(airlock), {proposal, post});
    expect(table.kindsOf(UserId.parse(5)!), isEmpty);
  });

  test('writes users by uid and kinds by name, and reads that back', () {
    final encoded = table.encode();
    expect(
      utf8.decode(encoded),
      '${started.hex}\n'
      '70 post proposed-action\n'
      '1001 flight-director-decision-on-action post\n',
    );
    final read = KindsEachUserMaySend.parse(encoded)!;
    expect(read.started, started);
    expect(read.sendersOf(decision), {fd});
    expect(read.encode(), encoded);
  });

  test('leaves out a user given no kinds', () {
    final t = KindsEachUserMaySend.of(started, {fd: {}});
    expect(utf8.decode(t.encode()), '${started.hex}\n');
    expect(KindsEachUserMaySend.parse(t.encode())!.sendable, isEmpty);
  });

  test('reads back only the one form it writes', () {
    final h = started.hex;
    for (final bad in [
      '',
      h,
      '${h.toUpperCase()}\n',
      'nothex\n',
      '$h\n70 post',
      '$h\n70\n',
      '$h\n70 post post\n',
      '$h\n70 proposed-action post\n',
      '$h\n1001 post\n70 post\n',
      '$h\n70 post\n70 take\n',
      '$h\n70  post\n',
      '$h\n070 post\n',
      '$h\n65534 post\n',
      '$h\n70 started\n',
      '$h\n70 post\n\n',
    ]) {
      expect(KindsEachUserMaySend.parse(bytes(bad)), isNull, reason: bad);
    }
  });

  test('a change to the map it was made from changes nothing', () {
    final kinds = {
      fd: {decision},
    };
    final t = KindsEachUserMaySend.of(started, kinds);
    kinds[fd]!.add(post);
    kinds[airlock] = {post};
    expect(t.sendable, {decision});
    expect(() => t.kindsOf(fd).add(post), throwsUnsupportedError);
  });

  test('one read back cannot be changed through what it hands out', () {
    final read = KindsEachUserMaySend.parse(table.encode())!;
    expect(() => read.kindsOf(fd).add(Kind.take), throwsUnsupportedError);
    expect(read.sendersOf(Kind.take), isEmpty);
  });
}
