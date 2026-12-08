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

/// No running process, unit and version could be read: [why] says what
/// failed, for a log.
final class DriverProcessUnread extends DriverProcessReading {
  const DriverProcessUnread(this.why);

  final String why;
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
/// off Linux and on kernels without `SO_PEERPIDFD`.
DriverProcessReading driverProcessFromKernel(Socket socket) {
  final Pidfd pidfd;
  switch (Pidfd.ofSocket(socket)) {
    case PeerPidfdOpened(pidfd: final opened):
      pidfd = opened;
    case PeerPidfdUnsupported():
      return const DriverProcessUnread('no SO_PEERPIDFD here');
    case PeerPidfdUnreadable(:final error):
      return DriverProcessUnread('no pidfd: $error');
  }
  final process = _KernelProcess(pidfd);
  final int pid;
  switch (process.life()) {
    case Alive(pid: final running):
      pid = running;
    case Ended() || LifeUnknown():
      process.close();
      return const DriverProcessUnread('not running');
  }
  String? cgroup;
  try {
    cgroup = File('/proc/$pid/cgroup').readAsStringSync();
  } on FileSystemException {
    cgroup = null;
  }
  if (process.life() case Alive(pid: final still) when still == pid) {
    final version = cgroup == null ? null : DriverVersion.parse(cgroup);
    if (version != null) {
      if (DriverProcessRead.of(process, version) case final read?) return read;
    }
    process.close();
    return const DriverProcessUnread('not in a version slice');
  }
  process.close();
  return const DriverProcessUnread('ended while read');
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
