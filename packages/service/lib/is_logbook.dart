/// A logbook: an add-only record of bytes. Each entry is chained to the
/// entry before it and names the bytes and the hash of the code that wrote
/// it. It keeps two things in one directory and only ever adds to them.
///
/// OBJECTS, `objects/<2>/<62>`: bytes named by their sha256 ([ObjectId]),
/// kept whole, written when that name is absent or no longer holds them, and
/// checked against it whenever they are read. The same bytes are the same
/// object whichever logbook wrote them, so two logbooks merge by copying
/// each other's objects in, and an object missing or damaged here is
/// restored by copying its file in from another copy of the logbook.
///
/// THE ENTRIES, `entries`: one for each [Logbook.add], even of bytes already
/// kept, each added only once its object is kept and on disk. An entry says nothing of what the
/// bytes are; that is for whoever adds them to write into them. An entry is
/// three names, 96 bytes ([LogbookEntry]): the entry before it, the code
/// that wrote it ([Logbook.codeHash]) and the object. An entry that is
/// changed or removed breaks the chain at the entry after it, and an entry
/// whose object
/// is not here is named too ([Logbook.check]). The chain is a checksum
/// against damage and drift, not proof against someone set on editing it:
/// entries cut from the end leave a shorter logbook that still chains, and
/// sha256 has no secret, so whoever can write the file can recompute it.
/// Whatever can write this directory, this package's code or `approved` can
/// change what the logbook says, and the chain cannot tell. A logbook whose
/// code is reloaded in place keeps the [Logbook.codeHash] it opened with.
///
/// ONE WRITER: [Logbook.open] claims the directory for its process by
/// creating `writer.<pid>` there only if it is absent, so no second logbook
/// in the same process, in any isolate, can open it until [Logbook.close].
/// It holds a lock on that file while open, so a claim left by a process
/// that ended without closing, which no lock holds, is deleted when a
/// logbook in another process next opens the directory.
/// Nor can a logbook be sent to another isolate: sending copies it, and the
/// copy would write with no claim of its own. Dart has no append that cannot
/// overwrite, and two writers in one process would write over each other's
/// entries. Processes take turns at each entry
/// through a lock on `lock`, a file nothing else has a reason to open:
/// closing any descriptor on a file gives up every lock its process holds
/// on that file, so a lock on `entries` would end whenever anything in the
/// process read them.
///
/// THE CODE HASH is the [FileSetId] of the `lib/` files of this package and
/// of the `checked_json`, `is_content_id`, `is_driver_version_check`,
/// `is_logbook_vocabulary` and `is_unix_socket_user_check` it runs with, each path under its
/// package's name: the sha256 of what `shasum -a 256` prints for them, so
/// the person can compute it without running this code (the README's
/// "Checking it" gives the command). `checked_json` is in it because it
/// reads the JSON bodies that say who may write to a trajectory and which
/// trajectories and missions have closed, `is_content_id` because it
/// makes every name the logbook writes, `is_logbook_vocabulary` because it lays
/// out every entry's bytes, and `is_unix_socket_user_check` and
/// `is_driver_version_check` because they decide who the service lets
/// write: the user, and for a driver's user its unit, version and take. A
/// new version of any of them changes the hash, so the person sees it,
/// whichever version an app resolves.
///
/// A compiled build has no `lib/` of its own to hash, and never hashes one
/// it finds on disk, so it is given the hash when it is compiled, by `dart run is_logbook:code_hash`, from the source the
/// compiler reads (the README gives the build line). The binary cannot prove that hash is its own: whoever builds it chooses
/// what goes in, as whoever edits `lib/` chooses what [Logbook.ownHash]
/// returns. What it rules out is the mistake: a build without it does not
/// open, and a run from source refuses a hash that is not its code.
///
/// The hashes they approve go in the `approved` file beside the entries, and
/// whether an entry came from code they checked is read from it whenever
/// the logbook is read ([Logbook.approved]), never written into the entry.
/// The logbook reads that file and never writes it.
///
/// It imports `dart:convert`, `dart:io`, `dart:typed_data`, this package's
/// `src/sync_to_disk.dart`, which writes a file or folder out to disk through
/// the C library (`dart:ffi`: `fsync` on Linux, `F_FULLFSYNC` on macOS)
/// and is exported ([syncToDisk]) for programs that write their own files
/// out the same way,
/// this package's `code_hash.dart`, which works out a code hash for any program
/// ([codeHash], [CodeFolder]) and is exported for programs that name their
/// own code the same way, and `is_logbook_vocabulary`, which holds the entry's bytes ([LogbookEntry],
/// [EntryHash]) and re-exports `is_content_id`, which holds the sha256 every
/// name is made with, [ObjectId] and [FileSetId]. An import added here
/// changes the hash like any other edit, so the person sees it.
///
/// Everything is synchronous: when [Logbook.add] returns, its bytes, the
/// folder naming them and its entry have been written out to disk, in that
/// order, so they outlast this process crashing and a power cut, and one
/// write must not interleave with another. Opening writes out every folder
/// an add files into; the logbook's folder itself must already be there.
/// [Logbook.check] reports what was lost all the same.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';

