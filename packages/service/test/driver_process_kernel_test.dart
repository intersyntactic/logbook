/// driverProcessFromKernel against the running kernel: every other test of
/// the driver unit check hands the service a fake reader.
@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:is_driver_version_check/is_driver_version_check.dart';
import 'package:is_logbook_service/src/driver_process.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late ServerSocket server;
  late StreamIterator<Socket> accepted;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('driver_process_kernel_');
    server = await ServerSocket.bind(
      InternetAddress('${dir.path}/s', type: InternetAddressType.unix),
      0,
    );
    accepted = StreamIterator(server);
  });

  tearDown(() async {
    await accepted.cancel();
    await server.close();
    dir.deleteSync(recursive: true);
  });

  /// The next connection [server] accepts, from whichever process.
  Future<Socket> nextPeer() async {
    final next = await accepted.moveNext().timeout(const Duration(seconds: 30));
    expect(next, isTrue, reason: 'the server stopped accepting');
    return accepted.current;
  }

  test('a peer outside any version slice is read as not in one', () async {
    final client = await Socket.connect(server.address, 0);
    addTearDown(client.destroy);
    final peer = await nextPeer();
    addTearDown(peer.destroy);

    final reading = driverProcessFromKernel(peer);

    expect(
      reading,
      isA<DriverProcessUnread>().having(
        (r) => r.reason,
        'reason',
        DriverProcessUnreadReason.notInAVersionSlice,
      ),
      reason:
          'the test process is in no version slice; noPeerPidfd here means '
          'a kernel older than 6.5 and nothing below the pidfd was tested',
    );
  });

  test('a running peer whose cgroup cannot be read says so', () async {
    final client = await Socket.connect(server.address, 0);
    addTearDown(client.destroy);
    final peer = await nextPeer();
    addTearDown(peer.destroy);

    expect(
      driverProcessFromKernel(peer, readCgroup: (_) => null),
      isA<DriverProcessUnread>().having(
        (r) => r.reason,
        'reason',
        DriverProcessUnreadReason.cgroupUnreadable,
      ),
    );
  });

  // GitHub's runners have systemd and passwordless sudo; a developer's
  // machine may not, but CI never skips it.
  bool canStartUnits;
  try {
    canStartUnits =
        Process.runSync('sudo', ['-n', 'systemd-run', '--version']).exitCode ==
        0;
  } on ProcessException {
    canStartUnits = false;
  }
  final onCi = Platform.environment['GITHUB_ACTIONS'] == 'true';

  test(
    'a peer in a version slice is read, then seen to end, then unread',
    () async {
      final exe = '${dir.path}/connect_and_hold';
      final compiled = Process.runSync('dart', [
        'compile',
        'exe',
        'test/connect_and_hold.dart',
        '-o',
        exe,
      ]);
      expect(compiled.exitCode, 0, reason: '${compiled.stderr}');

      final sha = 'a' * 40;
      final digest = 'b' * 12;
      final unit = 'logbook-kernel-test-$pid';
      final started = Process.runSync('sudo', [
        '-n',
        'systemd-run',
        '--quiet',
        '--collect',
        '--slice=system-version_${sha}_$digest.slice',
        '--unit=$unit',
        exe,
        server.address.address,
      ]);
      expect(started.exitCode, 0, reason: '${started.stderr}');
      addTearDown(
        () => Process.runSync('sudo', ['-n', 'systemctl', 'stop', unit]),
      );
      final peer = await nextPeer();
      addTearDown(peer.destroy);

      final reading = switch (driverProcessFromKernel(peer)) {
        final DriverProcessRead read => read,
        DriverProcessUnread(:final reason) => fail('read nothing: $reason'),
      };
      addTearDown(reading.process.close);
      expect(
        reading.version.matches(DriverVersion.parseExpected('$sha-$digest')!),
        isTrue,
        reason: '${reading.version}',
      );
      expect(reading.unit, UnitName.parse('$unit.service'));
      expect(reading.process.life(), isA<Alive>());

      final stopped = Process.runSync('sudo', [
        '-n',
        'systemctl',
        'stop',
        unit,
      ]);
      expect(stopped.exitCode, 0, reason: '${stopped.stderr}');
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (reading.process.life() is! Ended &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(reading.process.life(), isA<Ended>());

      // Whether a kernel still hands out an ended peer's pidfd depends on
      // its version; either way nothing may be read.
      expect(
        driverProcessFromKernel(peer),
        isA<DriverProcessUnread>().having(
          (r) => r.reason,
          'reason',
          anyOf(
            DriverProcessUnreadReason.notRunning,
            DriverProcessUnreadReason.pidfdUnreadable,
          ),
        ),
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: canStartUnits || onCi
        ? false
        : 'needs systemd and passwordless sudo to start a unit',
  );
}
