import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:is_append_only_record/is_append_only_record.dart';
import 'package:is_logbook_service/is_logbook_service.dart';
import 'package:test/test.dart';

/// The indented block after the README line ending in [marker], so a test
/// runs exactly what the README tells the person to run.
String readmeBlock(String marker) {
  final lines = File('README.md').readAsLinesSync();
  final start = lines.indexWhere((l) => l.endsWith(marker));
  expect(start, isNot(-1), reason: 'the README has no line ending "$marker"');
  return lines
      .skip(start + 2)
      .takeWhile((l) => l.startsWith('    '))
      .map((l) => l.substring(4))
      .join('\n');
}

String bash(String script, Directory dir) {
  final r = Process.runSync('bash', ['-c', script], workingDirectory: dir.path);
  expect(r.exitCode, 0, reason: r.stderr as String);
  return r.stdout as String;
}

/// The folder holding the `.dart_tool` these tests resolve packages
/// through: the workspace's root.
final _pubRoot = File.fromUri(Isolate.packageConfigSync!).parent.parent;

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('service_code'));
  tearDown(() => dir.deleteSync(recursive: true));

  test("the code hash is what the README's command prints", () {
    final printed = bash(readmeBlock('`dart pub get`:'), _pubRoot);
    expect(LogbookService.measuredCode()!.hex, printed.substring(0, 64));
  });

  for (final package in [
    'checked_json',
    'is_append_only_record',
    'is_content_id',
    'is_driver_version_check',
    'is_logbook_service',
    'is_logbook_vocabulary',
    'is_unix_socket_user_check',
  ]) {
    test("the code hash covers $package's code", () {
      final command = readmeBlock('`dart pub get`:');
      final without = command.replaceFirst(RegExp(' $package(?=[ ;])'), '');
      expect(without, isNot(command));
      final printed = bash(without, _pubRoot);
      expect(
        LogbookService.measuredCode()!.hex,
        isNot(printed.substring(0, 64)),
      );
    });
  }

  test('a record the service opens names its code', () {
    final record = LogbookService.openRecord(dir)!;
    addTearDown(record.close);
    expect(record.codeHash, LogbookService.measuredCode());
  });

  test('start refuses a record it did not open, which names other code', () {
    final other = AppendOnlyRecord.open(
      dir,
      writersFolders: const [],
      define: 'other.code',
      built: '',
    )!;
    addTearDown(other.close);
    expect(
      LogbookService.start(
        other,
        SenderTable.parse(Uint8List(0)),
        File('${dir.path}.sock'),
      ),
      throwsArgumentError,
    );
  });

  test('code_hash prints the code hash as the define', () {
    final r = Process.runSync('dart', ['run', 'is_logbook_service:code_hash']);
    expect(r.exitCode, 0, reason: r.stderr as String);
    expect(
      (r.stdout as String).trim(),
      '-Dis_logbook_service.code=${LogbookService.measuredCode()!.hex}',
    );
  });

  group('a compiled build', () {
    late Directory build;
    setUpAll(() => build = Directory.systemTemp.createTempSync('svc_build'));
    tearDownAll(() => build.deleteSync(recursive: true));

    String runCompiled(List<String> args, String name) {
      final exe = '${build.path}/$name';
      final c = Process.runSync('dart', [
        'compile',
        'exe',
        ...args,
        'test/open_record_compiled.dart',
        '-o',
        exe,
      ]);
      expect(c.exitCode, 0, reason: '${c.stdout}${c.stderr}');
      final r = Process.runSync(exe, [dir.path]);
      expect(r.exitCode, 0, reason: r.stderr as String);
      return (r.stdout as String).trim();
    }

    test('given the define, opens and names the service code', () {
      final hash = LogbookService.measuredCode()!.hex;
      expect(
        runCompiled(['-D${LogbookService.builtDefine}=$hash'], 'with'),
        hash,
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('without it, does not open', () {
      expect(runCompiled([], 'without'), 'null');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