import 'code_hash.dart' as code_hash;
import 'code_hash.dart' show CodeFolder, measuredCodeHash;
import 'src/sync_to_disk.dart';

export 'code_hash.dart';
export 'src/sync_to_disk.dart' show syncToDisk;

/// What [Logbook.check] found.
sealed class LogbookCheck {
  const LogbookCheck();
}

/// There is no logbook: nothing was written here, or it was removed.
final class NoLogbook extends LogbookCheck {
  const NoLogbook();
}

/// Every one of [count] entries names the entry before it, and an object
/// that is here. [head] is the last entry's hash ([EntryHash.origin] when
/// there are none). Entries cut from the end leave a logbook that is still
/// intact.
final class Intact extends LogbookCheck {
  const Intact(this.count, this.head);
  final int count;
  final EntryHash head;
}

/// The [entries], numbered from 1, that do not name the entry before them:
/// all of them, since checking goes on past a break, each entry against the
/// bytes before it as they are. [torn] counts the bytes after the last whole
/// entry, left by a write a crash cut short, which the next [Logbook.add]
/// cuts off. [missing] numbers the entries whose object is not in
/// `objects/`: an object removed since, or a power cut in a logbook written
/// before 0.8.0, which added entries before their objects. Copying the
/// object's file in from another copy of the logbook restores it.
final class Broken extends LogbookCheck {
  const Broken(this.entries, this.torn, this.missing);
  final List<int> entries;
  final int torn;
  final List<int> missing;
}

/// Stored bytes that no longer hash to their name: torn, edited or damaged.
/// [Logbook.get] throws it; the next [Logbook.add] of the bytes the name
/// stands for writes them back, as does copying the object's file in from
/// another copy of the logbook.
final class CorruptObject implements Exception {
  const CorruptObject(this.id);
  final ObjectId id;

  @override
  String toString() => 'CorruptObject: ${id.hex} does not hash to its name';
}

/// No longer thrown. [Logbook.add] keeps the bytes before it adds their
/// entry, so an add that cannot keep them adds nothing and throws the
/// [FileSystemException] itself.
@Deprecated('Logbook.add no longer throws it: it keeps the bytes first')
final class ObjectNotKept extends FileSystemException {
  ObjectNotKept(this.id, FileSystemException cause)
    : super(
        'the entry for ${id.hex} is in, but its object was not kept: '
        '${cause.message}',
        cause.path,
        cause.osError,
      );
  final ObjectId id;
}

@pragma('vm:isolate-unsendable')
final class Logbook {
  Logbook._(
    this.dir,
    this.codeHash,
    this._writer,
    this._claim,
    this._syncToDisk,
  );

  /// Holds `objects/`, `entries`, `approved`, `lock` and, while a logbook has
  /// it open, `writer.<pid>`.
  final Directory dir;

  /// The hash of this package's code: computed from its source when the
  /// logbook opened, or, in a compiled build, the one it was given
  /// ([builtDefine]). Every entry it adds names it.
  final FileSetId codeHash;

  /// The name of the define that gives a compiled build its code hash,
  /// which `dart run is_logbook:code_hash` prints in full.
  static const builtDefine = 'is_logbook.code';

  static const _built = String.fromEnvironment(builtDefine);

  /// The folders this package's code hash covers.
  static final _ownFolders = [
    for (final package in const [
      'checked_json',
      'is_content_id',
      'is_driver_version_check',
      'is_logbook',
      'is_logbook_vocabulary',
      'is_unix_socket_user_check',
    ])
      CodeFolder.lib(package),
  ];

  /// This logbook's claim on [dir], deleted by [close], and the lock on it
  /// that tells this process is alive.
  final File _writer;
  final RandomAccessFile _claim;
  var _open = true;

  /// Writes a file or a folder out to disk ([syncToDisk] by default).
  final void Function(FileSystemEntity entity) _syncToDisk;

