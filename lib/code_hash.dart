/// A program's code hash: the [FileSetId] of the `.dart` files in some
/// folders of some packages, each path listed under a prefix, so `shasum`
/// can check it without running the program (the README's "Checking it").
///
/// [codeHash] decides where the hash comes from. Run from source, it is
/// measured, and a define given as well must match it. In any build, an
/// exe, a jit snapshot or a kernel file, it is only the define: a build
/// resolves packages through whatever `.dart_tool/package_config.json` sits
/// above it now, not the source it was compiled from, so it never measures.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:is_content_id/is_content_id.dart';

/// A folder of a package whose `.dart` files a code hash covers, and the
/// prefix each file's path is listed under.
final class CodeFolder {
  const CodeFolder._(this.package, this.folder, this.prefix);

  /// [package]'s `lib/`, each path listed as `<package>/<path under lib>`.
  factory CodeFolder.lib(String package) =>
      CodeFolder._(_checkedPackage(package), 'lib', package);

  /// [folder] of [package], a path from the package's root such as `bin`,
  /// each file listed as `<package>/<folder>/<path under it>`.
  factory CodeFolder.under(String package, String folder) {
    if (!_relativeFolder.hasMatch(folder)) {
      throw ArgumentError.value(folder, 'folder', 'not a relative folder');
    }
    return CodeFolder._(_checkedPackage(package), folder, '$package/$folder');
  }

  final String package;

  /// From the package's root.
  final String folder;

  /// What each file's path under [folder] is listed after, with a `/`.
  final String prefix;

  static String _checkedPackage(String package) =>
      _packageName.hasMatch(package)
      ? package
      : throw ArgumentError.value(package, 'package', 'not a package name');

  static final _packageName = RegExp(r'^[a-z_][a-z0-9_]*$');

  /// Names joined by `/`, none of them `.` or `..`.
  static final _relativeFolder = RegExp(
    r'^(?!\.\.?(?:/|$))[A-Za-z0-9_.-]+(?:/(?!\.\.?(?:/|$))[A-Za-z0-9_.-]+)*$',
  );
}

/// True in an ahead-of-time build, such as `dart compile exe`.
const _aheadOfTime = bool.fromEnvironment('dart.vm.product');

/// How this program runs, as its script says.
enum _Run {
  /// From its source, the only run whose source on disk is the code
  /// running.
  fromSource,

  /// A build: an exe, a jit snapshot, a kernel file or list, or bytecode.
  build,

  /// Not known: the script is not a file, or could not be read. A run from
  /// source whose script was deleted after it started looks like this.
  unknown,
}

/// How this program runs, read from its script the first time it is asked
/// in this isolate and kept, so a script changed or deleted later, such as
/// by a deploy or a checkout, does not change the answer. Unknown sticks:
/// the script on disk later says less about what started than it did.
final _Run _run = _readRun();

/// How this program runs, as its script says now. From source when its
/// script is Dart source, which is UTF-8 and starts with no file magic the
/// VM runs by. A jit snapshot or kernel file is never UTF-8, and a kernel
/// list (`#@dill`) or bytecode file (`3CBD`) starts with its magic, which
/// no Dart source can. Decided by what the script holds, not its name, so
/// a snapshot named `.dart` takes the define and a source script with no
/// extension still measures. `dart test` runs a kernel file unless its
/// compiler is `source`.
_Run _readRun() {
  if (_aheadOfTime) return _Run.build;
  if (!Platform.script.isScheme('file')) return _Run.unknown;
  final RandomAccessFile script;
  try {
    script = File.fromUri(Platform.script).openSync();
  } on FileSystemException {
    return _Run.unknown;
  }
  try {
    final head = script.readSync(4096);
    if (_textMagics.any((m) => _startsWith(head, m))) return _Run.build;
    // Not the last chunk, so a character cut off at the end isn't refused.
    utf8.decoder
        .startChunkedConversion(
          StringConversionSink.fromStringSink(StringBuffer()),
        )
        .addSlice(head, 0, head.length, false);
    return _Run.fromSource;
  } on FormatException {
    return _Run.build;
  } on FileSystemException {
    return _Run.unknown;
  } finally {
    try {
      script.closeSync();
    } on FileSystemException {
      // What the script holds was already read, or its read already failed.
    }
  }
}

