/// Writes the version a driver's processes must run for their takes to be
/// accepted, as a `driver-version-expected`, and exits. Run by the one user
/// the sender table lets send that kind, never by a driver's user.
///
///   dart run is_logbook:append_driver_version_expected
///     --read-socket=PATH   the logbook's read socket
///     --write-socket=PATH  the logbook's write socket
///     --driver=NAME        the driver, as a `driver:` line names it
///     --version=SHA-DIGEST the 40-hex commit and 12-hex digest it must run
///
/// It reads the driver's versions from the logbook's start and writes after
/// the newest, so a driver's versions are one chain and a version can be
/// expected again after another: a rollback. When the newest already
/// expects this version, it writes nothing.
///
/// It prints `ok <entry>` and exits 0 when the version is the driver's
/// newest, written now or already; 64 for a bad argument; 65 when the
/// logbook refused it or could not be read, saying why; 75 when it was sent
/// but no answer said whether it is in, or when other versions kept getting
/// in first. Running it again settles a 75: it reads the newest first, so
/// it never writes the same version twice.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show DriverVersion, DriverVersionExpectedBody;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show
        DriverName,
        Kind,
        RefusalWithoutDetail,
        RefusedWithoutDetail,
        SenderWritableKind;

const _options = {'read-socket', 'write-socket', 'driver', 'version'};

Future<void> main(List<String> arguments) async {
  final given = <String, String>{};
  for (final argument in arguments) {
    final match = RegExp(r'^--([a-z-]+)=(.+)$').firstMatch(argument);
    final name = match?.group(1);
    if (match == null || name == null || !_options.contains(name)) {
      _exit('unknown argument: $argument', 64);
    }
    if (given.containsKey(name)) _exit('--$name given twice', 64);
    given[name] = match.group(2)!;
  }
  for (final name in _options) {
    if (!given.containsKey(name)) _exit('--$name is required', 64);
  }
  final driverWord = given['driver']!;
  final versionWord = given['version']!;
  final driver =
      DriverName.parse(driverWord) ??
      _exit('--driver "$driverWord" is not a driver name', 64);
  final version =
      DriverVersion.parseExpected(versionWord) ??
      _exit('--version "$versionWord" is not <40 hex>-<12 hex>', 64);

  final reader = LogbookReader(given['read-socket']!);
  final writer = LogbookWriter(given['write-socket']!);
  switch (await appendDriverVersionExpected(
    subscribe: (kinds) => reader.subscribe(kinds: kinds),
    send: writer.write,
    expected: DriverVersionExpectedBody(driver, version),
  )) {
    case VersionExpected(:final entry):
      stdout.writeln('ok ${entry.hex}');
      exit(0);
    case VersionNotExpected(:final why):
      _exit(why, 65);
    case VersionMayOrMayNotBeExpected(:final why):
      _exit('it may or may not be in ($why); run this again to settle it', 75);
    case OtherVersionsKeptGettingIn(:final attempts):
      _exit(
        'other versions got in first $attempts times, so it is not in; '
        'run this again',
        75,
      );
  }
}

Never _exit(String why, int code) {
  stderr.writeln('append_driver_version_expected: $why');
  exit(code);
}

/// How [appendDriverVersionExpected] ended.
sealed class VersionExpectedOutcome {
  const VersionExpectedOutcome();
}

/// The driver's newest version is the one asked for, at [entry]: written
/// now, or already.
final class VersionExpected extends VersionExpectedOutcome {
  const VersionExpected(this.entry);

  final ObjectId entry;
}

/// Nothing is in: the logbook refused it or could not be read. [why] says
/// which.
final class VersionNotExpected extends VersionExpectedOutcome {
  const VersionNotExpected(this.why);

  final String why;
}

/// It was sent, but no answer said whether it is in.
final class VersionMayOrMayNotBeExpected extends VersionExpectedOutcome {
  const VersionMayOrMayNotBeExpected(this.why);

  final String why;
}

/// Not in: another version of the driver got in first on each of
/// [attempts] tries. Nothing refused it, so running again may place it.
final class OtherVersionsKeptGettingIn extends VersionExpectedOutcome {
  const OtherVersionsKeptGettingIn(this.attempts);

  final int attempts;
}

/// Writes [expected] after its driver's newest `driver-version-expected`, or
/// as the first. It reads them with [subscribe] until caught up and sends
/// with [send]; when another version gets in between, the logbook answers
/// [NotTip], or `kind-may-not-be-root` when it was the driver's first, and
/// it reads again, up to [attempts] times.
Future<VersionExpectedOutcome> appendDriverVersionExpected({
  required Stream<Subscribed> Function(Set<Kind> kinds) subscribe,
  required Future<WriteResult> Function(
    SenderWritableKind kind,
    List<int> body, {
    ObjectId? previous,
  })
  send,
  required DriverVersionExpectedBody expected,
  int attempts = 5,
}) async {
  final body = expected.encode();
  for (var attempt = 0; attempt < attempts; attempt++) {
    final Entry? newest;
    try {
      newest = await _newestOf(expected.driver, subscribe);
    } on ReadFailure catch (e) {
      return VersionNotExpected('the logbook could not be read: ${e.why}');
    }
    if (newest != null && _sameBytes(newest.body, body)) {
      return VersionExpected(newest.id);
    }
    switch (await send(
      Kind.driverVersionExpected,
      body,
      previous: newest?.id,
    )) {
      case Written(:final entry) || AlreadyRecorded(:final entry):
        return VersionExpected(entry);
      case NotTip() ||
          WriteRefused(
            refusal: RefusedWithoutDetail(
              reason: RefusalWithoutDetail.kindMayNotBeRoot,
            ),
          ):
        continue;
      case WriteRefused(:final why):
        return VersionNotExpected('the logbook refused it: $why');
      case WriteFailed(:final why) || Unanswered(:final why):
        return VersionMayOrMayNotBeExpected(why);
    }
  }
  return OtherVersionsKeptGettingIn(attempts);
}

/// [driver]'s newest `driver-version-expected` once [subscribe] has caught
/// up, or null when it has none. Throws a [ReadFailure] when the
/// subscription fails or ends before it catches up.
Future<Entry?> _newestOf(
  DriverName driver,
  Stream<Subscribed> Function(Set<Kind> kinds) subscribe,
) async {
  Entry? newest;
  await for (final item in subscribe({Kind.driverVersionExpected})) {
    switch (item) {
      case Entry():
        if (DriverVersionExpectedBody.parse(item.body)?.driver == driver) {
          newest = item;
        }
      case CaughtUp():
        return newest;
    }
  }
  throw const ReadUnreachable('the subscription ended before it caught up');
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