  /// A logbook writing into [dir], which it claims for this process until
  /// [close] (see the library comment). [dir] must already be there: opening
  /// throws a [FileSystemException] when it is not, and never makes it.
  /// Throws a [StateError] when [dir] is already claimed by this process; any other failure to claim it, such as
  /// a folder it cannot write, throws as itself. Null when this package
  /// cannot name its own code the way the library comment does: from its
  /// source ([ownHash]), or in a compiled build from [builtDefine]. Every
  /// entry names the code that wrote it, and a logbook that cannot name its
  /// code writes none. Throws a [StateError] when [builtDefine] is not a
  /// code hash, or, run from source, is not this code's. A relative [dir] is
  /// resolved when it opens, so the logbook stays where it is when the
  /// working directory moves. [syncToDisk] writes a file or a folder out to
  /// disk ([syncToDisk] from this package by default): opening writes out
  /// every folder [add] files into, and [add] writes out what it keeps
  /// before the entry naming it, and the entry before it returns.
  static Logbook? open(
    Directory dir, {
    void Function(FileSystemEntity entity) syncToDisk = syncToDisk,
  }) {
    final codeHash = code_hash.codeHash(
      folders: _ownFolders,
      define: builtDefine,
      built: _built,
    );
    if (codeHash == null) return null;
    dir = dir.absolute;
    _makeFolders(dir, syncToDisk);
    _sweep(dir);
    final writer = File('${dir.path}/writer.$pid');
    while (true) {
      try {
        writer.createSync(exclusive: true);
      } on PathExistsException {
        throw StateError(
          '${dir.path} is already open in this process. If no logbook here '
          'has it open, a crashed process with the same id left '
          '${writer.path}; delete it.',
        );
      }
      final claim = writer.openSync(mode: FileMode.append);
      claim.lockSync(FileLock.blockingExclusive);
      if (writer.existsSync()) {
        return Logbook._(dir, codeHash, writer, claim, syncToDisk);
      }
      // Another process's [_sweep] took it, unlocked, for a dead process's
      // and deleted it before this lock: claim it again.
      claim.closeSync();
    }
  }

  /// Makes `objects/` and its 256 folders inside [dir], and writes out to
  /// disk the two folders that name them, `objects/` and [dir], on every
  /// open, whether this open made what is in them or an earlier process
  /// did: an [add] files into folders already on disk and never makes one.
  /// [dir] itself must already be there, made and written out by whoever
  /// set up the logbook, since only the folder holding it can say its name
  /// and that folder is not the logbook's to open.
  static void _makeFolders(
    Directory dir,
    void Function(FileSystemEntity entity) syncToDisk,
  ) {
    if (!dir.existsSync()) {
      throw FileSystemException(
        'a logbook opens in a folder that is already there; make it, and '
        'write its parent out to disk, before opening it',
        dir.path,
      );
    }
    final objects = Directory('${dir.path}/objects')..createSync();
    for (var i = 0; i < 256; i++) {
      Directory('${objects.path}/${i.toRadixString(16).padLeft(2, '0')}')
          .createSync();
    }
    syncToDisk(objects);
    syncToDisk(dir);
    // Every entry here, from any earlier process, is on disk before this
    // one adds or answers anything.
    final entries = File('${dir.path}/entries');
    if (entries.existsSync()) syncToDisk(entries);
  }

  /// Deletes the claims of processes that ended without closing: a claim
  /// whose lock nothing holds. It deletes while it holds the lock, so a
  /// process that has just created its claim finds it gone once it locks.
  /// Never this process's own claim, since closing any descriptor on a file
  /// gives up every lock this process holds on it.
  static void _sweep(Directory dir) {
    for (final file in dir.listSync().whereType<File>()) {
      final name = file.uri.pathSegments.last;
      if (!_claimName.hasMatch(name) || name == 'writer.$pid') continue;
      final RandomAccessFile open;
      try {
        open = file.openSync();
      } on FileSystemException {
        continue;
      }
      try {
        open.lockSync(FileLock.shared);
        file.deleteSync();
      } on FileSystemException {
        // Locked by a process that has it open, or already gone.
      } finally {
        open.closeSync();
      }
    }
  }

  static final _claimName = RegExp(r'^writer\.\d+$');

  /// Gives up this logbook's claim on [dir], so another logbook in this
  /// process can open it. This logbook writes nothing after.
  void close() {
    if (!_open) return;
    _open = false;
    try {
      _writer.deleteSync();
    } on PathNotFoundException {
      // Already given up: someone deleted it.
    }
    _claim.closeSync();
  }