/// The magics of the files the VM runs that are text: a kernel list and a
/// bytecode file.
final _textMagics = [ascii.encode('#@dill\n'), ascii.encode('3CBD')];

bool _startsWith(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

/// The code hash of [folders] that a program names itself by. [built] is
/// the value of the define named [define], read by the caller as
/// `const String.fromEnvironment(define)`, since only the program being
/// compiled can read its defines.
///
/// In a build (an exe, a jit snapshot or a kernel file): the define's hash,
/// or null without one. Run from source: the [measuredCodeHash] as it was
/// the first time this isolate measured [folders], so a later call names
/// the code that started, not a checkout made since; null when it cannot be
/// measured. An isolate started with `Isolate.spawn` measures again. Null
/// when the script cannot be read, or is not a file, to tell which.
/// Throws a [StateError] when the define is not a code hash, whatever the
/// run, or, run from source, is not the measured one.
FileSetId? codeHash({
  required List<CodeFolder> folders,
  required String define,
  required String built,
}) {
  final given = built.isEmpty ? null : FileSetId.parse(built);
  if (built.isNotEmpty && given == null) {
    throw StateError('built with -D$define=$built, which is not a code hash.');
  }
  switch (_run) {
    case _Run.unknown:
      return null;
    case _Run.build:
      return given;
    case _Run.fromSource:
      break;
  }
  final measured = _measuredOnce(folders);
  if (given != null && measured != null && given != measured) {
    throw StateError(
      'built with -D$define=$built, but this code hashes to '
      '${measured.hex}; build with -D$define=${measured.hex}.',
    );
  }
  return measured;
}

/// The hash of the `.dart` files in [folders] on disk now. Null when it
/// cannot be computed the way `find` and `shasum` would: a package or
/// folder is not on disk, a file cannot be read, a folder holds a link,
/// which they would walk
/// differently, or a file's name is one `shasum` would print differently
/// from how it is written ([ListedPath.parse]).
FileSetId? measuredCodeHash(List<CodeFolder> folders) {
  final files = <ListedPath, ObjectId>{};
  for (final f in folders) {
    if (!_listFolder(f, files)) return null;
  }
  return FileSetId.of(files);
}

/// Adds the `.dart` files of [folder] to [files]. False when they cannot
/// be listed the way the README's command lists them, or one cannot be
/// read.
bool _listFolder(CodeFolder folder, Map<ListedPath, ObjectId> files) {
  final entry = Isolate.resolvePackageUriSync(
    Uri.parse('package:${folder.package}/${folder.package}.dart'),
  );
  if (entry == null || !entry.isScheme('file')) return false;
  final dir = '${File.fromUri(entry).parent.parent.path}/${folder.folder}';
  final List<FileSystemEntity> listed;
  try {
    listed = Directory(dir).listSync(recursive: true, followLinks: false);
  } on FileSystemException {
    return false;
  }
  for (final f in listed) {
    if (f is Link) return false;
    if (f is! File || !f.path.endsWith('.dart')) continue;
    final path = ListedPath.parse(
      '${folder.prefix}/${f.path.substring(dir.length + 1).replaceAll(Platform.pathSeparator, '/')}',
    );
    if (path == null) return false;
    try {
      files[path] = ObjectId.of(f.readAsBytesSync());
    } on FileSystemException {
      return false;
    }
  }
  return true;
}

/// Each list of folders' first measured hash in this isolate, by its
/// folders' prefixes joined with newlines.
final _measured = <String, FileSetId>{};

/// [measuredCodeHash] of [folders], measured only until it first succeeds
/// in this isolate.
FileSetId? _measuredOnce(List<CodeFolder> folders) {
  final key = [for (final f in folders) f.prefix].join('\n');
  if (_measured[key] case final hash?) return hash;
  final hash = measuredCodeHash(folders);
  if (hash != null) _measured[key] = hash;
  return hash;
}
