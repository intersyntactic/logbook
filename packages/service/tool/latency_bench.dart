/// Measures how long an entry takes from one program's write to another
/// program's read, through a logbook service of its own in a temporary
/// folder, never a box's own logbook. Run it as any user, from this package:
///
///     dart run tool/latency_bench.dart [writers] [appends] [interval-ms]
///
/// `writers` processes (default 1) each append `appends` entries (default
/// 400), one every `interval-ms` (default 25), while one reader process
/// subscribed to them stamps each as it arrives. It prints the write round
/// trip and the write-to-read time at the median, p90, p99 and max, then
/// how long a new subscription takes to catch up past those entries, once
/// asking for their kind and once for another.
///
/// It exits 1, after printing why, when a write is not `Written`, the reader
/// does not get each written entry exactly once, or a catch-up does not find
/// every one of them (or finds any of the other kind).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:is_logbook_service/run_service.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;

final _piece = Kind.parse('bench-piece')!;
final _other = Kind.parse('bench-other')!;

int _nowMicros() => DateTime.now().microsecondsSinceEpoch;

Future<void> main(List<String> args) async {
  switch (args) {
    case ['writer', final socket, final count, final interval, final tag]:
      exit(await _write(socket, int.parse(count), int.parse(interval), tag));
    case ['reader', final readSocket, final count]:
      await _read(readSocket, int.parse(count));
    case [] || [_] || [_, _] || [_, _, _]:
      final numbers = args.map(int.tryParse).toList();
      if (numbers.any((n) => n == null || n < 1)) _usage();
      exit(
        await _bench(
          writers: numbers.elementAtOrNull(0) ?? 1,
          appends: numbers.elementAtOrNull(1) ?? 400,
          intervalMs: numbers.elementAtOrNull(2) ?? 25,
        ),
      );
    default:
      _usage();
  }
}

Never _usage() {
  stderr.writeln(
    'usage: dart run tool/latency_bench.dart [writers] [appends] [interval-ms]',
  );
  exit(64);
}

/// Appends [count] entries, one every [intervalMs], printing each write's
/// round trip in microseconds. Each body is its tag, its number and the
/// time its write began. Returns 1 when any write was not [Written], else 0.
Future<int> _write(String socket, int count, int intervalMs, String tag) async {
  final writer = LogbookWriter(socket);
  var failed = 0;
  for (var i = 0; i < count; i++) {
    final start = _nowMicros();
    final result = await writer.write(
      _piece,
      utf8.encode('$tag $i $start ${'x' * 120}'),
    );
    final took = _nowMicros() - start;
    if (result is! Written) {
      failed++;
      stderr.writeln('$tag write $i: $result');
    }
    stdout.writeln(took);
    final wait = intervalMs * 1000 - took;
    if (wait > 0) await Future<void>.delayed(Duration(microseconds: wait));
  }
  return failed == 0 ? 0 : 1;
}

/// Prints `ready` once caught up, then for each of the next [count] entries
/// `<tag> <i> <microseconds from its write beginning to its arrival here>`.
Future<void> _read(String readSocket, int count) async {
  var seen = 0;
  var caughtUp = false;
  await for (final item in LogbookReader(
    readSocket,
  ).subscribe(kinds: {_piece})) {
    switch (item) {
      case CaughtUp():
        caughtUp = true;
        stdout.writeln('ready');
      case Entry() when caughtUp:
        final [tag, i, began, ...] = utf8.decode(item.body).split(' ');
        stdout.writeln('$tag $i ${_nowMicros() - int.parse(began)}');
        if (++seen == count) exit(0);
      case Entry():
        break;
    }
  }
}

