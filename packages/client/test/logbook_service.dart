/// The logbook service the tests talk to, run as a program of its own from
/// test/logbook_service, whose is_logbook resolves apart from this client's.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

final _package = Directory('test/logbook_service').absolute.path;

/// Gets test/logbook_service's packages: once, before the first [start].
Future<void> getServicePackages() async {
  final got = await Process.run(Platform.resolvedExecutable, [
    'pub',
    'get',
  ], workingDirectory: _package);
  if (got.exitCode != 0) throw StateError('pub get: ${got.stderr}');
}

/// A running service, stopped with [stop].
final class LogbookServiceProcess {
  LogbookServiceProcess._(this._process);

  final Process _process;

  /// Starts a service keeping its logbook in [folder] (made first if it isn't
  /// there) under the sender table [senders], writing through [writeSocket]
  /// and reading through [readSocket]. Completes once both sockets listen.
  static Future<LogbookServiceProcess> start({
    required String folder,
    required String senders,
    required String writeSocket,
    required String readSocket,
  }) async {
    Directory(folder).createSync(recursive: true);
    final table = File('$folder.senders')..writeAsStringSync(senders);
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['run', 'is_logbook:service'],
      workingDirectory: _package,
      environment: {
        'LOGBOOK_DIR': folder,
        'LOGBOOK_SOCKET': writeSocket,
        'LOGBOOK_SENDERS': table.path,
        'LOGBOOK_READ_SOCKET': readSocket,
      },
    );
    final err = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(err.write);
    // The service prints its code hash once both sockets are listening. Its
    // output is read to the end, so a full pipe never stops it.
    final started = Completer<bool>();
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line.startsWith('code ') && !started.isCompleted) {
              started.complete(true);
            }
          },
          onDone: () {
            if (!started.isCompleted) started.complete(false);
          },
        );
    final listening = await started.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () => false,
    );
    if (!listening) {
      process.kill();
      throw StateError('the service did not start: $err');
    }
    return LogbookServiceProcess._(process);
  }

  /// Stops the service, as SIGTERM does, and waits for it to exit.
  Future<void> stop() async {
    _process.kill();
    await _process.exitCode;
  }
}

/// Adds [bytes] to the logbook in [folder] past the service, which must be
/// stopped: an entry the service reads back at its next start, unchecked.
Future<void> addPastService(String folder, Uint8List bytes) async {
  final file = File('$folder.add')..writeAsBytesSync(bytes);
  final got = await Process.run(Platform.resolvedExecutable, [
    'run',
    'logbook_service_for_tests:add',
    folder,
    file.path,
  ], workingDirectory: _package);
  file.deleteSync();
  if (got.exitCode != 0) throw StateError('add: ${got.stderr}');
}
