import 'dart:io';
import 'dart:typed_data';

import 'package:is_logbook/code_hash.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:test/test.dart';

/// What `shasum` prints for this package's [folders], each path listed as
/// `is_logbook/<folder>/<path>`, the way a program that hashes its `bin/`
/// and `lib/` would document it.
String shasumOf(List<String> folders) {
  final r = Process.runSync('bash', [
    '-c',
    'for d in ${folders.join(' ')}; do (cd "\$d" && '
        "find . -type f -name '*.dart' -print0 | LC_ALL=C sort -z | "
        'xargs -0 shasum -a 256 | sed "s|  \\./|  ./is_logbook/\$d/|"); '
        'done | shasum -a 256',
  ]);
  expect(r.exitCode, 0, reason: r.stderr as String);
  return (r.stdout as String).substring(0, 64);
}

void main() {
  final binAndLib = [
    CodeFolder.under('is_logbook', 'bin'),
    CodeFolder.under('is_logbook', 'lib'),
  ];

  group('a code folder', () {
    test('is a relative folder of a package', () {
      expect(
        CodeFolder.under('is_logbook', 'lib/src').prefix,
        'is_logbook/lib/src',
      );
      expect(CodeFolder.lib('is_logbook').prefix, 'is_logbook');
      for (final bad in [
        '',
        '.',
        '..',
        '../x',
        'a/../b',
        'a/.',
        '/abs',
        'a//b',
        'a/',
      ]) {
        expect(
          () => CodeFolder.under('is_logbook', bad),
          throwsArgumentError,
          reason: bad,
        );
      }
      expect(() => CodeFolder.lib('Not-A-Package'), throwsArgumentError);
    });
  });

  group('measuredCodeHash', () {
    test("is what shasum prints for each folder's files under its prefix", () {
      expect(measuredCodeHash(binAndLib)!.hex, shasumOf(['bin', 'lib']));
    });

    test('is null when a folder is not on disk, and does not throw', () {
      expect(
        measuredCodeHash([CodeFolder.under('is_logbook', 'no_such_folder')]),
        isNull,
      );
    });
  });

  group('codeHash run from source', () {
    final measured = measuredCodeHash(binAndLib)!;

    test('is the measured hash, with no define or a matching one', () {
      for (final built in ['', measured.hex]) {
        expect(
          codeHash(folders: binAndLib, define: 'x.code', built: built),
          measured,
          reason: built,
        );
      }
    });

    test('refuses a define that is not the measured hash', () {
      final other = ObjectId.of(Uint8List.fromList('other code'.codeUnits)).hex;
      expect(
        () => codeHash(folders: binAndLib, define: 'x.code', built: other),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('build with -Dx.code=${measured.hex}'),
          ),
        ),
      );
    });

    test('names the code as it first measured it, not a checkout since', () {
      final name = 'measure_once_$pid';
      final folder = Directory(name)..createSync();
      addTearDown(() => folder.deleteSync(recursive: true));
      File('$name/a.dart').writeAsStringSync('// a\n');
      final folders = [CodeFolder.under('is_logbook', name)];
      final first = codeHash(folders: folders, define: 'x.code', built: '');
      expect(first, isNotNull, reason: 'run from source, so it measures');
      File('$name/b.dart').writeAsStringSync('// b\n');
      expect(measuredCodeHash(folders), isNot(first));
      expect(codeHash(folders: folders, define: 'x.code', built: ''), first);
    });

    test('is null when a listed file cannot be read', () {
      final name = 'unreadable_$pid';
      final folder = Directory(name)..createSync();
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File('$name/a.dart')..writeAsStringSync('// a\n');
      final folders = [CodeFolder.under('is_logbook', name)];
      expect(measuredCodeHash(folders), isNotNull);
      Process.runSync('chmod', ['000', file.path]);
      addTearDown(() => Process.runSync('chmod', ['644', file.path]));
      expect(measuredCodeHash(folders), isNull);
    });

    test('refuses a define that is not a code hash', () {
      expect(
        () => codeHash(folders: binAndLib, define: 'x.code', built: 'x'),
        throwsStateError,
      );
    });
  });
}