Future<int> _bench({
  required int writers,
  required int appends,
  required int intervalMs,
}) async {
  final user = Platform.environment['USER'];
  if (user == null) {
    stderr.writeln('USER is not set');
    return 78;
  }
  final dir = Directory.systemTemp.createTempSync('lb');
  final logbook = Directory('${dir.path}/logbook')..createSync();
  final socket = '${dir.path}/w.sock';
  final readSocket = '${dir.path}/r.sock';
  File(
    '${dir.path}/senders',
  ).writeAsStringSync('$user $_piece $_other\nreads: $user $_piece $_other\n');
  final stop = Completer<void>();
  final started = StreamController<List<int>>();
  final running = runLogbookService(
    {
      'LOGBOOK_DIR': logbook.path,
      'LOGBOOK_SOCKET': socket,
      'LOGBOOK_READ_SOCKET': readSocket,
      'LOGBOOK_SENDERS': '${dir.path}/senders',
    },
    out: IOSink(started.sink),
    stop: stop.future,
  );
  final problems = <String>[];
  Process? reader;
  try {
    await started.stream.first;
    final total = writers * appends;
    reader = await _child(['reader', readSocket, '$total']);
    final readLines = reader.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .asBroadcastStream();
    // wire-ok: the reader child's first line on its stdout.
    await readLines.firstWhere((line) => line == 'ready');
    final arrivals = readLines.toList();
    final writes = await Future.wait([
      for (var w = 0; w < writers; w++) _writer(socket, appends, intervalMs, w),
    ]);
    for (final (w, (code, _)) in writes.indexed) {
      if (code != 0) problems.add('writer w$w exited $code');
    }
    final arrived = await arrivals.timeout(
      const Duration(seconds: 30),
      onTimeout: () => const [],
    );
    final expected = {
      for (var w = 0; w < writers; w++)
        for (var i = 0; i < appends; i++) 'w$w $i',
    };
    final got = [
      for (final line in arrived) line.substring(0, line.lastIndexOf(' ')),
    ];
    if (got.length != total || !got.toSet().containsAll(expected)) {
      problems.add(
        'the reader got ${got.length} entries, ${got.toSet().length} '
        'different, of the $total written',
      );
    }
    print(
      '$writers writer(s) x $appends appends, one every $intervalMs ms, '
      'in ${dir.path}',
    );
    print(
      'write round trip:  ${_summary([for (final (_, w) in writes) ...w])}',
    );
    print(
      'write to read:     ${_summary([for (final line in arrived) int.parse(line.split(' ').last)])}',
    );
    for (final (kind, want) in [(_piece, total), (_other, 0)]) {
      final start = _nowMicros();
      var n = 0;
      await for (final item in LogbookReader(
        readSocket,
      ).subscribe(kinds: {kind})) {
        if (item is Entry) n++;
        if (item is CaughtUp) break;
      }
      final ms = (_nowMicros() - start) / 1000;
      print('catch up on $kind: $n entries in ${ms.toStringAsFixed(2)} ms');
      if (n != want) problems.add('catching up on $kind found $n, not $want');
    }
  } finally {
    reader?.kill();
    stop.complete();
    await running;
    dir.deleteSync(recursive: true);
  }
  for (final p in problems) {
    stderr.writeln('latency_bench: $p');
  }
  return problems.isEmpty ? 0 : 1;
}

/// Runs writer [w] as a child process: its exit code and each write's round
/// trip in microseconds.
Future<(int, List<int>)> _writer(
  String socket,
  int appends,
  int intervalMs,
  int w,
) async {
  final p = await _child(['writer', socket, '$appends', '$intervalMs', 'w$w']);
  final micros = await p.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map(int.parse)
      .toList();
  return (await p.exitCode, micros);
}

/// This program again, as a child process running [args].
Future<Process> _child(List<String> args) async {
  final process = await Process.start(Platform.resolvedExecutable, [
    Platform.script.toFilePath(),
    ...args,
  ]);
  process.stderr.listen(stderr.add);
  return process;
}

/// [micros] as `n=… p50=… p90=… p99=… max=…` in milliseconds.
String _summary(List<int> micros) {
  if (micros.isEmpty) return 'n=0';
  final sorted = [...micros]..sort();
  String at(double q) =>
      (sorted[((sorted.length - 1) * q).round()] / 1000).toStringAsFixed(1);
  return 'n=${sorted.length} p50=${at(.5)}ms p90=${at(.9)}ms '
      'p99=${at(.99)}ms max=${at(1)}ms';
}
