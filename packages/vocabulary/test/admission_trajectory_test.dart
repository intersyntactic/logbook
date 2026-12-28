import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

Uint8List _bytes(String s) => utf8.encode(s);

void main() {
  final event = ObjectId.of(_bytes('event'));
  final trajectory = ObjectId.of(_bytes('trajectory'));
  final admission = ObjectId.of(_bytes('admission'));

  AdmissionTrajectory? read(Map<String, Object?> fields) =>
      AdmissionTrajectory.parse(_bytes(jsonEncode(fields)));

  test('each case is read back from its own fields, beside others', () {
    for (final (written, of) in [
      (AdmissionStartsTrajectory(event), admission),
      (AdmissionToTrajectory(event, trajectory), trajectory),
      (AdmissionToNoTrajectory(event), null),
    ]) {
      final back = read({
        'decisionFormat': 5,
        ...written.toFields(),
        'startsTurn': true,
      });
      expect(back.runtimeType, written.runtimeType);
      expect(back!.event, event);
      expect(back.trajectoryOf(admission), of);
    }
  });

  test('the fields are the ones the docking station writes', () {
    expect(AdmissionStartsTrajectory(event).toFields(), {
      'event': event.hex,
      'startsTrajectory': true,
    });
    expect(AdmissionToTrajectory(event, trajectory).toFields(), {
      'event': event.hex,
      'trajectory': trajectory.hex,
    });
    expect(AdmissionToNoTrajectory(event).toFields(), {'event': event.hex});
  });

  test('a body that says it badly is not one', () {
    for (final fields in <Map<String, Object?>>[
      {},
      {'event': null},
      {'event': 'x'},
      {'event': event.hex.toUpperCase()},
      {
        'event': {'entry': event.hex, 'position': 0},
      },
      {'event': event.hex, 'startsTrajectory': false},
      {'event': event.hex, 'startsTrajectory': 'true'},
      {'event': event.hex, 'startsTrajectory': null},
      {'event': event.hex, 'trajectory': null},
      {'event': event.hex, 'trajectory': 'x'},
      {
        'event': event.hex,
        'startsTrajectory': true,
        'trajectory': trajectory.hex,
      },
    ]) {
      expect(read(fields), isNull, reason: '$fields');
    }
    expect(AdmissionTrajectory.parse(_bytes('[]')), isNull);
    expect(AdmissionTrajectory.parse(_bytes('not json')), isNull);
    expect(AdmissionTrajectory.parse(Uint8List.fromList([0xff])), isNull);
  });

  test('a key named twice is refused', () {
    expect(
      AdmissionTrajectory.parse(
        _bytes('{"event":"${event.hex}","event":"${trajectory.hex}"}'),
      ),
      isNull,
    );
  });

  test("a person's lone surrogate in another field does not refuse it", () {
    expect(
      AdmissionTrajectory.parse(
        _bytes('{"event":"${event.hex}","said":"\\ud800"}'),
      ),
      isA<AdmissionToNoTrajectory>(),
    );
  });
}
