import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// Writes [entity], a file or a folder, out to disk: a file's bytes, or a
/// folder's own entries (the names of the files in it), so they outlast a
/// power cut. On Linux that is `fsync`; on macOS `fcntl(F_FULLFSYNC)`, since
/// there `fsync` stops at the drive's cache. A file system on macOS that
/// cannot do F_FULLFSYNC fails, rather than being written out less than
/// this promises. Throws a [FileSystemException] when [entity] cannot be
/// opened or written out, and an [UnsupportedError] on any other system.
/// Whether it failed is always right; the errno it names is read in a call
/// of its own after the one that failed, which the Dart VM may run code
/// between, so it can name the wrong cause.
void syncToDisk(FileSystemEntity entity) => _Libc.here.syncToDisk(entity);

/// The few C library calls a sync takes, looked up in this process.
final class _Libc {
  _Libc._(this._macOS)
    : _open = _lib.lookupFunction<_OpenC, _OpenDart>('open'),
      _fsync = _lib.lookupFunction<_FdC, _FdDart>('fsync'),
      _close = _lib.lookupFunction<_FdC, _FdDart>('close'),
      _fcntl = _lib.lookupFunction<_FcntlC, _FcntlDart>('fcntl'),
      _malloc = _lib.lookupFunction<_MallocC, _MallocDart>('malloc'),
      _free = _lib.lookupFunction<_FreeC, _FreeDart>('free'),
      _errno = _lib.lookupFunction<_ErrnoC, _ErrnoC>(
        _macOS ? '__error' : '__errno_location',
      );

  static final here = Platform.isLinux || Platform.isMacOS
      ? _Libc._(Platform.isMacOS)
      : throw UnsupportedError(
          'cannot write to disk on ${Platform.operatingSystem}',
        );

  static final _lib = DynamicLibrary.process();

  final bool _macOS;
  final _OpenDart _open;
  final _FdDart _fsync;
  final _FdDart _close;
  final _FcntlDart _fcntl;
  final _MallocDart _malloc;
  final _FreeDart _free;
  final _ErrnoC _errno;

  /// `O_RDONLY | O_CLOEXEC`: read only, and never handed to a child process.
  int get _readOnlyNotInherited => _macOS ? 0x1000000 : 0x80000;

  /// `F_FULLFSYNC` on macOS.
  static const _fullFsync = 51;

  void syncToDisk(FileSystemEntity entity) {
    final path = utf8.encode(entity.path);
    final cPath = _malloc(path.length + 1);
    if (cPath == nullptr) {
      throw FileSystemException('no memory to name', entity.path);
    }
    // errno is read straight after the call that failed: free and close
    // may change it.
    final ({int fd, int errno}) opened;
    try {
      cPath.asTypedList(path.length + 1)
        ..setAll(0, path)
        ..[path.length] = 0;
      final fd = _open(cPath, _readOnlyNotInherited);
      opened = (fd: fd, errno: fd < 0 ? _errno().value : 0);
    } finally {
      _free(cPath);
    }
    if (opened.fd < 0) throw _failed('cannot open', entity, opened.errno);
    final ({bool synced, int errno}) written;
    try {
      final synced = _macOS
          ? _fcntl(opened.fd, _fullFsync) == 0
          : _fsync(opened.fd) == 0;
      written = (synced: synced, errno: synced ? 0 : _errno().value);
    } finally {
      _close(opened.fd);
    }
    if (!written.synced) {
      throw _failed('cannot write out to disk', entity, written.errno);
    }
  }

  static FileSystemException _failed(
    String what,
    FileSystemEntity entity,
    int errno,
  ) => FileSystemException(what, entity.path, OSError('', errno));
}

// `open` and `fcntl` are variadic in C; both are called with their fixed
// arguments only, which every supported ABI passes the same way.
typedef _OpenC = Int32 Function(Pointer<Uint8> path, Int32 flags);
typedef _OpenDart = int Function(Pointer<Uint8> path, int flags);
typedef _FdC = Int32 Function(Int32 fd);
typedef _FdDart = int Function(int fd);
typedef _FcntlC = Int32 Function(Int32 fd, Int32 command);
typedef _FcntlDart = int Function(int fd, int command);
typedef _MallocC = Pointer<Uint8> Function(IntPtr size);
typedef _MallocDart = Pointer<Uint8> Function(int size);
typedef _FreeC = Void Function(Pointer<Uint8> pointer);
typedef _FreeDart = void Function(Pointer<Uint8> pointer);
typedef _ErrnoC = Pointer<Int32> Function();
