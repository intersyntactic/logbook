import 'dart:io';
import 'dart:typed_data';

import 'package:is_append_only_record/code_hash.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:test/test.dart';

/// What `shasum` prints for this package's [folders], each path listed as
/// `is_append_only_record/<folder>/<path>`, the way a program that hashes its `lib/`
/// and another folder would document it.
String shasumOf(List<String> folders) {
  final r = Process.runSync('bash', [
    '-c',
    'for d in ${folders.join(' ')}; do (cd "\$d" && '
        "find . -type f -name '*.dart' -print0 | LC_ALL=C sort -z | "
        'xargs -0 shasum -a 256 | sed "s|  \\./|  ./is_append_only_record/\$d/|"); '
        'done | shasum -a 256',
  ]);
  expect(r.exitCode, 0, reason: r.stderr as String);
  return (r.stdout as String).substring(0, 64);
}

void main() {
  final libAndTest = [
    CodeFolder.under('is_append_only_record', 'lib'),
    CodeFolder.under('is_append_only_record', 'test'),
  ];

  group('a code folder', () {
    test('is a relative folder of a package', () {
      expect(
        CodeFolder.under('is_append_only_record', 'lib/src').prefix,
        'is_append_only_record/lib/src',
      );
      expect(
        CodeFolder.lib('is_append_only_record').prefix,
        'is_append_only_record',
      );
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
          () => CodeFolder.under('is_append_only_record', bad),
          throwsArgumentError,
          reason: bad,
        );
      }
      expect(() => CodeFolder.lib('Not-A-Package'), throwsArgumentError);
    });
  });

  group('measuredCodeHash', () {
    test("is what shasum prints for each folder's files under its prefix", () {
      expect(measuredCodeHash(libAndTest)!.hex, shasumOf(['lib', 'test']));
    });

    test('is null when a folder is not on disk, and does not throw', () {
      expect(
        measuredCodeHash([
          CodeFolder.under('is_append_only_record', 'no_such_folder'),
        ]),
        isNull,
      );
    });
  });

  group('codeHash run from source', () {
    final measured = measuredCodeHash(libAndTest)!;

    test('is the measured hash, with no define or a matching one', () {
      for (final built in ['', measured.hex]) {
        expect(
          codeHash(folders: libAndTest, define: 'x.code', built: built),
          measured,
          reason: built,
        );
      }
    });

    test('refuses a define that is not the measured hash', () {
      final other = ObjectId.of(Uint8List.fromList('other code'.codeUnits)).hex;
      expect(
        () => codeHash(folders: libAndTest, define: 'x.code', built: other),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('build with -Dx.code=${measured.hex}'),
          ),
        ),
      );
    });

    test('is null when a listed file cannot be read', () {
      final name = 'unreadable_$pid';
      final folder = Directory(name)..createSync();
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File('$name/a.dart')..writeAsStringSync('// a\n');
      final folders = [CodeFolder.under('is_append_only_record', name)];
      expect(measuredCodeHash(folders), isNotNull);
      Process.runSync('chmod', ['000', file.path]);
      addTearDown(() => Process.runSync('chmod', ['644', file.path]));
      expect(measuredCodeHash(folders), isNull);
    });

    test('refuses a define that is not a code hash', () {
      expect(
        () => codeHash(folders: libAndTest, define: 'x.code', built: 'x'),
        throwsStateError,
      );
    });
  });
}