  /// The hash of this package's `lib/`, `checked_json`'s, `is_content_id`'s,
  /// `is_driver_version_check`'s, `is_logbook_vocabulary`'s and
  /// `is_unix_socket_user_check`'s, as the library
  /// comment computes it, from the source on disk now
  /// ([measuredCodeHash], which says when it is null).
  static FileSetId? ownHash() => measuredCodeHash(_ownFolders);

  /// The code hashes the person has approved: the first word of each line
  /// of `approved`, so the line `shasum` prints (`<hash>  -`) goes in as it
  /// is, and the rest of a line is theirs, in whatever bytes. Read each time
  /// it is asked: an entry came from code they checked when its
  /// [LogbookEntry.code] is here.
  Set<FileSetId> approved() {
    final file = File('${dir.path}/approved');
    if (!file.existsSync()) return const {};
    return {
      for (final line in file.readAsLinesSync(
        encoding: const Utf8Codec(allowMalformed: true),
      ))
        ?FileSetId.parse(line.trim().split(RegExp(r'\s+')).first),
    };
  }

  File _object(ObjectId id) => File(
    '${dir.path}/objects/${id.hex.substring(0, 2)}/${id.hex.substring(2)}',
  );

  /// Keeps [bytes], adds an entry naming them, and returns their id. Every
  /// call adds an entry, so the same bytes added twice have two entries. The
  /// object is kept and its folder written out to disk before the entry goes
  /// in, and the entry is written out before this returns: an add cut off
  /// by a crash or a power cut leaves at most bytes no entry names, which
  /// nothing reads, never an entry naming an object that is not here.
  ///
  /// Throws the [FileSystemException] that stopped it, having added nothing:
  /// an entry written but not written out to disk is taken back off, and
  /// the shorter `entries` written out, before the exception leaves, so
  /// adding again records the bytes once. A take-back that fails too closes
  /// this logbook and throws a [StateError]: it adds nothing more, so
  /// nothing goes on to read that entry as in, and opening it again writes
  /// `entries` out before anything else. Only that, or a process killed
  /// between writing an entry and taking it back, leaves one in that no add
  /// answered for; its bytes are on disk.
  ObjectId add(Uint8List bytes) => _add(bytes).object;

  /// Adds as [add] does, and returns the hash of the entry it wrote, which a
  /// later entry's bytes can name.
  EntryHash addEntry(Uint8List bytes) => _add(bytes).entry;

  /// Keeps [bytes] again, adding no entry, for an entry that names them but
  /// whose object is missing or no longer holds them. Safe to repeat, since
  /// an object is named by its bytes. False, keeping nothing, when no entry
  /// names them, so no one can keep bytes here through it that no entry
  /// names.
  bool keep(Uint8List bytes) {
    if (!_open) throw StateError('this logbook is closed');
    final id = ObjectId.of(bytes);
    final file = File('${dir.path}/entries');
    if (!file.existsSync()) return false;
    final raw = file.readAsBytesSync();
    for (var at = 0; at + LogbookEntry.length <= raw.length;) {
      final entry = Uint8List.sublistView(raw, at, at += LogbookEntry.length);
      if (LogbookEntry.parse(entry)?.object == id) {
        _keep(id, bytes);
        return true;
      }
    }
    return false;
  }

  ({ObjectId object, EntryHash entry}) _add(Uint8List bytes) {
    if (!_open) throw StateError('this logbook is closed');
    final id = ObjectId.of(bytes);
    // Kept, and on disk, before the entry naming it: an add that fails or
    // is cut off leaves at most an object no entry names, never an entry
    // whose object is missing.
    _keep(id, bytes);
    return (object: id, entry: _enter(id));
  }

  /// Writes [bytes] as [id] when that name is absent or no longer holds them.
  /// The temporary file is named for this process, which no other logbook
  /// shares. Then writes the object's folder out to disk, whether or not it
  /// wrote the bytes: an object found here may be one an add left before it
  /// was cut off, renamed in but not yet on disk. The folder itself was
  /// made, and written out, when the logbook opened.
  void _keep(ObjectId id, Uint8List bytes) {
    final file = _object(id);
    if (file.existsSync() && ObjectId.of(file.readAsBytesSync()) == id) {
      // Bytes found here, copied in perhaps, are not known to be on disk.
      _syncToDisk(file);
    } else {
      final tmp = File('${file.path}.$pid.tmp');
      try {
        // Flushed through the handle that wrote it, which is where a write
        // error is reported, then written out in full: on macOS a flush
        // stops at the drive's cache.
        tmp.writeAsBytesSync(bytes, flush: true);
        _syncToDisk(tmp);
        tmp.renameSync(file.path);
      } on Object {
        // A temporary file nothing will read: removed when it can be, and
        // the failure that stopped the add is the one thrown.
        try {
          if (tmp.existsSync()) tmp.deleteSync();
        } on FileSystemException {
          // Left for the next add of these bytes from this process.
        }
        rethrow;
      }
    }
    _syncToDisk(file.parent);
  }

