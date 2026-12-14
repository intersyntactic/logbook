import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook/is_logbook.dart';
import 'package:is_logbook_format/is_logbook_format.dart';
import 'package:test/test.dart';

Uint8List bytesOf(String s) => utf8.encode(s);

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

/// [Logbook.open] of [path] from another isolate. Top-level, so the
/// closure sent to it carries [path] and nothing of a test's state.
Future<Logbook?> openInAnotherIsolate(String path) =>
    Isolate.run(() => Logbook.open(Directory(path)));

/// [logbook]'s code hash, read in another isolate. Top-level, so the
/// closure sent to it carries [logbook] and nothing of a test's state.
Future<FileSetId> codeHashInAnotherIsolate(Logbook logbook) =>
    Isolate.run(() => logbook.codeHash);

/// Reads [path] over and over, as anything else in a process might.
void readForever(String path) {
  while (true) {
    try {
      File(path).readAsBytesSync();
    } on FileSystemException {
      // Not written yet.
    }
  }
}

String bash(String script, Directory dir) {
  final r = Process.runSync('bash', ['-c', script], workingDirectory: dir.path);
  expect(r.exitCode, 0, reason: r.stderr as String);
  return r.stdout as String;
}

void main() {
  late Directory dir;
  late Logbook logbook;
  File entries() => File('${dir.path}/entries');
  Uint8List entriesBytes() => entries().readAsBytesSync();
  File object(ObjectId id) => File(
    '${dir.path}/objects/${id.hex.substring(0, 2)}/${id.hex.substring(2)}',
  );
  void addAll(String prefix, int n) {
    for (var i = 0; i < n; i++) {
      logbook.add(bytesOf('$prefix $i'));
    }
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('logbook_test');
    logbook = Logbook.open(dir)!;
  });
  tearDown(() {
    logbook.close();
    dir.deleteSync(recursive: true);
  });

  group('names', () {
    test(
      'an object id and an entry hash with the same bytes are not equal',
      () {
        final digest = ObjectId.of(bytesOf('x')).bytes;
        expect(
          ObjectId.fromDigest(digest),
          isNot(EntryHash.fromDigest(digest)),
        );
      },
    );

    test("the logbook's origin is the sha256 of its format's name", () {
      final printed = bash("printf 'is_logbook/1' | shasum -a 256", dir);
      expect(EntryHash.origin.hex, printed.substring(0, 64));
    });
  });

  test("the code hash is what the README's command prints", () {
    final printed = bash(readmeBlock('`dart pub get`:'), Directory.current);
    expect(Logbook.ownHash()!.hex, printed.substring(0, 64));
  });

  test("the code hash covers is_content_id's code, not only this one's", () {
    final ownOnly = bash(
      "cd lib && find . -type f -name '*.dart' -print0 | LC_ALL=C sort -z | "
      'xargs -0 shasum -a 256 | shasum -a 256',
      Directory.current,
    );
    expect(Logbook.ownHash()!.hex, isNot(ownOnly.substring(0, 64)));
  });

  for (final package in [
    'is_driver_version_check',
    'is_logbook_format',
    'is_unix_socket_user_check',
  ]) {
    test("the code hash covers $package's code", () {
      final command = readmeBlock('`dart pub get`:');
      final without = command.replaceFirst(RegExp(' $package(?=[ ;])'), '');
      expect(without, isNot(command));
      final printed = bash(without, Directory.current);
      expect(Logbook.ownHash()!.hex, isNot(printed.substring(0, 64)));
    });
  }

  group('a build', () {
    late Directory build;
    late String define;

    /// test/open_compiled.dart compiled by `dart compile <format>` with
    /// [args] into [into], or [build], as [file] or `<name>.<format>`, run
    /// on [dir]. A jit snapshot's training run, from source, opens a logbook
    /// of its own beside the build.
    String runBuilt(
      String format,
      List<String> args,
      String name, {
      Directory? into,
      String? file,
    }) {
      final out = '${(into ?? build).path}/${file ?? '$name.$format'}';
      final c = Process.runSync('dart', [
        'compile',
        format,
        ...args,
        '-o',
        out,
        'test/open_compiled.dart',
        if (format == 'jit-snapshot')
          (Directory('$out.training')..createSync()).path,
      ]);
      expect(c.exitCode, 0, reason: '${c.stdout}${c.stderr}');
      final r = format == 'exe'
          ? Process.runSync(out, [dir.path])
          : Process.runSync('dart', [out, dir.path]);
      expect(r.exitCode, 0, reason: r.stderr as String);
      return (r.stdout as String).trim();
    }

    setUpAll(() {
      build = Directory.systemTemp.createTempSync('logbook_build');
      final r = Process.runSync('dart', ['run', 'is_logbook:code_hash']);
      expect(r.exitCode, 0, reason: r.stderr as String);
      define = (r.stdout as String).trim();
    });
    tearDownAll(() => build.deleteSync(recursive: true));

    test('code_hash prints the code hash as a define', () {
      expect(define, '-Dis_logbook.code=${Logbook.ownHash()!.hex}');
    });

    /// A folder in [build] whose `.dart_tool/package_config.json` is this
    /// package's, with `is_logbook`'s root replaced by [root]. A build in it
    /// resolves packages through that file.
    Directory placedUnder(String name, String root) {
      final placed = Directory('${build.path}/$name')
        ..createSync(recursive: true);
      final config = File('.dart_tool/package_config.json')
          .readAsStringSync()
          .replaceFirstMapped(
            RegExp(r'("name": "is_logbook",\s*"rootUri": )"[^"]*"'),
            (m) => '${m[1]}"$root"',
          );
      expect(config, contains('"rootUri": "$root"'));
      File('${placed.path}/.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(config);
      return placed;
    }

    for (final format in ['exe', 'jit-snapshot', 'kernel']) {
      group('by $format', () {
        test('given the define, opens and names this code', () {
          expect(runBuilt(format, [define], 'with'), Logbook.ownHash()!.hex);
          expect(logbook.check(), isA<Intact>());
        }, timeout: const Timeout(Duration(minutes: 2)));

        test('without it, does not open', () {
          expect(runBuilt(format, [], 'without'), 'null');
        }, timeout: const Timeout(Duration(minutes: 2)));

        test('given the define, opens where the package source is gone', () {
          final gone = placedUnder('gone-$format', '${build.uri}missing/');
          expect(
            runBuilt(format, [define], 'with', into: gone),
            Logbook.ownHash()!.hex,
          );
        }, timeout: const Timeout(Duration(minutes: 2)));

        test('without it, does not open even beside the package source', () {
          final beside = placedUnder(
            'beside-$format',
            Directory.current.uri.toString(),
          );
          expect(runBuilt(format, [], 'without', into: beside), 'null');
        }, timeout: const Timeout(Duration(minutes: 2)));
      });
    }

    test('a jit snapshot named .dart, without the define, does not open '
        'beside the package source', () {
      final beside = placedUnder(
        'beside-named-dart',
        Directory.current.uri.toString(),
      );
      expect(
        runBuilt('jit-snapshot', [], 'snap', into: beside, file: 'snap.dart'),
        'null',
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a kernel list, without the define, does not open beside the '
        'package source', () {
      final beside = placedUnder(
        'beside-kernel-list',
        Directory.current.uri.toString(),
      );
      final dill = '${beside.path}/open_compiled.dill';
      final c = Process.runSync('dart', [
        '--snapshot-kind=kernel',
        '--snapshot=$dill',
        'test/open_compiled.dart',
      ]);
      expect(c.exitCode, 0, reason: '${c.stdout}${c.stderr}');
      final list = File('${beside.path}/open_compiled.list')
        ..writeAsStringSync('#@dill\n$dill\n');
      final r = Process.runSync('dart', [list.path, dir.path]);
      expect(r.exitCode, 0, reason: r.stderr as String);
      expect((r.stdout as String).trim(), 'null');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('from source with no .dart extension, measures', () {
      final beside = placedUnder(
        'beside-no-extension',
        Directory.current.uri.toString(),
      );
      final script = File('test/open_compiled.dart')
          .copySync('${beside.path}/open_compiled');
      final r = Process.runSync('dart', [script.path, dir.path]);
      expect(r.exitCode, 0, reason: r.stderr as String);
      expect((r.stdout as String).trim(), Logbook.ownHash()!.hex);
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('from source whose script is gone, does not open, given a define '
        'or not', () {
      final beside = placedUnder(
        'beside-deleted-script',
        Directory.current.uri.toString(),
      );
      final other = ObjectId.of(bytesOf('other code')).hex;
      for (final args in [
        <String>[],
        ['-Dis_logbook.code=$other'],
      ]) {
        final script = File('test/open_after_deleting_itself.dart')
            .copySync('${beside.path}/open_after_deleting_itself.dart');
        final r = Process.runSync('dart', [...args, script.path, dir.path]);
        expect(r.exitCode, 0, reason: '$args ${r.stderr}');
        expect((r.stdout as String).trim(), 'null', reason: '$args');
        expect(script.existsSync(), isFalse, reason: '$args');
      }
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('from source, still opens after its script is gone if it opened '
        'before', () {
      final beside = placedUnder(
        'beside-deleted-script',
        Directory.current.uri.toString(),
      );
      final script = File('test/open_after_deleting_itself.dart')
          .copySync('${beside.path}/open_after_deleting_itself.dart');
      final r = Process.runSync('dart', [
        script.path,
        dir.path,
        'opened-first',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), Logbook.ownHash()!.hex);
      expect(script.existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('from source, refuses a define that is not this code', () {
      final other = ObjectId.of(bytesOf('other code')).hex;
      final own = Logbook.ownHash()!.hex;
      for (final (wrong, says) in [
        ('-Dis_logbook.code=$other', 'build with -Dis_logbook.code=$own'),
        ('-Dis_logbook.code=x', 'not a code hash'),
      ]) {
        final r = Process.runSync('dart', [
          'run',
          wrong,
          'test/open_compiled.dart',
          dir.path,
        ]);
        expect(r.exitCode, isNot(0), reason: wrong);
        expect(r.stderr, contains(says), reason: wrong);
      }
    }, timeout: const Timeout(Duration(minutes: 1)));
  });

  group('objects', () {
    test('come back as they went in; added twice, one object, two entries', () {
      final id = logbook.add(bytesOf('hello'));
      expect(logbook.get(id), bytesOf('hello'));
      expect(logbook.add(bytesOf('hello')), id);
      expect(entriesBytes().length, 2 * LogbookEntry.length);
      final objects = Directory('${dir.path}/objects')
          .listSync(recursive: true);
      expect(objects.whereType<File>().length, 1);
    });

    test('that no longer hash to their name throw, until added again', () {
      final id = logbook.add(bytesOf('hello'));
      object(id).writeAsStringSync('edited');
      expect(() => logbook.get(id), throwsA(isA<CorruptObject>()));
      logbook.add(bytesOf('hello'));
      expect(logbook.get(id), bytesOf('hello'));
    });
  });

  group('one writer', () {
    test('a second open in this process throws until the first closes', () {
      expect(() => Logbook.open(dir), throwsStateError);
      logbook.close();
      Logbook.open(dir)!
        ..add(bytesOf('after'))
        ..close();
      expect(logbook.check(), isA<Intact>());
    });

    test('a folder it cannot write fails as itself, not as already open', () {
      final locked = Directory('${dir.path}/locked')..createSync();
      Process.runSync('chmod', ['555', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['755', locked.path]));
      expect(() => Logbook.open(locked), throwsA(isA<PathAccessException>()));
    });

    test('another isolate in this process cannot open it', () async {
      await expectLater(openInAnotherIsolate(dir.path), throwsStateError);
    });

    test('cannot be sent to another isolate, which would copy it', () async {
      await expectLater(codeHashInAnotherIsolate(logbook), throwsArgumentError);
    });

    test('keeps its folder when the working directory moves', () {
      final home = Directory.current;
      addTearDown(() => Directory.current = home);
      final elsewhere = Directory('${dir.path}/elsewhere')..createSync();
      Directory.current = dir;
      Directory('moved').createSync();
      final moved = Logbook.open(Directory('moved'))!;
      Directory.current = elsewhere;
      moved
        ..add(bytesOf('after the move'))
        ..close();
      expect(File('${dir.path}/moved/entries').existsSync(), isTrue);
      expect(Directory('${elsewhere.path}/moved').existsSync(), isFalse);
    });

    test('processes take turns, whatever else reads the entries', () async {
      // Reading `entries` opens and closes it, and closing any descriptor on
      // a file gives up every lock this process holds on that file.
      const n = 2000;
      final reader = await Isolate.spawn(readForever, entries().path);
      addTearDown(() => reader.kill(priority: Isolate.immediate));
      final other = await Process.start(Platform.resolvedExecutable, [
        'test/add_from_another_process.dart',
        dir.path,
        '$n',
      ]);
      final errors = other.stderr.transform(utf8.decoder).join();
      await other.stdout.transform(utf8.decoder).first;
      addAll('this', n);
      expect(await other.exitCode, 0, reason: await errors);
      reader.kill(priority: Isolate.immediate);
      final check = logbook.check();
      expect(
        check,
        isA<Intact>(),
        reason: check is Broken
            ? '${check.entries.length} broken, ${check.missing.length} '
                  'missing, ${check.torn} torn'
            : null,
      );
      expect((check as Intact).count, 2 * n);
      // Each add writes a folder out to disk before its entry, which on
      // macOS flushes the drive's cache: thousands of adds take tens of
      // seconds.
    }, timeout: const Timeout(Duration(minutes: 3)));

    test("keeps a live process's claim, and removes it once killed", () async {
      final other = await Process.start(Platform.resolvedExecutable, [
        'test/hold_open.dart',
        dir.path,
      ]);
      addTearDown(other.kill);
      await other.stdout.transform(utf8.decoder).first;
      final claim = File('${dir.path}/writer.${other.pid}');
      expect(claim.existsSync(), isTrue);
      logbook.close();
      logbook = Logbook.open(dir)!;
      expect(claim.existsSync(), isTrue, reason: 'it is still open there');
      other.kill(ProcessSignal.sigkill);
      await other.exitCode;
      expect(claim.existsSync(), isTrue, reason: 'a kill leaves it');
      logbook.close();
      logbook = Logbook.open(dir)!;
      expect(claim.existsSync(), isFalse);
    });

    test('removes a claim no process holds', () {
      final left = File('${dir.path}/writer.4000000')..createSync();
      final other = File('${dir.path}/writer.4000000.keep')..createSync();
      logbook.close();
      logbook = Logbook.open(dir)!;
      expect(left.existsSync(), isFalse);
      expect(other.existsSync(), isTrue, reason: 'not a claim');
    });

    test('closes when its claim is already gone', () {
      File('${dir.path}/writer.$pid').deleteSync();
      logbook.close();
      expect(() => logbook.add(bytesOf('late')), throwsStateError);
    });

    test('a closed logbook writes nothing', () {
      logbook.close();
      expect(() => logbook.add(bytesOf('late')), throwsStateError);
      expect(entries().existsSync(), isFalse);
      // Opening made objects/ and its folders; nothing was kept in them.
      expect(
        Directory('${dir.path}/objects')
            .listSync(recursive: true)
            .whereType<File>(),
        isEmpty,
      );
    });
  });

  group('the logbook', () {
    test('holds one 96-byte entry per call: before, code, object', () {
      final id = logbook.add(bytesOf('one'));
      expect(entriesBytes().length, 96);
      final entry = LogbookEntry.parse(entriesBytes())!;
      expect(entry.previous, EntryHash.origin);
      expect(entry.code, logbook.codeHash);
      expect(entry.object, id);
    });

    test('approved holds the first word of each line of approved', () {
      expect(logbook.approved(), isEmpty);
      final other = FileSetId.parse(ObjectId.of(bytesOf('another')).hex)!;
      File('${dir.path}/approved').writeAsStringSync(
        '${logbook.codeHash.hex}  -\n\n  ${other.hex} checked 5 Nov\nnot a hash\n',
      );
      expect(logbook.approved(), {logbook.codeHash, other});
    });

    test('approved reads past bytes that are not UTF-8', () {
      File('${dir.path}/approved').writeAsBytesSync([
        ...utf8.encode('${logbook.codeHash.hex}  checked by '),
        0xff,
        0x0a,
      ]);
      expect(logbook.approved(), {logbook.codeHash});
    });

    test('an approval writes nothing, and covers what was already written', () {
      logbook.add(bytesOf('same'));
      File('${dir.path}/approved')
          .writeAsStringSync('${logbook.codeHash.hex}  -\n');
      logbook.add(bytesOf('same'));
      final bytes = entriesBytes();
      // Added before and after the approval, the two entries differ only in
      // the entry each names before it.
      expect(
        Uint8List.sublistView(bytes, 32, 96),
        Uint8List.sublistView(bytes, 96 + 32, 96 * 2),
      );
      final first = LogbookEntry.parse(Uint8List.sublistView(bytes, 0, 96))!;
      expect(logbook.approved(), contains(first.code));
    });

    test('is NoLogbook before anything is written, Intact when empty', () {
      expect(logbook.check(), isA<NoLogbook>());
      entries().writeAsBytesSync(const []);
      final check = logbook.check() as Intact;
      expect([check.count, check.head], [0, EntryHash.origin]);
    });

    test('is Intact with the last entry as its head', () {
      addAll('step', 5);
      final bytes = entriesBytes();
      final check = logbook.check() as Intact;
      expect(check.count, 5);
      expect(
        check.head,
        EntryHash.of(Uint8List.sublistView(bytes, bytes.length - 96)),
      );
    });

    test('breaks at the entry after one that was changed', () {
      addAll('step', 5);
      entries().writeAsBytesSync(entriesBytes()..[96 * 2 + 70] ^= 1);
      final check = logbook.check() as Broken;
      expect(
        [check.entries, check.torn, check.missing],
        [
          [4],
          0,
          // The change was to entry 3's object id, which names no object.
          [3],
        ],
      );
    });

    test('names an entry whose object is gone, until its file is back', () {
      addAll('step', 3);
      final gone = LogbookEntry.parse(
        Uint8List.sublistView(entriesBytes(), 96, 96 * 2),
      )!.object;
      final copy = object(gone).readAsBytesSync();
      object(gone).deleteSync();
      final check = logbook.check() as Broken;
      expect(
        [check.entries, check.torn, check.missing],
        [
          <int>[],
          0,
          [2],
        ],
      );

      // Copied in from another copy of the logbook: no entry, since nothing
      // was added.
      object(gone).writeAsBytesSync(copy);
      expect((logbook.check() as Intact).count, 3);
    });

    test('keeps the object before the entry, so a failed add adds nothing, '
        'and adding again records the bytes once', () {
      final bytes = bytesOf('cannot be kept');
      final folder = Directory(
        '${dir.path}/objects/${ObjectId.of(bytes).hex.substring(0, 2)}',
      );
      Process.runSync('chmod', ['555', folder.path]);
      addTearDown(() => Process.runSync('chmod', ['755', folder.path]));
      expect(() => logbook.add(bytes), throwsA(isA<FileSystemException>()));
      expect(entries().existsSync() ? entriesBytes() : <int>[], isEmpty);
      Process.runSync('chmod', ['755', folder.path]);
      final id = logbook.add(bytes);
      expect((logbook.check() as Intact).count, 1);
      expect(logbook.get(id), bytes);
    });

    group('writes out to disk', () {
      /// Each file or folder written out, with whether the object being
      /// added was in its file and how long `entries` was when it was.
      late List<({String path, bool kept, int entries})> synced;
      late Directory into;
      late File adding;

      File entriesOf(Directory d) => File('${d.path}/entries');

      void Function(FileSystemEntity) recordingInto(Directory d) =>
          (entity) => synced.add((
            path: entity.path,
            kept: adding.existsSync(),
            entries: entriesOf(d).existsSync() ? entriesOf(d).lengthSync() : 0,
          ));

      setUp(() {
        synced = [];
        into = Directory('${dir.path}-synced')..createSync();
        adding = File('${into.path}/none');
        addTearDown(() {
          if (into.existsSync()) into.deleteSync(recursive: true);
        });
      });

      String prefixOf(Uint8List bytes) =>
          '${into.path}/objects/${ObjectId.of(bytes).hex.substring(0, 2)}';

      /// Adds [bytes] through [writing], watching for their object's file.
      void add(Logbook writing, Uint8List bytes) {
        adding = File(
          '${prefixOf(bytes)}/${ObjectId.of(bytes).hex.substring(2)}',
        );
        writing.add(bytes);
      }

      test('on opening, every folder an add files into, and the folders that '
          'name them, even ones an earlier process made', () {
        final writing = Logbook.open(into, syncToDisk: recordingInto(into))!;
        writing.close();
        expect(
          Directory('${into.path}/objects').listSync().length,
          256,
          reason: 'objects/00 to objects/ff',
        );
        expect(synced.map((s) => s.path), ['${into.path}/objects', into.path]);
        synced.clear();
        // Already there: written out again, in case an earlier process made
        // them and was cut off before writing them out.
        Logbook.open(into, syncToDisk: recordingInto(into))!.close();
        // The logbook's parent is never opened: it may not be readable.
        expect(synced.map((s) => s.path), ['${into.path}/objects', into.path]);
      });

      test('on adding, the object\'s folder before the entry, and the entry '
          'before it returns', () {
        final writing = Logbook.open(into, syncToDisk: recordingInto(into))!;
        addTearDown(writing.close);
        synced.clear();
        final a = bytesOf('a');
        add(writing, a);
        expect(synced, [
          (path: '${adding.path}.$pid.tmp', kept: false, entries: 0),
          (path: prefixOf(a), kept: true, entries: 0),
          // Before the first entry, the folder naming `entries`.
          (path: into.path, kept: true, entries: 0),
          (
            path: entriesOf(into).path,
            kept: true,
            entries: LogbookEntry.length,
          ),
        ]);
        // The same bytes again: already kept, the file and its folder
        // written out anyway, before the second entry.
        synced.clear();
        add(writing, a);
        expect(synced, [
          (path: adding.path, kept: true, entries: LogbookEntry.length),
          (path: prefixOf(a), kept: true, entries: LogbookEntry.length),
          (
            path: entriesOf(into).path,
            kept: true,
            entries: 2 * LogbookEntry.length,
          ),
        ]);
      });

      test('the folder naming an empty `entries` an add left behind is '
          'written out before the first entry', () {
        final writing = Logbook.open(into, syncToDisk: recordingInto(into))!;
        addTearDown(writing.close);
        entriesOf(into).createSync();
        synced.clear();
        add(writing, bytesOf('c'));
        expect(synced[2], (path: into.path, kept: true, entries: 0));
      });

      test('a sync that fails before the entry is written adds nothing', () {
        for (final (failing, name) in [
          ('objects/', 'objects'),
          ('first entry', 'first-entry'),
        ]) {
          final d = Directory('${into.path}-$name')..createSync();
          addTearDown(() => d.deleteSync(recursive: true));
          var opened = false;
          final writing = Logbook.open(
            d,
            syncToDisk: (entity) {
              final failsHere = failing == 'first entry'
                  ? entity.path == d.path
                  : entity.path.contains('/objects/');
              if (opened && failsHere) {
                throw FileSystemException('cannot write out', entity.path);
              }
            },
          )!;
          addTearDown(writing.close);
          opened = true;
          expect(
            () => writing.add(bytesOf('b')),
            throwsA(isA<FileSystemException>()),
            reason: failing,
          );
          expect(
            !entriesOf(d).existsSync() || entriesOf(d).lengthSync() == 0,
            isTrue,
            reason: failing,
          );
        }
      });
    });

    test('an entry that cannot be written out is taken back off', () {
      final d = Directory('${dir.path}-taken-back')..createSync();
      addTearDown(() => d.deleteSync(recursive: true));
      // The length of `entries` at each time it is written out.
      final entriesSynced = <int>[];
      var failNextEntries = false;
      final writing = Logbook.open(
        d,
        syncToDisk: (entity) {
          if (!entity.path.endsWith('/entries')) return;
          entriesSynced.add(File(entity.path).lengthSync());
          if (failNextEntries) {
            failNextEntries = false;
            throw FileSystemException('cannot write out', entity.path);
          }
        },
      )!;
      addTearDown(writing.close);
      writing.add(bytesOf('first'));
      final before = File('${d.path}/entries').lengthSync();
      entriesSynced.clear();
      failNextEntries = true;
      expect(
        () => writing.add(bytesOf('second')),
        throwsA(isA<FileSystemException>()),
      );
      expect(File('${d.path}/entries').lengthSync(), before);
      // Written out with the entry, which failed, then again once it was
      // taken back off.
      expect(entriesSynced, [before + LogbookEntry.length, before]);
      writing.add(bytesOf('second'));
      expect((writing.check() as Intact).count, 2);
    });

    test('an entry neither written out nor taken back closes the logbook, '
        'and opening it again writes `entries` out first', () {
      final d = Directory('${dir.path}-closed')..createSync();
      addTearDown(() => d.deleteSync(recursive: true));
      var failEntries = false;
      final writing = Logbook.open(
        d,
        syncToDisk: (entity) {
          if (failEntries && entity.path.endsWith('/entries')) {
            throw FileSystemException('cannot write out', entity.path);
          }
        },
      )!;
      writing.add(bytesOf('first'));
      failEntries = true;
      expect(() => writing.add(bytesOf('second')), throwsStateError);
      // Closed, even once the disk would take writes again.
      failEntries = false;
      expect(() => writing.add(bytesOf('third')), throwsStateError);
      writing.close();
      final synced = <String>[];
      Logbook.open(d, syncToDisk: (e) => synced.add(e.path))!.close();
      expect(synced, contains('${d.path}/entries'));
    });

    test('a temporary file whose write-out fails is removed', () {
      final d = Directory('${dir.path}-tmp')..createSync();
      addTearDown(() => d.deleteSync(recursive: true));
      final writing = Logbook.open(
        d,
        syncToDisk: (entity) {
          if (entity.path.endsWith('.tmp')) {
            throw FileSystemException('cannot write out', entity.path);
          }
        },
      )!;
      addTearDown(writing.close);
      expect(
        () => writing.add(bytesOf('kept nowhere')),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        Directory('${d.path}/objects')
            .listSync(recursive: true)
            .whereType<File>(),
        isEmpty,
      );
    });

    test('opens only a folder that is already there, and makes nothing '
        'outside it', () {
      final absent = Directory('${dir.path}-absent/log');
      expect(
        () => Logbook.open(absent),
        throwsA(
          isA<FileSystemException>().having((e) => e.path, 'path', absent.path),
        ),
      );
      expect(Directory('${dir.path}-absent').existsSync(), isFalse);
    });

    test('writes out a reused object\'s file, which may have been copied in '
        'and not be on disk', () {
      final d = Directory('${dir.path}-reused')..createSync();
      addTearDown(() => d.deleteSync(recursive: true));
      final synced = <String>[];
      final writing = Logbook.open(d, syncToDisk: (e) => synced.add(e.path))!;
      addTearDown(writing.close);
      final bytes = bytesOf('copied in');
      final hex = ObjectId.of(bytes).hex;
      final copied = File(
        '${d.path}/objects/${hex.substring(0, 2)}/${hex.substring(2)}',
      )..writeAsBytesSync(bytes);
      synced.clear();
      writing.add(bytes);
      expect(synced.first, copied.path);
    });

    test('opens a logbook whose parent its user may enter but not read', () {
      final outer = Directory('${dir.path}-outer')..createSync();
      addTearDown(() {
        Process.runSync('chmod', ['700', outer.path]);
        outer.deleteSync(recursive: true);
      });
      final inner = Directory('${outer.path}/logbook')..createSync();
      Logbook.open(inner)!.close();
      Process.runSync('chmod', ['300', outer.path]);
      final reopened = Logbook.open(inner)!;
      addTearDown(reopened.close);
      reopened.add(bytesOf('still writes'));
      expect((reopened.check() as Intact).count, 1);
    });

    test('writes a real file and folder out to disk, and names the error for '
        'one that is not there', () {
      logbook.add(bytesOf('on disk'));
      syncToDisk(dir);
      syncToDisk(entries());
      // The errno is read after the call that failed, so it is only checked
      // to be one; that the call failed is what is certain.
      expect(
        () => syncToDisk(Directory('${dir.path}/not-here')),
        throwsA(
          isA<FileSystemException>()
              .having((e) => e.path, 'path', '${dir.path}/not-here')
              .having((e) => e.osError, 'osError', isNotNull),
        ),
      );
    });

    test('still chains with entries cut from the end; only the head tells', () {
      addAll('step', 5);
      final head = (logbook.check() as Intact).head;
      entries().writeAsBytesSync(entriesBytes().sublist(0, 96 * 3));
      final check = logbook.check() as Intact;
      expect(check.count, 3);
      expect(check.head, isNot(head));
    });

    test('reports a torn tail, and the next add cuts it off', () {
      addAll('before', 3);
      entries().writeAsBytesSync(entriesBytes().sublist(0, 96 * 2 + 50));
      final check = logbook.check() as Broken;
      expect(
        [check.entries, check.torn, check.missing],
        [<int>[], 50, <int>[]],
      );

      // The torn entry's add never returned, and its object comes after it,
      // so cutting it loses nothing that was recorded.
      addAll('after', 3);
      expect((logbook.check() as Intact).count, 5);
      expect(entriesBytes().length, 96 * 5);
    });

    test("the README's bash finds what check() finds", () {
      final script = readmeBlock('directory, in bash:');
      addAll('step', 5);
      expect(
        bash(script, dir).trim(),
        '5 entries, head ${(logbook.check() as Intact).head.hex}',
      );

      entries().writeAsBytesSync(entriesBytes()..[96 + 70] ^= 1);
      final check = logbook.check() as Broken;
      expect(bashFinds(script, dir), [check.entries, check.missing, 0]);
      expect(
        [check.entries, check.missing],
        [
          [3],
          [2],
        ],
      );
    });

    test("the README's bash says when there is no logbook, or no xxd", () {
      final script = readmeBlock('directory, in bash:');
      expect(logbook.check(), isA<NoLogbook>());
      expect(bash(script, dir).trim(), 'no logbook here');
      addAll('step', 1);
      final noTools = Directory('${dir.path}/no-tools')..createSync();
      expect(
        bash('PATH=${noTools.path}\n$script', dir).trim(),
        'this needs xxd',
      );
    });

    test("the README's bash finds what check() finds at a torn entry", () {
      final script = readmeBlock('directory, in bash:');
      addAll('before', 3);
      entries().writeAsBytesSync(entriesBytes().sublist(0, 96 * 2 + 50));
      final check = logbook.check() as Broken;
      expect(bashFinds(script, dir), [check.entries, check.missing, 50]);

      addAll('after', 2);
      expect(
        bash(script, dir).trim(),
        '4 entries, head ${(logbook.check() as Intact).head.hex}',
      );
    });
  });
}

/// What the README's bash [script] finds: the entries it says are broken,
/// those it says have no object, as [Broken.entries] and [Broken.missing]
/// number them, and the bytes after the last whole entry ([Broken.torn]).
List<Object> bashFinds(String script, Directory dir) {
  final printed = bash(script, dir);
  List<int> numbered(String says) =>
      RegExp('entry (\\d+)$says')
          .allMatches(printed)
          .map((m) => int.parse(m[1]!))
          .toList();
  final torn = RegExp(r'(\d+) bytes after the last whole entry')
      .firstMatch(printed);
  return [
    numbered(' is broken'),
    numbered("'s object is missing"),
    torn == null ? 0 : int.parse(torn[1]!),
  ];
}
