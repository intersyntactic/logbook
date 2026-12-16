import 'dart:convert';
import 'dart:io';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_driver_version_check/is_driver_version_check.dart';
import 'package:is_logbook/is_logbook.dart';
import 'package:is_logbook/service.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

import '../bin/append_driver_version_expected.dart';

void main() {
  final me = Process.runSync('id', ['-un']).stdout.toString().trim();
  late Directory dir;
  late LogbookService service;
  late LogbookReader reader;
  late LogbookWriter writer;

  Future<void> startWith(String table) async {
    service = await LogbookService.start(
      Logbook.open(dir)!,
      SenderTable.parse(utf8.encode(table)),
      File('${dir.path}.sock'),
      readSocket: File('${dir.path}.read.sock'),
    );
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('append_version_test');
    reader = LogbookReader('${dir.path}.read.sock');
    writer = LogbookWriter('${dir.path}.sock');
    await startWith(
      '$me driver-version-expected\nreads: $me driver-version-expected\n',
    );
  });
  tearDown(() async {
    await service.close();
    dir.deleteSync(recursive: true);
  });

  DriverVersionExpectedBody expecting(String driver, String sha) =>
      DriverVersionExpectedBody(
        DriverName.parse(driver)!,
        DriverVersion.parseExpected('${sha * 40}-${'c' * 12}')!,
      );

  Future<VersionExpectedOutcome> append(
    DriverVersionExpectedBody expected, {
    Future<WriteResult> Function(
      SenderWritableKind,
      List<int>, {
      ObjectId? previous,
    })?
    send,
  }) => appendDriverVersionExpected(
    subscribe: (kinds) => reader.subscribe(kinds: kinds),
    send: send ?? writer.write,
    expected: expected,
  );

  ObjectId expectedAt(VersionExpectedOutcome outcome) => switch (outcome) {
    VersionExpected(:final entry) => entry,
    VersionNotExpected(:final why) ||
    VersionMayOrMayNotBeExpected(:final why) => fail(why),
    OtherVersionsKeptGettingIn(:final attempts) => fail('$attempts tries'),
  };

  /// Each `driver-version-expected` in the logbook, in order: its entry,
  /// what it follows, and its driver and version.
  Future<List<({ObjectId id, ObjectId? previous, String body})>>
  versions() async {
    final found = <({ObjectId id, ObjectId? previous, String body})>[];
    await for (final item in reader.subscribe(
      kinds: {Kind.driverVersionExpected},
    )) {
      switch (item) {
        case Entry(:final id, :final previous, :final body):
          found.add((id: id, previous: previous, body: ascii.decode(body)));
        case CaughtUp():
          return found;
      }
    }
    return fail('the subscription ended before it caught up');
  }

  test('chains a driver\'s versions, so a rollback is a new entry', () async {
    final a = expectedAt(await append(expecting('web', 'a')));
    final b = expectedAt(await append(expecting('web', 'b')));
    final again = expectedAt(await append(expecting('web', 'a')));
    expect(again, isNot(a));
    final written = await versions();
    expect(written.map((v) => v.id), [a, b, again]);
    expect(written.map((v) => v.previous), [null, a, b]);
    expect(written.last.body, ascii.decode(expecting('web', 'a').encode()));
  });

  test('writes nothing when the newest already expects the version', () async {
    final a = expectedAt(await append(expecting('web', 'a')));
    expect(expectedAt(await append(expecting('web', 'a'))), a);
    expect(await versions(), hasLength(1));
  });

  test('keeps each driver\'s versions on a chain of its own', () async {
    final web = expectedAt(await append(expecting('web', 'a')));
    final files = expectedAt(await append(expecting('files', 'a')));
    final webAgain = expectedAt(await append(expecting('web', 'b')));
    final written = await versions();
    expect(written.map((v) => v.previous), [null, null, web]);
    expect(written.map((v) => v.id), [web, files, webAgain]);
  });

  test('reads again when another version gets in first', () async {
    final a = expectedAt(await append(expecting('web', 'a')));
    var slipped = false;
    late ObjectId b;
    final c = expectedAt(
      await append(
        expecting('web', 'c'),
        send: (kind, body, {previous}) async {
          if (!slipped) {
            slipped = true;
            b = expectedAt(await append(expecting('web', 'b')));
          }
          return writer.write(kind, body, previous: previous);
        },
      ),
    );
    final written = await versions();
    expect(written.map((v) => v.id), [a, b, c]);
    expect(written.map((v) => v.previous), [null, a, b]);
  });

  test('reads again when another first version gets in first', () async {
    var slipped = false;
    late ObjectId a;
    final b = expectedAt(
      await append(
        expecting('web', 'b'),
        send: (kind, body, {previous}) async {
          if (!slipped) {
            slipped = true;
            a = expectedAt(await append(expecting('web', 'a')));
          }
          return writer.write(kind, body, previous: previous);
        },
      ),
    );
    final written = await versions();
    expect(written.map((v) => v.id), [a, b]);
    expect(written.map((v) => v.previous), [null, a]);
  });

  test('says other versions kept getting in first, and is not in', () async {
    final a = expectedAt(await append(expecting('web', 'a')));
    var slipped = 0;
    final outcome = await append(
      expecting('web', '0'),
      send: (kind, body, {previous}) async {
        slipped++;
        await append(expecting('web', String.fromCharCode(0x61 + slipped)));
        return writer.write(kind, body, previous: previous);
      },
    );
    expect(
      outcome,
      isA<OtherVersionsKeptGettingIn>().having((o) => o.attempts, 'tries', 5),
    );
    final written = await versions();
    expect(written.first.id, a);
    expect(
      written.map((v) => v.body),
      isNot(contains(ascii.decode(expecting('web', '0').encode()))),
    );
  });

  test('says why the logbook refused it', () async {
    await service.close();
    await startWith('reads: $me driver-version-expected\n');
    expect(
      await append(expecting('web', 'a')),
      isA<VersionNotExpected>().having(
        (o) => o.why,
        'why',
        contains('refused it: kind driver-version-expected for user'),
      ),
    );
  });

  test('exits 64 on an argument it cannot read', () async {
    for (final bad in [
      <String>[],
      ['--driver=web'],
      [
        '--read-socket=r',
        '--write-socket=w',
        '--driver=web',
        '--version=${'a' * 40}',
      ],
      [
        '--read-socket=r',
        '--write-socket=w',
        '--driver=Not A Name',
        '--version=${'a' * 40}-${'c' * 12}',
      ],
      ['--elsewhere=x'],
    ]) {
      final run = await Process.run(Platform.resolvedExecutable, [
        'run',
        'bin/append_driver_version_expected.dart',
        ...bad,
      ]);
      expect(run.exitCode, 64, reason: '$bad: ${run.stderr}');
    }
  });

  test('prints ok and the entry, as a deploy reads it', () async {
    final run = await Process.run(Platform.resolvedExecutable, [
      'run',
      'bin/append_driver_version_expected.dart',
      '--read-socket=${dir.path}.read.sock',
      '--write-socket=${dir.path}.sock',
      '--driver=web',
      '--version=${'a' * 40}-${'c' * 12}',
    ]);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    final written = await versions();
    expect(run.stdout, 'ok ${written.single.id.hex}\n');
  });
}