  /// The bytes named [id], or null when they are not here. Throws
  /// [CorruptObject] when they no longer hash to [id].
  Uint8List? get(ObjectId id) {
    final file = _object(id);
    if (!file.existsSync()) return null;
    final bytes = file.readAsBytesSync();
    if (ObjectId.of(bytes) != id) throw CorruptObject(id);
    return bytes;
  }

  EntryHash _enter(ObjectId object) {
    // Locked, so another process writing here chains from this entry rather
    // than from the same one. Closing `lock` releases it.
    final lock = File('${dir.path}/lock').openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.blockingExclusive);
      final f = File('${dir.path}/entries').openSync(mode: FileMode.append);
      try {
        final previous = _lastEntry(f);
        // Before the first entry, the folder naming `entries` is written out,
        // whichever add created the file: a failure there adds nothing.
        if (previous == EntryHash.origin) _syncToDisk(dir);
        final entry = LogbookEntry(previous, codeHash, object).encode();
        final length = f.lengthSync();
        f.setPositionSync(length);
        try {
          f.writeFromSync(entry);
          // Flushed through the handle that wrote it, where a write error is
          // reported, then written out in full before the add returns: on
          // macOS a flush stops at the drive's cache.
          f.flushSync();
          _syncToDisk(File('${dir.path}/entries'));
        } on Object {
          // An entry not on disk is taken back off, and the shorter file
          // written out, so a failed add adds nothing anyone could read, and
          // acknowledge, as in, even after a power cut.
          try {
            f
              ..truncateSync(length)
              ..flushSync();
            _syncToDisk(File('${dir.path}/entries'));
          } on Object catch (e) {
            // An entry neither on disk nor taken back: this logbook is
            // closed and writes no more, so nothing goes on to read it as in.
            // Opening it again writes `entries` out before anything else.
            close();
            throw StateError(
              'an entry could not be written out ($e) nor taken back; '
              'open the logbook again',
            );
          }
          rethrow;
        }
        return EntryHash.of(entry);
      } finally {
        f.closeSync();
      }
    } finally {
      lock.closeSync();
    }
  }

  /// The hash of [f]'s last entry. A tail shorter than an entry was torn by
  /// a crash, in an add that never returned: it is cut off, losing nothing
  /// recorded, and leaving its object, if kept, as bytes no entry names.
  /// Only a crash leaves one, since writers take turns through `lock`.
  EntryHash _lastEntry(RandomAccessFile f) {
    var length = f.lengthSync();
    final torn = length % LogbookEntry.length;
    if (torn != 0) {
      length -= torn;
      f.truncateSync(length);
    }
    if (length == 0) return EntryHash.origin;
    f.setPositionSync(length - LogbookEntry.length);
    return EntryHash.of(f.readSync(LogbookEntry.length));
  }

  /// Every entry checked against the one before it, and for whether the
  /// object it names is here. Not whether that object still holds its bytes:
  /// that reads every byte ever added, and [get] checks it on each read.
  LogbookCheck check() {
    final file = File('${dir.path}/entries');
    if (!file.existsSync()) return const NoLogbook();
    final bytes = file.readAsBytesSync();
    final broken = <int>[];
    final missing = <int>[];
    final here = <ObjectId, bool>{};
    var previous = EntryHash.origin;
    var at = 0;
    for (
      ;
      at + LogbookEntry.length <= bytes.length;
      at += LogbookEntry.length
    ) {
      final n = at ~/ LogbookEntry.length + 1;
      final raw = Uint8List.sublistView(bytes, at, at + LogbookEntry.length);
      final entry = LogbookEntry.parse(raw)!;
      if (entry.previous != previous) broken.add(n);
      if (!here.putIfAbsent(
        entry.object,
        () => _object(entry.object).existsSync(),
      )) {
        missing.add(n);
      }
      previous = EntryHash.of(raw);
    }
    final torn = bytes.length - at;
    return broken.isEmpty && torn == 0 && missing.isEmpty
        ? Intact(at ~/ LogbookEntry.length, previous)
        : Broken(broken, torn, missing);
  }
}
