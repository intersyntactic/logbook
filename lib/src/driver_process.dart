/// The process on the other end of a socket, as the kernel names it: a
/// handle on its life that a reused pid cannot fool, the systemd unit it runs
/// in, and the version that unit's slice names.
library;

import 'dart:io';

import 'package:is_driver_version_check/is_driver_version_check.dart';

/// What reading the process on the other end of a socket found.
sealed class DriverProcessReading {
  const DriverProcessReading();
}

/// The process was running when read, under a version slice naming
/// [version] and its [unit]. Whoever holds this closes [process] when done
/// with it.
final class DriverProcessRead extends DriverProcessReading {
  const DriverProcessRead._(this.process, this.version, this.unit);

  /// [process] running [version], as its cgroup names it; null when
  /// [version] names no unit, as an expected one doesn't.
  static DriverProcessRead? of(DriverProcess process, DriverVersion version) =>
      switch (version.unit) {
        final unit? => DriverProcessRead._(process, version, unit),
        null => null,
      };

  final DriverProcess process;
  final DriverVersion version;
  final UnitName unit;
}

/// No running process, unit and version could be read, for [reason].
final class DriverProcessUnread extends DriverProcessReading {
  const DriverProcessUnread(this.reason);

  final DriverProcessUnreadReason reason;
}

/// Why a [DriverProcessUnread] read nothing.
enum DriverProcessUnreadReason {
  /// Off Linux, or a kernel without `SO_PEERPIDFD`.
  noPeerPidfd,

  /// The kernel would not give the peer's pidfd.
  pidfdUnreadable,

  /// The pidfd says the peer had ended, or cannot say, before its cgroup
  /// was read.
  notRunning,

  /// Running, but its cgroup is not a version slice with a service in it.
  notInAVersionSlice,

  /// Running, but its cgroup could not be read.
  cgroupUnreadable,

  /// It ended, or its pid changed hands, while its cgroup was read.
  endedWhileRead,
}

/// One process's life, held so a later question about it is answered for
/// that process and never for another that reuses its pid.
abstract interface class DriverProcess {
  /// Whether the process is still running, read now.
  ProcessLife life();

  /// Lets go of the process. Calling it again does nothing.
  void close();
}

/// What a [DriverProcess] says of its process now.
sealed class ProcessLife {
  const ProcessLife();
}

/// Running, as [pid]: no other running process has that pid.
final class Alive extends ProcessLife {
  const Alive(this.pid);

  final int pid;
}

/// Exited, whether or not its parent has reaped it.
final class Ended extends ProcessLife {
  const Ended();
}

/// The kernel's answer could not be read. Never taken as an end.
final class LifeUnknown extends ProcessLife {
  const LifeUnknown();
}

/// Reads the process on the other end of a socket.
typedef DriverProcessReader = DriverProcessReading Function(Socket socket);

/// The process on the other end of [socket], read from the running kernel:
/// its pidfd, then its cgroup by its pid, then the pidfd again, so the cgroup
/// read is that process's and not one that took its pid in between. Unread
/// off Linux and on kernels without `SO_PEERPIDFD`. [readCgroup] reads a
/// pid's cgroup, null when it can't.
DriverProcessReading driverProcessFromKernel(
  Socket socket, {
  String? Function(int pid) readCgroup = cgroupFromProc,
}) {
  final Pidfd pidfd;
  switch (Pidfd.ofSocket(socket)) {
    case PeerPidfdOpened(pidfd: final opened):
      pidfd = opened;
    case PeerPidfdUnsupported():
      return const DriverProcessUnread(.noPeerPidfd);
    case PeerPidfdUnreadable():
      return const DriverProcessUnread(.pidfdUnreadable);
  }
  final process = _KernelProcess(pidfd);
  final int pid;
  switch (process.life()) {
    case Alive(pid: final running):
      pid = running;
    case Ended() || LifeUnknown():
      process.close();
      return const DriverProcessUnread(.notRunning);
  }
  final cgroup = readCgroup(pid);
  if (process.life() case Alive(pid: final still) when still == pid) {
    if (cgroup == null) {
      process.close();
      return const DriverProcessUnread(.cgroupUnreadable);
    }
    if (DriverVersion.parse(cgroup) case final version?) {
      if (DriverProcessRead.of(process, version) case final read?) return read;
    }
    process.close();
    return const DriverProcessUnread(.notInAVersionSlice);
  }
  process.close();
  return const DriverProcessUnread(.endedWhileRead);
}

/// [pid]'s cgroup, as `/proc` gives it; null when it can't be read.
String? cgroupFromProc(int pid) {
  try {
    return File('/proc/$pid/cgroup').readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

final class _KernelProcess implements DriverProcess {
  _KernelProcess(this._pidfd);

  final Pidfd _pidfd;
  var _closed = false;

  @override
  ProcessLife life() {
    if (_closed) return const LifeUnknown();
    return switch (_pidfd.state()) {
      Running(:final pid) => Alive(pid),
      Exited() || Reaped() => const Ended(),
      Unobservable() => const LifeUnknown(),
    };
  }

  @override
  void close() {
    _closed = true;
    _pidfd.close();
  }
}
