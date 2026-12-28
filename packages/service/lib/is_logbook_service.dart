/// A logbook's one writer, which other processes send entries to over a Unix
/// socket. It checks two things before it adds anything: that the sender's
/// user may write the entry's kind, and that the entry names the tip of its
/// chain as previous.
///
/// A request is the bytes to record, which start with a header the service
/// reads and keeps:
///
///     <kind>\n<previous>\n<the rest>
///
/// `<kind>` is a name the sender table lists for the sender's user, and
/// `<previous>` is the id of the entry before this one in its chain, or
/// `-` to start a chain. An entry's id is the sha256 of its bytes, header
/// and all ([ObjectId]): a sender can compute it before sending, and every
/// reader and every copy of the logbook computes the same one. The 96 bytes
/// the logbook chains its entries with are its own check, and never an id
/// here. The sender closes its side when it has sent the request, and the
/// service answers one line: `ok <id>`, or `refused <why>`, which for an
/// entry that is not its chain's tip names the tip, so the sender can read it
/// and try again, and for bytes the logbook already holds is
/// `refused duplicate <id>`. What it refuses it does not add.
///
/// The service reads the sender's user from the socket, as the kernel
/// reports it, never from the request. On every start it adds an entry of
/// kind `started` holding the sender table in force, so the logbook shows
/// who was allowed to write what. Each `started` names the one before it as
/// previous, so no two are the same bytes. Straight after it, the service
/// adds a [Kind.kindsEachUserMaySend] root naming that `started`: the kinds
/// each user may send under its table, by the uids the service found for
/// them, so a reader checks what is enforced without looking a name up.
/// Which names exist is the table's to say,
/// and every kind means nothing to the service but two.
///
/// A trajectory's chain is owned. An entry of kind
/// [Kind.usersAssignedToTrajectory] starts it and names the one user who
/// may extend it, its loop user, and its suit. No
/// trajectory is assigned twice, and no user is in use by two open
/// trajectories, unless the table has a `one-user:` line (see
/// [SenderTable]). Straight after one it accepts, the service writes a
/// `users-assigned-uids` root of its own recording the two users' uids, so a
/// restart never looks them up again; an open trajectory without one gets one
/// at the next start. An entry of kind [Kind.missionEnded] closes every chain of
/// its mission, and one of kind [Kind.trajectoryClosed] every chain of one
/// trajectory, even one whose users are not assigned yet. A kind the table
/// lists as attaching starts a chain that names its parent entry on its
/// first body line, and belongs to that entry's trajectory: its loop user
/// writes one, or, for a kind on an `attaches-as:` line, the users that line
/// names, and under an `Allow` only the one whose take took it. Every other chain
/// takes an entry from any user the table lets send its kind, when an
/// `extends:` line lets that kind follow the entry it names (see
/// [SenderTable]). Who owns what is read back from the logbook on every
/// start, so a restart refuses exactly what the live service did.
///
/// The flight director dispatches through the logbook. A
/// [Kind.flightDirectorDecisionOnAction] is a root that attaches, by itself, to the
/// entry its body names: it joins that entry's trajectory, and is its only
/// decision (a second is refused `decided-again <id>`). A deny may attach
/// after the trajectory closes; an `Allow` may not. Until a take, only a user
/// the sender table lets send decisions extends a decision's chain, and
/// closing never freezes it; its first extension of an `Allow` waits until
/// no take can land (`not-yet`). A [Kind.take] by a user of the `Allow`'s
/// driver, from that user's live driver process in its unit, running the
/// driver's expected version, hands the chain to that user. A
/// [Kind.outcomeOfProposedAction] extends a decision's chain and nothing
/// else. These hold from a logbook's first
/// entry: a deployment that moves to
/// them starts a fresh logbook rather than carrying older chains across.
///
/// Live text is the one thing the service passes on without recording it: all
/// of a model call's text so far, from the driver that took the call to the
/// driver that took its live permission. A live permission is an `Allow` with
/// a `live-text` line, whose proposal is the call's own `Allow`; a call has
/// one at most. A [LiveTextRequest] on the write socket sends the text, and
/// `listen <permission>` on the read socket receives it. Text nobody is
/// listening for is dropped. Every text is checked when it is sent: the call
/// is still its sender's take, the permission still its listener's, and their
/// trajectory open.
///
/// An entry whose bytes are missing or corrupt is a hole: the logbook
/// recorded it, but not what it said, so not which chain it extended. A
/// chain the hole starts, or whose tip comes before it, is refused
/// `refused hole <id>` until the hole's bytes are sent again, which keeps
/// them and answers `ok <id>`. So is an attached chain whose parent's chain
/// is one of those: who owns it is in the lost bytes. A `mission-ended` or
/// `trajectory-closed` closes whatever it names even when a hole cuts its
/// chain.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:is_driver_version_check/is_driver_version_check.dart'
    show DriverVersion, DriverVersionExpectedBody, UnitName;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';

import 'package:is_append_only_record/is_append_only_record.dart';

import 'src/driver_process.dart';
import 'src/read_socket.dart';

export 'src/driver_process.dart';

/// The kinds that decide who owns a chain. No sender table can list one as attaching (a decision
/// attaches by itself, see [decisionOnAction]). Every other kind is plain to
/// this release, so a sender table naming another release's ownership kind
/// starts fine and silently owns nothing; `bin/ownership_kinds.dart` prints
/// these so a deploy can refuse that table.
enum OwnershipKind {
  usersAssignedToTrajectory,

  /// The uids the service found for a `users-assigned-to-trajectory` it
  /// accepted, which it writes itself straight after it, so a restart
  /// never looks the users up again. No sender table may name it.
  usersAssignedUids,
  missionEnded,
  trajectoryClosed,

  /// A decision attaches to the entry its body names, one per entry, and its
  /// chain is the flight director's to extend.
  decisionOnAction,

  /// The first extension of an `Allow`, by a user of its driver, after which
  /// the chain is that user's.
  take,

  /// The version a driver's processes must run for their takes to be
  /// accepted; the latest one for a driver holds. A root, or after another
  /// of its kind, so the same version can be expected again after another.
  driverVersionExpected;

  Kind get kind => switch (this) {
    usersAssignedToTrajectory => Kind.usersAssignedToTrajectory,
    usersAssignedUids => Kind.usersAssignedUids,
    missionEnded => Kind.missionEnded,
    trajectoryClosed => Kind.trajectoryClosed,
    decisionOnAction => Kind.flightDirectorDecisionOnAction,
    take => Kind.take,
    driverVersionExpected => Kind.driverVersionExpected,
  };

  /// [kind] as an ownership kind; null when it is a plain kind.
  static OwnershipKind? of(Kind kind) =>
      values.where((o) => o.kind == kind).firstOrNull;
}

/// Which kinds each user may send: a line per user, the user's name or id
/// and then the kinds, separated by spaces. Blank lines and lines starting
/// with `#` are skipped.
///
/// A line `attaching: <kinds>` names the kinds that attach: a chain started
/// by one of them names its parent entry on its first body line and joins
/// that entry's trajectory (see [LogbookService]). No user name holds a
/// `:`, so the line cannot be read as a user's.
///
/// A line `attaches-as: <kind> <users>` lets those users, rather than a
/// trajectory's loop user, write `<kind>` as an attaching root, and only as
/// a root. Under an `Allow`'s chain only the user whose take took it may, from
/// its live driver process, until something follows the take; a user a
/// `driver:` line names may attach nowhere else. The kind is on one such line
/// and not on `attaching:`, and the users the table gives it are exactly
/// the ones the line names.
///
/// A line `reads: <user> <kinds>` lets that user read every entry of those
/// kinds on the read socket; `*` alone is every kind, including entries with
/// no header. A user no `reads:` or `driver:` line names reads nothing.
///
/// A line `one-user: <user>` is for a box one person runs as one user: every
/// trajectory's loop user and suit must be that user, and those
/// trajectories may share it; one still open from before the line keeps
/// its users to itself. Without it, a
/// trajectory's two users are distinct, and no user is in use by two open
/// trajectories.
///
/// A line `extends: <kind> <previous kinds>` lets an entry of `<kind>`
/// extend a chain no trajectory owns when the entry it names as previous is
/// one of `<previous kinds>`; `-` among them lets it be a root too. Such a
/// chain takes nothing a line does not allow, so every kind that extends
/// one needs a line. A kind no line names on the left may be a root freely:
/// `driver-process-serving` and `driver-process-stopped`, say, are roots,
/// and a line naming one of them without `-` would refuse every one. Chains a trajectory owns, attached
/// chains (an attaching root included) and decisions' chains keep their own
/// rules, which no line changes. `started` and the kinds the service places
/// may not be named on either side.
///
/// A line `once: <kinds>` lets the logbook hold one entry of each of those
/// kinds: a second, with other bytes, is refused `once-kind-again`.
///
/// A line `driver: <driver> <user>=<unit> …` names a driver's users and the
/// systemd unit each runs in. A user serves one driver, in one unit. Only a
/// user of the driver a `driver-process-serving` or `driver-process-stopped`
/// names may send one, and a user of a driver may read that driver's
/// decision chains: each `Allow` whose head names it, and what extends it.
///
/// A line `driver-reads: <driver> <kinds>` lets that driver's users `get`
/// entries of those kinds that an `Allow` to the driver lists in its `reads`
/// lines, until the trajectory is closed or its mission ended. An `Allow`
/// may list entries on its trajectory's chains, each
/// `event-admitted-to-mission` that admits to that trajectory, and the one
/// entry that admission's `event` names.
///
/// A line `suit-driver: <driver>=<suit> …` names the suit each of those
/// drivers works in. An `Allow` to one is taken only when its trajectory's
/// suit is the driver's, and nothing extends that take once the suit is a
/// later trajectory's suit, except under a `one-user:` line, where
/// every trajectory shares its suit. Each driver needs a `driver:` line.
/// With such a line, at most one user may send `users-assigned-to-trajectory`.
final class SenderTable {
  SenderTable._(
    this.bytes,
    this._kinds,
    this.attaching,
    this._attachesAs,
    this._reads,
    this._oneUser,
    this._mayFollow,
    this._once,
    this._driverOf,
    this._driverReads,
    this._suitOf,
  );

  /// The table as it was read, which the `started` entry holds.
  final Uint8List bytes;
  final Map<UserId, Set<SenderWritableKind>> _kinds;

  /// The kinds a trajectory's loop user attaches.
  final Set<SenderWritableKind> attaching;

  /// The kinds an `attaches-as:` line names, which its users attach.
  final Set<SenderWritableKind> _attachesAs;

  final Map<UserId, _KindsRead> _reads;

  /// The one user every trajectory is assigned, as the `one-user:` line
  /// names it, when there is one. Kept as named, so the service looks it up
  /// the way it looks up an assignment's users.
  final UserName? _oneUser;

  /// What each kind an `extends:` line names may follow.
  final Map<SenderWritableKind, _MayFollow> _mayFollow;

  /// The kinds a `once:` line names.
  final Set<SenderWritableKind> _once;

  /// Each user a `driver:` line names, with its driver and unit.
  final Map<UserId, DriverUser> _driverOf;

  /// The kinds each driver's users may `get` on its trajectories.
  final Map<DriverName, Set<SenderWritableKind>> _driverReads;

  /// The suit each driver a `suit-driver:` line names works in.
  final Map<DriverName, UserId> _suitOf;

  static const _attachingLabel = 'attaching:';
  static const _attachesAsLabel = 'attaches-as:';
  static const _readsLabel = 'reads:';
  static const _oneUserLabel = 'one-user:';
  static const _extendsLabel = 'extends:';
  static const _onceLabel = 'once:';
  static const _driverLabel = 'driver:';
  static const _driverReadsLabel = 'driver-reads:';
  static const _suitDriverLabel = 'suit-driver:';

  /// The `-` in an `extends:` line: the kind may be a root.
  static const _root = '-';

  /// Whether the service alone says where an entry of [kind] goes, or how
  /// many there are: no `extends:` or `once:` line may name it.
  static bool _placedByService(Kind kind) => switch (OwnershipKind.of(kind)) {
    OwnershipKind.usersAssignedToTrajectory ||
    OwnershipKind.usersAssignedUids ||
    OwnershipKind.decisionOnAction ||
    OwnershipKind.take ||
    OwnershipKind.driverVersionExpected => true,
    OwnershipKind.missionEnded || OwnershipKind.trajectoryClosed => false,
    null => kind == Kind.outcomeOfProposedAction || kind.writtenOnlyByService,
  };

  /// Whether no table may list [kind] as attaching: it decides who owns a
  /// chain, or its body is JSON, which cannot start with a parent's id.
  static bool _cannotAttach(Kind kind) =>
      OwnershipKind.of(kind) != null || kind == Kind.eventAdmittedToMission;

  /// [word] as a kind a sender may write. Throws a [FormatException] naming
  /// [line] when it is a kind only the service writes, or no kind.
  static SenderWritableKind _writable(String word, int line) =>
      Kind.parse(word) ??
      (throw FormatException(
        Kind.read(word) == null
            ? 'line $line: $word is not a kind'
            : 'line $line: only the service writes $word',
      ));

  /// [bytes] as a table. Throws a [FormatException] naming the line when a
  /// line has no kinds, a kind is not one [Kind.parse] takes, an attaching
  /// kind is one whose body the service reads (such as
  /// [Kind.missionEnded]), or a
  /// user is not one [uidOf] finds. [uidOf] defaults to a number as itself
  /// and a name as `id -u` prints it, and a user [UserId.parse] refuses
  /// (65534, `nobody`) is not one it finds.
  static SenderTable parse(
    Uint8List bytes, {
    UserId? Function(String user) uidOf = _uidOfUser,
  }) {
    final kinds = <UserId, Set<SenderWritableKind>>{};
    final attaching = <SenderWritableKind>{};
    final attachesAs = <SenderWritableKind, ({Set<UserId> users, int line})>{};
    final reads = <UserId, _KindsRead>{};
    UserName? oneUser;
    final mayFollow = <SenderWritableKind, _MayFollow>{};
    final once = <SenderWritableKind>{};
    final driverOf = <UserId, DriverUser>{};
    final driverReads = <DriverName, Set<SenderWritableKind>>{};
    final driverReadsLine = <DriverName, int>{};
    final suitDriverLine = <DriverName, int>{};
    final suitOf = <DriverName, UserId>{};
    UserId? assigner;
    int? secondAssignerLine;
    final lines = utf8.decode(bytes).split('\n');
    for (var n = 0; n < lines.length; n++) {
      final words = lines[n].trim().split(RegExp(r'\s+'));
      if (words.first.isEmpty || words.first.startsWith('#')) continue;
      if (words.length < 2) {
        throw FormatException(switch (words.first) {
          _oneUserLabel => 'line ${n + 1}: one-user: names one user',
          _suitDriverLabel => 'line ${n + 1}: suit-driver: names no driver',
          final label => 'line ${n + 1}: $label has no kinds',
        });
      }
      if (words.first == _attachingLabel) {
        for (final word in words.skip(1)) {
          final kind = _writable(word, n + 1);
          if (_cannotAttach(kind)) {
            throw FormatException('line ${n + 1}: $word cannot attach');
          }
          attaching.add(kind);
        }
        continue;
      }
      if (words.first == _attachesAsLabel) {
        final kind = _writable(words[1], n + 1);
        if (_placedByService(kind) || _cannotAttach(kind)) {
          throw FormatException('line ${n + 1}: $kind cannot attach');
        }
        if (words.length < 3) {
          throw FormatException('line ${n + 1}: $kind names no users');
        }
        if (attachesAs.containsKey(kind)) {
          throw FormatException('line ${n + 1}: $kind is named twice');
        }
        attachesAs[kind] = (
          users: {
            for (final name in words.skip(2))
              uidOf(name) ??
                  (throw FormatException('line ${n + 1}: no user $name')),
          },
          line: n + 1,
        );
        continue;
      }
      if (words.first == _readsLabel) {
        if (words.length < 3) {
          throw FormatException('line ${n + 1}: ${words[1]} reads no kinds');
        }
        final user = uidOf(words[1]);
        if (user == null) {
          throw FormatException('line ${n + 1}: no user ${words[1]}');
        }
        reads[user] = _KindsRead.parse(words.skip(2), reads[user], n + 1);
        continue;
      }
      if (words.first == _oneUserLabel) {
        if (words.length != 2) {
          throw FormatException('line ${n + 1}: one-user: names one user');
        }
        if (oneUser != null) {
          throw FormatException('line ${n + 1}: one-user: given twice');
        }
        if (uidOf(words[1]) == null) {
          throw FormatException('line ${n + 1}: no user ${words[1]}');
        }
        // A line split on whitespace, so the word is one word.
        oneUser = UserName.parse(words[1]);
        continue;
      }
      if (words.first == _extendsLabel) {
        final kind = _writable(words[1], n + 1);
        if (_placedByService(kind)) {
          throw FormatException('line ${n + 1}: ${words[1]} cannot be listed');
        }
        if (words.length < 3) {
          throw FormatException('line ${n + 1}: ${words[1]} follows nothing');
        }
        final previous = <Kind>{};
        var root = false;
        for (final word in words.skip(2)) {
          if (word == _root) {
            root = true;
            continue;
          }
          final before = Kind.read(word);
          if (before == null) {
            throw FormatException('line ${n + 1}: $word is not a kind');
          }
          if (_placedByService(before)) {
            throw FormatException('line ${n + 1}: $word cannot be listed');
          }
          previous.add(before);
        }
        final line = _MayFollow(previous, mayBeRoot: root);
        mayFollow[kind] = switch (mayFollow[kind]) {
          final earlier? => earlier.plus(line),
          null => line,
        };
        continue;
      }
      if (words.first == _driverLabel) {
        final driver = DriverName.parse(words[1]);
        if (driver == null) {
          throw FormatException('line ${n + 1}: ${words[1]} is not a driver');
        }
        if (words.length < 3) {
          throw FormatException('line ${n + 1}: $driver has no users');
        }
        for (final word in words.skip(2)) {
          final (name, unitName) = switch (word.split('=')) {
            [final name, final unit] => (name, unit),
            _ => throw FormatException(
              'line ${n + 1}: $word is not <user>=<unit>',
            ),
          };
          final user = uidOf(name);
          if (user == null) {
            throw FormatException('line ${n + 1}: no user $name');
          }
          final unit = UnitName.parse(unitName);
          if (unit == null) {
            throw FormatException('line ${n + 1}: $unitName is not a unit');
          }
          // One driver and one unit a user, and one user a unit: a user under
          // two drivers could take or read for either, whatever unit it runs
          // in, and a unit two users share could not tell them apart.
          if (driverOf.containsKey(user)) {
            throw FormatException('line ${n + 1}: $name is named twice');
          }
          if (driverOf.values.any((u) => u.unit == unit)) {
            throw FormatException('line ${n + 1}: $unit is named twice');
          }
          driverOf[user] = DriverUser._(driver, unit);
        }
        continue;
      }
      if (words.first == _driverReadsLabel) {
        final driver = DriverName.parse(words[1]);
        if (driver == null) {
          throw FormatException('line ${n + 1}: ${words[1]} is not a driver');
        }
        if (words.length < 3) {
          throw FormatException('line ${n + 1}: $driver reads no kinds');
        }
        for (final word in words.skip(2)) {
          final kind = _writable(word, n + 1);
          // A decision chain is read by the driver it names, never by
          // trajectory, so no line may widen it to another driver's. No
          // driver reads an ownership kind either: an admission could
          // name one that is on no trajectory's chain.
          if (_placedByService(kind) || OwnershipKind.of(kind) != null) {
            throw FormatException('line ${n + 1}: $word cannot be listed');
          }
          (driverReads[driver] ??= {}).add(kind);
        }
        driverReadsLine[driver] ??= n + 1;
        continue;
      }
      if (words.first == _suitDriverLabel) {
        for (final word in words.skip(1)) {
          final (driverName, suitName) = switch (word.split('=')) {
            [final driver, final suit] => (driver, suit),
            _ => throw FormatException(
              'line ${n + 1}: $word is not <driver>=<suit>',
            ),
          };
          final driver = DriverName.parse(driverName);
          if (driver == null) {
            throw FormatException('line ${n + 1}: $driverName is not a driver');
          }
          final suit = uidOf(suitName);
          if (suit == null) {
            throw FormatException('line ${n + 1}: no user $suitName');
          }
          if (suitOf.containsKey(driver)) {
            throw FormatException('line ${n + 1}: $driver is named twice');
          }
          suitOf[driver] = suit;
          suitDriverLine[driver] = n + 1;
        }
        continue;
      }
      if (words.first == _onceLabel) {
        for (final word in words.skip(1)) {
          final kind = _writable(word, n + 1);
          if (_placedByService(kind)) {
            throw FormatException('line ${n + 1}: $word cannot be listed');
          }
          once.add(kind);
        }
        continue;
      }
      final user = uidOf(words.first);
      if (user == null) {
        throw FormatException('line ${n + 1}: no user ${words.first}');
      }
      for (final word in words.skip(1)) {
        final kind = _writable(word, n + 1);
        if (OwnershipKind.of(kind) == OwnershipKind.usersAssignedToTrajectory) {
          if (assigner != null && assigner != user) {
            secondAssignerLine ??= n + 1;
          }
          assigner ??= user;
        }
        (kinds[user] ??= {}).add(kind);
      }
    }
    for (final MapEntry(key: kind, value: (:users, :line))
        in attachesAs.entries) {
      if (attaching.contains(kind)) {
        throw FormatException('line $line: $kind is on attaching: too');
      }
      for (final user in users) {
        if (!(kinds[user]?.contains(kind) ?? false)) {
          throw FormatException('line $line: user $user may not send $kind');
        }
      }
      for (final MapEntry(key: user, value: sent) in kinds.entries) {
        if (sent.contains(kind) && !users.contains(user)) {
          throw FormatException(
            'line $line: user $user may send $kind and is not named',
          );
        }
      }
    }
    final drivers = {for (final u in driverOf.values) u.driver};
    for (final MapEntry(key: driver, value: line) in [
      ...driverReadsLine.entries,
      ...suitDriverLine.entries,
    ]) {
      if (!drivers.contains(driver)) {
        throw FormatException('line $line: no driver: line names $driver');
      }
    }
    // Assigning a suit decides which trajectory's Allows a suit driver may
    // take, so one user alone may do it where a line names a suit driver.
    if (suitDriverLine.isNotEmpty && secondAssignerLine != null) {
      throw FormatException(
        'line $secondAssignerLine: a second user sends '
        '${OwnershipKind.usersAssignedToTrajectory.kind}',
      );
    }
    // A copy no one can change, so the table `started` records is the one
    // the service enforces.
    return SenderTable._(
      Uint8List.fromList(bytes).asUnmodifiableView(),
      kinds,
      attaching,
      attachesAs.keys.toSet(),
      reads,
      oneUser,
      mayFollow,
      once,
      driverOf,
      driverReads,
      suitOf,
    );
  }

  /// The driver [user] serves, and its unit; null when no `driver:` line
  /// names it.
  DriverUser? driverOf(UserId user) => _driverOf[user];

  /// The attaching kinds of the table [bytes], as a `started` entry holds
  /// it, read back without looking any user up: what attached when an entry
  /// was added is what the table in force then said. Never throws: a kind
  /// it cannot read attaches nothing.
  static Set<SenderWritableKind> attachingIn(Uint8List bytes) => {
    for (final line in utf8.decode(bytes, allowMalformed: true).split('\n'))
      if (switch (line.trim().split(RegExp(r'\s+'))) {
            [_attachingLabel, ...final words] => words,
            [_attachesAsLabel, final word, ...] => [word],
            _ => null,
          }
          case final words?)
        for (final word in words)
          if (Kind.parse(word) case final kind?
              when OwnershipKind.of(kind) == null)
            kind,
  };

  /// Whether [user] may send [kind].
  bool allows(UserId user, Kind kind) => _kinds[user]?.contains(kind) ?? false;

  /// Why an entry of [kind] may not follow an entry of [previous] on a chain
  /// no trajectory owns; null when an `extends:` line lets it.
  WriteRefusal? refuseFollowing(Kind kind, Kind previous) =>
      _mayFollow[kind]?.previous.contains(previous) ?? false
      ? null
      : const RefusedWithoutDetail(.kindMayNotFollow);

  /// Why an entry of [kind] may not be a root: an `extends:` line names it
  /// without `-`. Null when no line names it, or one says `-`.
  WriteRefusal? refuseRoot(Kind kind) => switch (_mayFollow[kind]) {
    _MayFollow(mayBeRoot: false) => const RefusedWithoutDetail(
      .kindMayNotBeRoot,
    ),
    _MayFollow() || null => null,
  };

  /// Whether an `attaches-as:` line names [kind].
  bool attachesAs(Kind kind) => _attachesAs.contains(kind);

  /// Whether the logbook holds one entry of [kind] at most.
  bool once(Kind kind) => _once.contains(kind);

  /// The suit [driver] works in, as a `suit-driver:` line names it; null
  /// when no line does.
  UserId? suitOf(DriverName driver) => _suitOf[driver];
}

/// What an `extends:` line lets a kind follow: entries of [previous], and,
/// when [mayBeRoot], nothing.
final class _MayFollow {
  const _MayFollow(this.previous, {required this.mayBeRoot});

  final Set<Kind> previous;
  final bool mayBeRoot;

  /// This line widened by [other], a later one for the same kind: either's
  /// kinds, and a root if either allows one.
  _MayFollow plus(_MayFollow other) => _MayFollow({
    ...previous,
    ...other.previous,
  }, mayBeRoot: mayBeRoot || other.mayBeRoot);
}

/// What a `driver:` line says of one user: the [driver] it serves, and the
/// [unit] it runs in.
final class DriverUser {
  DriverUser._(this.driver, this.unit);

  final DriverName driver;
  final UnitName unit;
}

/// The kinds a `reads:` line lets a user read on every trajectory.
sealed class _KindsRead {
  const _KindsRead();

  /// [words], the kinds of a `reads:` on line [line], added to [before], the
  /// user's earlier `reads:` lines. Throws a [FormatException] naming the
  /// line when a word is not a kind, or `*` is not alone on its line.
  static _KindsRead parse(
    Iterable<String> words,
    _KindsRead? before,
    int line,
  ) {
    if (words.contains('*')) {
      if (words.length > 1) {
        throw FormatException('line $line: * reads every kind, alone');
      }
      return const _EveryKind();
    }
    final kinds = <Kind>{};
    for (final word in words) {
      // Every kind the logbook holds can be read, `started` among them.
      final kind = Kind.read(word);
      if (kind == null) {
        throw FormatException('line $line: $word is not a kind');
      }
      kinds.add(kind);
    }
    return switch (before) {
      _EveryKind() => before,
      _SomeKinds(kinds: final earlier) => _SomeKinds({...earlier, ...kinds}),
      null => _SomeKinds(kinds),
    };
  }

  /// Whether an entry of [kind] (null for one with no header) is read.
  bool covers(Kind? kind);
}

final class _EveryKind extends _KindsRead {
  const _EveryKind();

  @override
  bool covers(Kind? kind) => true;
}

final class _SomeKinds extends _KindsRead {
  const _SomeKinds(this.kinds);

  final Set<Kind> kinds;

  @override
  bool covers(Kind? kind) => kinds.contains(kind);
}

/// [user] as a user id: a number as itself, a name as `id -u` prints it.
/// Null when there is no such user, or [UserId.parse] refuses its id.
UserId? _uidOfUser(String user) {
  final uid =
      int.tryParse(user) ??
      // `--` so a name starting with `-` is looked up, never read as an
      // option (`id -u -r` prints this process's own uid).
      switch (Process.runSync('id', ['-u', '--', user])) {
        final r when r.exitCode == 0 => int.tryParse(
          r.stdout.toString().trim(),
        ),
        _ => null,
      };
  return uid == null ? null : UserId.parse(uid);
}

/// Whether users outside [socket]'s owner and group may connect to it:
/// connecting to a Unix socket takes write permission, so whether its mode
/// gives others write.
bool otherUsersMayConnect(File socket) => socket.statSync().mode & 0x2 != 0;

/// The writer of [record], listening on [socket].
final class LogbookService {
  LogbookService._(
    this.record,
    this._senders,
    this._socket,
    this._server,
    this._uidOf,
    this._socketUserReader,
    this._readDriverProcess,
    this._now,
  );

  /// The largest request it reads, in bytes.
  static const maxRequest = 64 << 20;

  /// The name of the define that gives a compiled build its code hash,
  /// which `dart run is_logbook_service:code_hash` prints in full.
  static const builtDefine = 'is_logbook_service.code';

  static const _built = String.fromEnvironment(builtDefine);

  /// The folders, beside the record's own, that decide what the service
  /// writes, so every entry it adds names them: this package's `lib/`, the
  /// vocabulary laying out each entry's bytes, `checked_json` reading the
  /// bodies that say who may write to a trajectory and which have closed,
  /// and `is_unix_socket_user_check` and `is_driver_version_check` deciding
  /// who may write: the user, and for a driver's user its unit, version
  /// and take.
  static final codeFolders = List<CodeFolder>.unmodifiable([
    for (final package in const [
      'checked_json',
      'is_driver_version_check',
      'is_logbook_service',
      'is_logbook_vocabulary',
      'is_unix_socket_user_check',
    ])
      CodeFolder.lib(package),
  ]);

  /// The record in [dir] as the service writes it, naming the service's
  /// code ([codeFolders], or in a compiled build [builtDefine]). Opens and
  /// throws as [AppendOnlyRecord.open] does, and is null when it cannot
  /// name that code.
  static AppendOnlyRecord? openRecord(
    Directory dir, {
    void Function(FileSystemEntity entity) syncToDisk = syncToDisk,
  }) {
    return AppendOnlyRecord.open(
      dir,
      writersFolders: codeFolders,
      define: builtDefine,
      built: _built,
      syncToDisk: syncToDisk,
    );
  }

  /// The service's code hash from the source on disk now, as
  /// `dart run is_logbook_service:code_hash` prints it.
  static FileSetId? measuredCode() =>
      AppendOnlyRecord.measuredCode(codeFolders);

  final AppendOnlyRecord record;
  final SenderTable _senders;
  final File _socket;
  final ServerSocket _server;
  final UserId? Function(String user) _uidOf;
  final SocketUserReader _socketUserReader;

  /// Reads the process on the other end of a socket, for takes, writes on a
  /// taken chain, and a driver's user's reads.
  final DriverProcessReader _readDriverProcess;

  /// The logbook's clock, which alone decides whether an `Allow` is past its
  /// `valid-until`.
  final DateTime Function() _now;
  File? _readSocket;
  ServerSocket? _readServer;

  /// The write connections accepted and not yet answered, which [close]
  /// ends unanswered.
  final _accepted = <Socket>{};

  /// Set by [close]: no request is answered after it.
  var _closing = false;

  /// Each entry in a chain, mapped to the entry that starts its chain.
  final _chainOf = <ObjectId, ObjectId>{};

  /// Each chain's start, mapped to its tip.
  final _tipOf = <ObjectId, ObjectId>{};

  /// Every entry with a header, in the logbook's order, and where each is.
  final _order = <_Indexed>[];
  final _at = <ObjectId, int>{};

  /// Where each entry is in the logbook, from 0, headers or not.
  final _position = <ObjectId, int>{};

  /// How many entries the logbook holds.
  var _recorded = 0;

  /// Entries whose bytes are missing or corrupt, in the logbook's order.
  final _holes = <ObjectId>{};

  /// Every entry in the logbook, by id, as the 96 bytes that record it,
  /// whether or not its bytes can be read: an entry whose bytes are lost was
  /// still recorded.
  final _entries = <ObjectId, Uint8List>{};

  /// The logbook's last 96 bytes, which the next ones name as the ones
  /// before.
  var _head = EntryHash.origin;

  /// The last `started` entry, which the next one names as previous.
  ObjectId? _lastStarted;

  /// Every trajectory ever assigned, by its id.
  final _trajectories = <_TrajectoryId, _Trajectory>{};

  /// Each owned chain's owner, by the chain's start: a
  /// `users-assigned-to-trajectory` root, an attached root, a decision, or
  /// a hole. A chain not here belongs to no trajectory.
  final _ownerOf = <ObjectId, _ChainOwner>{};

  /// The missions a `mission-ended` closed.
  final _endedMissions = <_MissionId>{};

  /// The trajectories a `trajectory-closed` closed, whether or not their users were assigned.
  final _closedTrajectories = <_TrajectoryId>{};

  /// The kinds that attach, as the last `started` entry's table says.
  var _attaching = <SenderWritableKind>{};

  /// Each decided entry's decision.
  final _decisionOn = <ObjectId, ObjectId>{};

  /// For each entry an `Allow` lists in its `reads` lines, the driver each
  /// such `Allow` is addressed to and the trajectory it is on: the only
  /// entries `driver-reads:` reaches.
  final _driversReading =
      <ObjectId, Set<({DriverName driver, _TrajectoryId trajectory})>>{};

  /// The trajectories each entry is admitted to, for each
  /// `event-admitted-to-mission` and the one entry its `event` names. What
  /// that entry names in turn is never here.
  final _admittedTo = <ObjectId, Set<_TrajectoryId>>{};

  /// Every kind the logbook holds an entry of, for `once:`.
  final _kindsHeld = <Kind>{};

  /// The version each driver's processes must run, as its latest readable
  /// `driver-version-expected` says, and that entry (see [_expectedFor]).
  final _expectedVersion =
      <DriverName, ({DriverVersion version, ObjectId entry})>{};

  /// Each readable `driver-version-expected`, mapped to the driver it names,
  /// so a chain of a driver's versions holds no other driver's.
  final _versionDriverOf = <ObjectId, DriverName>{};

  /// The decision chains whose take nothing has followed yet.
  final _openTakes = <_DecisionChain>{};

  /// Each driver user's live driver process: the one its last accepted take
  /// or write on a taken chain came from. Kept in memory only, so after a
  /// restart a user's first such write sets it again.
  final _liveProcess = <UserId, DriverProcess>{};

  /// Users looked up since the chains were last read back.
  final _uids = <UserName, UserId?>{};

  /// The read socket's server, when there is one.
  ReadSocket? _reads;

  /// Opens the record in [dir] with [openRecord], so every entry the service
  /// adds names its code, and writes it for the senders in [senders],
  /// listening on [socket], and for readers on [readSocket] when it is
  /// given. Reads the
  /// chains back from the logbook, then adds the `started` entry. Throws a
  /// [StateError] when another service is listening on either socket; a
  /// socket file nothing listens on is replaced. [uidOf] finds the users a
  /// `users-assigned-to-trajectory` names, as [SenderTable.parse]'s does.
  /// [socketUserReader] reads who is on the other end of either socket, the
  /// running kernel's reader by default.
  ///
  /// Throws a [StateError], and listens on neither, when
  /// [othersMayConnect] says users outside [readSocket]'s owner and group
  /// may connect to it once bound: [otherUsersMayConnect] by default.
  ///
  /// [readDriverProcess] reads the process on the other end of a socket, its
  /// unit and version, from the running kernel by default. [now] is the
  /// clock `valid-until` is judged by, the system's by default.
  ///
  /// Throws what [openRecord] throws, and a [StateError] when it cannot name
  /// the service's code. A start that throws leaves the record closed.
  static Future<LogbookService> start(
    Directory dir,
    SenderTable senders,
    File socket, {
    File? readSocket,
    UserId? Function(String user) uidOf = _uidOfUser,
    SocketUserReader? socketUserReader,
    bool Function(File socket) othersMayConnect = otherUsersMayConnect,
    DriverProcessReader readDriverProcess = driverProcessFromKernel,
    DateTime Function() now = DateTime.now,
  }) async {
    final reader = socketUserReader ?? SocketUserReader();
    final record = openRecord(dir);
    if (record == null) {
      throw StateError('the logbook cannot name its own code; see the README');
    }
    final ServerSocket server;
    try {
      server = await _bind(socket);
    } on Object {
      record.close();
      rethrow;
    }
    final service = LogbookService._(
      record,
      senders,
      socket,
      server,
      uidOf,
      reader,
      readDriverProcess,
      now,
    );
    // Everything after the first bind fails into one place, which closes
    // the record and what this start bound, and only that: a read socket
    // another service listens on is never bound here, so it is left alone.
    // Nothing listens yet, so unbinding answers no one.
    ServerSocket? readServer;
    try {
      if (readSocket != null) {
        final bound = readServer = await _bind(readSocket);
        if (othersMayConnect(readSocket)) {
          throw StateError(
            'users outside its group may connect to ${readSocket.path}',
          );
        }
        service
          .._readServer = bound
          .._readSocket = readSocket
          .._reads = ReadSocket(_Readers(service), reader);
      }
      service._load();
      service._healStarted();
      service._append(Kind.started, service._lastStarted, senders.bytes);
      service._append(
        Kind.kindsEachUserMaySend,
        null,
        _bodyOf(service._kindsEachUserMaySendEntry()!),
      );
      service._recordMissingUids();
    } on Object {
      // Both listeners are released before any file is touched, so a file
      // that cannot be removed leaves no socket bound.
      await service._server.close();
      await readServer?.close();
      _removeLeftSocket(socket);
      if (readServer != null) _removeLeftSocket(readSocket!);
      record.close();
      rethrow;
    }
    // Readers are answered only once this run's `started` exists, which
    // every read record names.
    if ((service._readServer, service._reads) case (
      final server?,
      final reads?,
    )) {
      server.listen(reads.serve);
    }
    service._server.listen(service._serve);
    return service;
  }

  /// `ECONNREFUSED` on this system: a socket file nothing listens on.
  static final _connectionRefused = Platform.isMacOS ? 61 : 111;

  /// Removes [socket], whose listener this start has closed. One that cannot
  /// be removed is left: nothing listens on it, so the next start replaces
  /// it, and the error that stopped this start is the one its caller sees.
  static void _removeLeftSocket(File socket) {
    try {
      if (socket.existsSync()) socket.deleteSync();
    } on FileSystemException {
      return;
    }
  }

  static Future<ServerSocket> _bind(File socket) async {
    final address = InternetAddress(
      socket.path,
      type: InternetAddressType.unix,
    );
    if (socket.existsSync()) {
      try {
        (await Socket.connect(address, 0)).destroy();
        throw StateError('a service is already listening on ${socket.path}');
      } on SocketException catch (e) {
        // Only a refused connection says nothing listens. Any other failure
        // (permission denied, say) may hide a live service, whose socket is
        // not this start's to remove.
        if (e.osError?.errorCode != _connectionRefused) {
          throw StateError(
            'cannot tell whether a service listens on '
            '${socket.path}: $e',
          );
        }
        socket.deleteSync();
      }
    }
    return ServerSocket.bind(address, 0);
  }

  /// Stops listening, ends its subscribers, removes the sockets
  /// and closes the logbook.
  Future<void> close() async {
    _closing = true;
    // A copy: destroying one ends its _serve, which removes it from the set.
    for (final socket in _accepted.toList()) {
      socket.destroy();
    }
    await _server.close();
    await _readServer?.close();
    _reads?.close();
    for (final process in _liveProcess.values) {
      process.close();
    }
    _liveProcess.clear();
    for (final socket in [_socket, ?_readSocket]) {
      if (socket.existsSync()) socket.deleteSync();
    }
    record.close();
  }

  /// Reads the entries back, and the chains from their headers. An entry
  /// with no header is in no chain, and no entry can name it as previous,
  /// but `get` still finds it. A hole starts a chain of its own, which the
  /// entries naming it join. An entry that cannot join its chain still
  /// closes what it closes.
  void _load() {
    _recorded = 0;
    _position.clear();
    _holes.clear();
    _chainOf.clear();
    _tipOf.clear();
    _order.clear();
    _at.clear();
    _entries.clear();
    _head = EntryHash.origin;
    _lastStarted = null;
    _trajectories.clear();
    _ownerOf.clear();
    _endedMissions.clear();
    _closedTrajectories.clear();
    _attaching = {};
    _decisionOn.clear();
    _driversReading.clear();
    _admittedTo.clear();
    _kindsHeld.clear();
    _expectedVersion.clear();
    _versionDriverOf.clear();
    _openTakes.clear();
    _uids.clear();
    final entries = File('${record.dir.path}/entries');
    if (!entries.existsSync()) return;
    final raw = entries.readAsBytesSync();
    for (var at = 0; at + RecordEntry.length <= raw.length;) {
      final bytes = Uint8List.sublistView(raw, at, at += RecordEntry.length);
      final entry = RecordEntry.parse(bytes)!.object;
      _head = EntryHash.of(bytes);
      _entries[entry] = bytes;
      _position[entry] = _recorded++;
      final Uint8List? object;
      try {
        object = record.get(entry);
      } on CorruptObject {
        _hole(entry);
        continue;
      }
      if (object == null) {
        _hole(entry);
        continue;
      }
      final header = _Header.parse(object);
      if (header == null) continue;
      _index(entry, header);
      final previous = header.previous;
      if (previous == null || _isTip(previous)) {
        _link(entry, previous);
        _own(entry, header, object);
      } else {
        _close(header.kind, _bodyOf(object));
      }
    }
    for (final trajectory in _trajectories.values) {
      if (trajectory.uidsRecorded) continue;
      trajectory
        ..loopUser = _uid(trajectory.names.loopUser)
        ..suit = _uid(trajectory.names.suit);
    }
  }

  /// Whether a take of an `Allow` to [driver] on [trajectory] has nothing
  /// after it yet: its driver may still need to read, after close.
  /// A take its suit can no longer extend, once the suit is a later
  /// trajectory's suit, keeps nothing open.
  bool _hasOpenTake(_Trajectory trajectory, DriverName driver) =>
      _openTakes.any(
        (chain) =>
            chain.driver == driver &&
            switch (chain.trajectoryOwner) {
              _OwnedByTrajectory(trajectory: final t) => t == trajectory,
              _NoTrajectory() || _OwnerUnread() => false,
            } &&
            switch (chain.taken) {
              _Take() =>
                _refuseOnceDriversSuitIsALaterTrajectorys(chain) == null,
              null => false,
            },
      );

  /// Whether [trajectory] is still open: its mission not ended, itself not
  /// closed.
  bool _open(_Trajectory trajectory) =>
      !_endedMissions.contains(trajectory.mission) &&
      !_closedTrajectories.contains(trajectory.id);

  /// The `users-assigned-uids` entry that records [trajectory]'s users as
  /// they are now; null when either cannot be found.
  Uint8List? _uidsEntry(_Trajectory trajectory) =>
      switch ((trajectory.loopUser, trajectory.suit)) {
        (final loopUser?, final suit?) => _entryBytes(
          OwnershipKind.usersAssignedUids.kind,
          null,
          _UsersAssignedUids(trajectory.assignment, loopUser, suit).encode(),
        ),
        _ => null,
      };

  /// Records the uids of the trajectory the `users-assigned-to-trajectory`
  /// [assignment], just added, roots: those the checks just found for it. A
  /// failed add leaves them unrecorded until the next start, and the
  /// assignment stands.
  void _recordUids(ObjectId assignment) {
    // _own just made the assignment's chain its trajectory's.
    final trajectory = (_ownerOf[assignment]! as _OwnedByTrajectory).trajectory;
    trajectory
      ..loopUser = _uid(trajectory.names.loopUser)
      ..suit = _uid(trajectory.names.suit);
    final bytes = _uidsEntry(trajectory);
    if (bytes == null) return;
    try {
      _append(OwnershipKind.usersAssignedUids.kind, null, _bodyOf(bytes));
    } on FileSystemException {
      _load();
    }
  }

  /// Records the uids of every open trajectory that has none recorded, as
  /// they are found now: one assigned before the service recorded uids, or
  /// whose `users-assigned-uids` a crash lost. Keeps lost bytes it can
  /// write again rather than adding them twice.
  void _recordMissingUids() {
    for (final trajectory in _trajectories.values.toList()) {
      if (trajectory.uidsRecorded || !_open(trajectory)) continue;
      final bytes = _uidsEntry(trajectory);
      if (bytes == null) continue;
      final id = ObjectId.of(bytes);
      if (_holes.contains(id)) {
        if (record.keep(bytes)) _load();
      } else if (!_entries.containsKey(id)) {
        _append(OwnershipKind.usersAssignedUids.kind, null, _bodyOf(bytes));
      }
    }
  }

  /// Records [entry], whose bytes are lost, as a hole starting its own chain.
  void _hole(ObjectId entry) {
    _holes.add(entry);
    _chainOf[entry] = entry;
    _tipOf[entry] = entry;
    _ownerOf[entry] = _OwnerUnread(entry);
  }

  /// The hole that may have extended the chain [start] begins: [start]
  /// itself when it is one, or else the first hole after the chain's tip.
  /// Null when no hole can be on the chain: one of its entries came after
  /// every hole and named the entry before it.
  ObjectId? _holeOn(ObjectId start) {
    if (_holes.contains(start)) return start;
    final tip = _position[_tipOf[start]!]!;
    for (final hole in _holes) {
      if (_position[hole]! > tip) return hole;
    }
    return null;
  }

  /// Keeps the bytes of a `started` entry a crash lost between recording it
  /// and keeping them. Nobody else holds them to send again, but they are
  /// this start's table after the `started` before, when the table has not
  /// changed.
  void _healStarted() {
    final bytes = _entryBytes(Kind.started, _lastStarted, _senders.bytes);
    if (_holes.contains(ObjectId.of(bytes)) && record.keep(bytes)) _load();
    if (_kindsEachUserMaySendEntry() case final kinds?
        when _holes.contains(ObjectId.of(kinds)) && record.keep(kinds)) {
      _load();
    }
  }

  /// The `kinds-each-user-may-send` entry for the last `started`, under this
  /// start's table: the kinds each user may send, by the uids the table
  /// found. Null when the logbook holds no `started`.
  Uint8List? _kindsEachUserMaySendEntry() => switch (_lastStarted) {
    final started? => _entryBytes(
      Kind.kindsEachUserMaySend,
      null,
      KindsEachUserMaySend.of(started, _senders._kinds).encode(),
    ),
    null => null,
  };

  void _index(ObjectId entry, _Header header) {
    _at[entry] = _order.length;
    _order.add(_Indexed(entry, header));
    _kindsHeld.add(header.kind);
  }

  /// The kind of [entry], which the logbook holds with a header.
  Kind _kindOf(ObjectId entry) => _order[_at[entry]!].header.kind;

  /// Indexes and links [bytes], just added as the 96 bytes [link], and moves
  /// each subscriber on to it.
  void _added(EntryHash link, _Header header, Uint8List bytes) {
    final entry = ObjectId.of(bytes);
    final raw = RecordEntry(_head, record.codeHash, entry).encode();
    if (EntryHash.of(raw) == link) {
      _position[entry] = _recorded++;
      _entries[entry] = raw;
      _head = link;
      _index(entry, header);
      _link(entry, header.previous);
      _own(entry, header, bytes);
    } else {
      // Something else wrote to the logbook since: read it all back.
      _load();
    }
    _reads?.added();
  }

  /// What [entry], just linked after [previous], does to a decision chain's
  /// take: a take as the first extension of an `Allow` hands the chain to its
  /// user, and any entry after the take ends it.
  void _advanceTake(
    ObjectId entry,
    ObjectId previous,
    OwnershipKind? ownership,
    Uint8List body,
  ) {
    final start = _chainOf[entry];
    if (_ownerAt(start) case final _DecisionChain chain) {
      final taken = chain.taken;
      if (taken == null) {
        if (ownership == OwnershipKind.take &&
            previous == start &&
            chain.allow != null) {
          if (TakeBody.parse(body) case final take?) {
            chain.taken = _Take(entry, take.user);
            _openTakes.add(chain);
          }
        }
      } else if (taken.open && previous == taken.entry) {
        taken.open = false;
        _openTakes.remove(chain);
      }
    }
  }

  /// What [entry], just linked, does to who owns which chain: a
  /// `users-assigned-to-trajectory` root hands its chain to a trajectory, an
  /// attached root or a decision joins its parent's trajectory (a decision
  /// is registered by its own body even when that trajectory is not read), a
  /// `mission-ended` closes a mission, and a `started` sets the kinds that
  /// attach. The same for an
  /// entry added now and one read back, so a restart refuses what the live
  /// service did. Whatever it cannot read was refused when it was sent, and
  /// owns nothing.
  void _own(ObjectId entry, _Header header, Uint8List bytes) {
    final body = _bodyOf(bytes);
    final kind = header.kind;
    final ownership = OwnershipKind.of(kind);
    // Before anything that reads the kind, so every entry after a take ends
    // it, whatever its kind.
    if (header.previous case final previous?) {
      _advanceTake(entry, previous, ownership, body);
    }
    if (_close(kind, body)) return;
    if (kind == Kind.eventAdmittedToMission) _admit(entry, body);
    if (header.previous == null && kind.writtenOnlyByService) {
      _ownerOf[entry] = const _ServiceChain();
    }
    if (kind == Kind.started) {
      _attaching = SenderTable.attachingIn(body);
      _lastStarted = entry;
    } else if (ownership == OwnershipKind.driverVersionExpected) {
      if (DriverVersionExpectedBody.parse(body) case final expected?) {
        _expectedVersion[expected.driver] = (
          version: expected.version,
          entry: entry,
        );
        _versionDriverOf[entry] = expected.driver;
      }
    } else if (header.previous != null) {
      return;
    } else if (ownership == OwnershipKind.decisionOnAction) {
      // Registered from its own body, so losing the bytes of the entry it
      // decides on, or of that entry's trajectory, never unregisters it.
      if (DecisionBody.parse(body) case DecisionBody(
        :final proposal,
        :final head,
      )) {
        final trajectoryOwner = _trajectoryOwnerAt(_chainOf[proposal]);
        final allow = switch (head) {
          final AllowHead allow => allow,
          DenyHead() => null,
        };
        _ownerOf[entry] = _DecisionChain(proposal, trajectoryOwner, allow);
        _decisionOn.putIfAbsent(proposal, () => entry);
        if ((allow, trajectoryOwner) case (
          AllowHead(:final driver, :final reads),
          _OwnedByTrajectory(:final trajectory),
        )) {
          for (final read in reads) {
            (_driversReading[read] ??= {}).add((
              driver: driver,
              trajectory: trajectory.id,
            ));
          }
        }
      }
    } else if (OwnershipKind.of(kind) ==
        OwnershipKind.usersAssignedToTrajectory) {
      if (_UsersAssigned.parse(body) case final a?) {
        final trajectory = _Trajectory(a.trajectory, a.mission, entry, (
          loopUser: a.loopUser,
          suit: a.suit,
        ));
        _trajectories[a.trajectory] = trajectory;
        _ownerOf[entry] = _OwnedByTrajectory(trajectory);
      }
    } else if (OwnershipKind.of(kind) == OwnershipKind.usersAssignedUids) {
      // The first one for an assignment holds; any later one changes nothing.
      if (_UsersAssignedUids.parse(body) case final uids?) {
        if (_ownerOf[uids.assignment] case _OwnedByTrajectory(:final trajectory)
            when trajectory.assignment == uids.assignment &&
                !trajectory.uidsRecorded) {
          trajectory
            ..loopUser = uids.loopUser
            ..suit = uids.suit
            ..uidsRecorded = true;
        }
      }
    } else if (_attaching.contains(kind)) {
      if (_parentIn(body) case final parent?) {
        _ownerOf[entry] = _trajectoryOwnerAt(_chainOf[parent]);
      }
    }
  }

  /// Records what [admission], an `event-admitted-to-mission` with [body],
  /// admits to a trajectory: itself, and the one entry its `event` names.
  void _admit(ObjectId admission, Uint8List body) {
    final admitted = AdmissionTrajectory.parse(body);
    if (admitted == null) return;
    final to = admitted.trajectoryOf(admission);
    if (to == null) return;
    final trajectory = _TrajectoryId.of(to);
    for (final entry in [admission, admitted.event]) {
      (_admittedTo[entry] ??= {}).add(trajectory);
    }
  }

  /// Whether an `Allow` on [trajectory] may list [entry]: it is on a chain
  /// [trajectory] owns, or it is admitted to [trajectory] and on a chain no
  /// trajectory owns. An admission never reaches another trajectory's
  /// chain, a decision's or the service's.
  bool _readableOn(_TrajectoryId trajectory, ObjectId entry) =>
      switch (_ownerAt(_chainOf[entry])) {
        _OwnedByTrajectory(trajectory: final owner) => owner.id == trajectory,
        _NoTrajectory() => _admittedTo[entry]?.contains(trajectory) ?? false,
        _DecisionChain() || _ServiceChain() || _OwnerUnread() => false,
      };

  /// The owner of the chain [start] begins; [_NoTrajectory] for no chain,
  /// as for an entry with no header.
  _ChainOwner _ownerAt(ObjectId? start) =>
      _ownerOf[start] ?? const _NoTrajectory();

  /// The trajectory the chain [start] begins belongs to: a decision's chain
  /// belongs to its proposal's.
  _TrajectoryOwner _trajectoryOwnerAt(ObjectId? start) =>
      switch (_ownerAt(start)) {
        _DecisionChain(:final trajectoryOwner) => trajectoryOwner,
        _ServiceChain() => const _NoTrajectory(),
        final _TrajectoryOwner owner => owner,
      };

  /// Closes what a `mission-ended` or `trajectory-closed` with [body] names.
  /// Whether [kind] is one of them.
  bool _close(Kind kind, Uint8List body) {
    switch (OwnershipKind.of(kind)) {
      case OwnershipKind.missionEnded:
        if (_MissionId.missionEndedIn(body) case final mission?) {
          _endedMissions.add(mission);
        }
        return true;
      case OwnershipKind.trajectoryClosed:
        if (_TrajectoryId.trajectoryClosedIn(body) case final trajectory?) {
          _closedTrajectories.add(trajectory);
        }
        return true;
      case OwnershipKind.usersAssignedToTrajectory ||
          OwnershipKind.usersAssignedUids ||
          OwnershipKind.decisionOnAction ||
          OwnershipKind.take ||
          OwnershipKind.driverVersionExpected ||
          null:
        return false;
    }
  }

  /// Why [user] may not extend a chain [trajectory] owns; null when it may.
  /// Ownership first, so only the chain's owner is told its mission or
  /// trajectory.
  WriteRefusal? _owned(UserId user, _Trajectory trajectory) =>
      switch (trajectory) {
        _ when trajectory.loopUser != user => const RefusedWithoutDetail(
          .notOwner,
        ),
        _ => _refuseOnceEnded(trajectory),
      };

  /// Why nothing more goes on [trajectory]: its mission ended or it closed.
  /// Null while it is open.
  WriteRefusal? _refuseOnceEnded(_Trajectory trajectory) =>
      switch (trajectory) {
        _ when _endedMissions.contains(trajectory.mission) =>
          RefusedMissionEnded(trajectory.mission.asObjectId),
        _ when _closedTrajectories.contains(trajectory.id) =>
          RefusedTrajectoryClosed(trajectory.id.asObjectId),
        _ => null,
      };

  /// Why [user], whom an `attaches-as:` line names, may not attach a root to
  /// an entry on the chain [start] begins, on [trajectory]; null when it may.
  ///
  /// Under an `Allow` only the user whose take took it may, from its live
  /// driver process, so no driver writes under another's call, and only
  /// until an entry follows the take. A driver's user may attach nowhere
  /// else. A hole after the chain's tip may be the take, or the entry that
  /// ended it.
  WriteRefusal? _refuseAttachingAs(
    UserId user,
    ObjectId start,
    _Trajectory trajectory,
    _SenderProcess process,
  ) {
    final driver = _senders.driverOf(user)?.driver;
    final allowed = switch (_ownerAt(start)) {
      final _DecisionChain chain when chain.allow != null => chain,
      _DecisionChain() ||
      _ServiceChain() ||
      _NoTrajectory() ||
      _OwnedByTrajectory() ||
      _OwnerUnread() => null,
    };
    if (allowed == null) {
      if (driver != null) return const RefusedWithoutDetail(.notOwner);
      return _refuseOnceEnded(trajectory);
    }
    return _refuseUnlessTaker(user, start, allowed, trajectory, process);
  }

  /// Why [user] may not act under [allowed], the `Allow` that starts the chain
  /// [start], on [trajectory]; null when it may: its take took the `Allow` and
  /// nothing follows it, it is still a user of the `Allow`'s driver, and
  /// [process] is its live driver process.
  WriteRefusal? _refuseUnlessTaker(
    UserId user,
    ObjectId start,
    _DecisionChain allowed,
    _Trajectory trajectory,
    _SenderProcess process,
  ) {
    final driver = _senders.driverOf(user)?.driver;
    final taken = allowed.taken;
    if (taken == null && driver == allowed.driver) {
      if (_holeOn(start) case final hole?) return RefusedHole(hole);
    }
    if (taken == null || taken.user != user || !taken.open) {
      return const RefusedWithoutDetail(.notOwner);
    }
    if (driver != allowed.driver) {
      return const RefusedWithoutDetail(.notAUserOfTheDriver);
    }
    if (_refuseOnceEnded(trajectory) case final refusal?) return refusal;
    if (_holeOn(start) case final hole?) return RefusedHole(hole);
    return _refuseDriverProcess(user, process);
  }

  /// Why [user] may not extend [chain], a decision's chain, with an entry
  /// that is not a take; null when it may. Another decision on it
  /// ([decides]) is a second decision on its proposal.
  ///
  /// Until a take, the chain is the flight director's: any user the sender table in
  /// force lets send a decision, which a restart can read back where it
  /// cannot read who sent one. Its [firstExtension] of an `Allow` ends it
  /// untaken, so it is accepted only once no take can be: the trajectory
  /// closed, its mission ended, or the logbook's clock past `valid-until`.
  /// Before that it is `not-yet`.
  ///
  /// After a take, the chain is the taking user's, written by its live
  /// driver process (see [_refuseDriverProcess]). Once no `driver:` line
  /// gives that user the chain's driver, the user may write nothing, and the
  /// flight director may end the take. A trajectory closing never freezes
  /// the chain, so whatever began can report, until the driver's suit is a
  /// later trajectory's (see [_refuseOnceDriversSuitIsALaterTrajectorys]);
  /// then nothing more extends it, and an unended take on a closed
  /// trajectory is its record.
  WriteRefusal? _extendDecision(
    UserId user,
    bool decides,
    _DecisionChain chain, {
    required bool firstExtension,
    required _SenderProcess process,
  }) {
    if (decides) return RefusedDecidedAgain(chain.proposal);
    final flightDirector = _senders.allows(
      user,
      OwnershipKind.decisionOnAction.kind,
    );
    final taken = chain.taken;
    if (taken == null) {
      if (!flightDirector) return const RefusedWithoutDetail(.notOwner);
      if (chain.allow case final allow? when firstExtension) {
        final ended = switch (chain.trajectoryOwner) {
          _OwnedByTrajectory(:final trajectory) => !_open(trajectory),
          _NoTrajectory() || _OwnerUnread() => false,
        };
        if (!ended && !_now().isAfter(allow.validUntil)) {
          return const RefusedWithoutDetail(.notYet);
        }
      }
      return null;
    }
    final stillTheDrivers =
        _senders.driverOf(taken.user)?.driver == chain.allow?.driver;
    if (user == taken.user) {
      if (!stillTheDrivers) {
        return const RefusedWithoutDetail(.notAUserOfTheDriver);
      }
      if (_refuseOnceDriversSuitIsALaterTrajectorys(chain)
          case final refusal?) {
        return refusal;
      }
      return _refuseDriverProcess(user, process);
    }
    if (flightDirector && !stillTheDrivers) return null;
    return const RefusedWithoutDetail(.notOwner);
  }

  /// Why nothing may extend [chain], a taken decision chain, any longer:
  /// its driver's suit, as a `suit-driver:` line names it, is the suit of
  /// a trajectory later than the chain's. Null when it may, or no line names
  /// the driver. While the chain's trajectory is open the take may finish:
  /// a suit in use by an open trajectory is no other trajectory's. Once it
  /// has closed or its mission ended, that is the reason given. A lost
  /// later assignment is held by the hole check every extension makes:
  /// nothing on [chain] can come after it, since this refuses what would.
  /// When the chain's trajectory is in lost bytes, whether its suit is a
  /// later one's cannot be known, so that hole holds the take until it
  /// heals.
  WriteRefusal? _refuseOnceDriversSuitIsALaterTrajectorys(
    _DecisionChain chain,
  ) {
    final suit = switch (chain.driver) {
      final driver? => _senders.suitOf(driver),
      null => null,
    };
    if (suit == null) return null;
    final _Trajectory trajectory;
    switch (chain.trajectoryOwner) {
      case _OwnedByTrajectory(trajectory: final owner):
        trajectory = owner;
      case _OwnerUnread(:final hole):
        return RefusedHole(hole);
      case _NoTrajectory():
        return null;
    }
    if (_open(trajectory) || !_isSuitOfALaterTrajectory(trajectory, suit)) {
      return null;
    }
    return _endedMissions.contains(trajectory.mission)
        ? RefusedMissionEnded(trajectory.mission.asObjectId)
        : RefusedTrajectoryClosed(trajectory.id.asObjectId);
  }

  /// Whether [suit] is the suit of a trajectory later than [trajectory].
  /// Never under a `one-user:` line, where every trajectory shares its suit.
  bool _isSuitOfALaterTrajectory(_Trajectory trajectory, UserId suit) {
    if (_senders._oneUser != null) return false;
    final assigned = _position[trajectory.assignment]!;
    return _trajectories.values.any(
      (later) => later.suit == suit && _position[later.assignment]! > assigned,
    );
  }

  /// Why [user] may not take with a `take` naming [previous] and carrying
  /// [body]; null when it may. A take is the first extension of an `Allow`,
  /// by a user of the `Allow`'s driver. The tip is checked before the take is
  /// read, so a driver of several units that loses a race hears `not-tip`.
  /// Past `valid-until` it is `expired`, whatever holes follow. Then the
  /// sender must be the user's live driver process, running the driver's
  /// expected version, which a hole after the latest readable one leaves
  /// unknown (`hole`).
  WriteRefusal? _refuseTake(
    UserId user,
    ObjectId? previous,
    Uint8List body,
    _SenderProcess process,
  ) {
    if (previous == null) {
      return const RefusedWithoutDetail(.kindMayNotBeRoot);
    }
    final start = _chainOf[previous]!;
    final _DecisionChain chain;
    switch (_ownerAt(start)) {
      case final _DecisionChain decision when previous == start:
        chain = decision;
      case _OwnerUnread(:final hole):
        return RefusedHole(hole);
      case _DecisionChain() ||
          _ServiceChain() ||
          _NoTrajectory() ||
          _OwnedByTrajectory():
        return const RefusedWithoutDetail(.kindMayNotFollow);
    }
    final allow = chain.allow;
    if (allow == null || _senders.driverOf(user)?.driver != allow.driver) {
      return const RefusedWithoutDetail(.notAUserOfTheDriver);
    }
    final tip = _tipOf[start]!;
    if (tip != previous) return RefusedNotTip(tip);
    final take = TakeBody.parse(body);
    if (take == null) return const RefusedWithoutDetail(.takeBody);
    if (take.user != user) {
      return const RefusedWithoutDetail(.takeUserNotSender);
    }
    if (_now().isAfter(allow.validUntil)) {
      return const RefusedWithoutDetail(.expired);
    }
    switch (chain.trajectoryOwner) {
      case _OwnedByTrajectory(:final trajectory):
        // Ownership first, so only the trajectory's suit is told it closed.
        if (_senders.suitOf(allow.driver) case final suit?
            when trajectory.suit != suit ||
                _isSuitOfALaterTrajectory(trajectory, suit)) {
          return const RefusedWithoutDetail(.notOwner);
        }
        if (_endedMissions.contains(trajectory.mission)) {
          return RefusedMissionEnded(trajectory.mission.asObjectId);
        }
        if (_closedTrajectories.contains(trajectory.id)) {
          return RefusedTrajectoryClosed(trajectory.id.asObjectId);
        }
      case _OwnerUnread(:final hole):
        return RefusedHole(hole);
      case _NoTrajectory():
        return const RefusedWithoutDetail(.parentUnowned);
    }
    if (_refuseDriverProcess(user, process) case final refusal?) {
      return refusal;
    }
    final running = switch (process.read) {
      DriverProcessRead(:final version) => version,
      DriverProcessUnread() => null,
    };
    final (version: expected, :lostAfter) = _expectedFor(allow.driver);
    if (lostAfter != null) return RefusedHole(lostAfter);
    if (running == null || expected == null || !running.matches(expected)) {
      return const RefusedWithoutDetail(.wrongVersion);
    }
    return null;
  }

  /// The version [driver]'s processes must run, as its latest readable
  /// `driver-version-expected` says, or null when there is none. A hole
  /// after that entry may be a later one whose bytes are lost, so
  /// `lostAfter` names the first such hole, and the version is not known.
  ({DriverVersion? version, ObjectId? lostAfter}) _expectedFor(
    DriverName driver,
  ) {
    final expected = _expectedVersion[driver];
    return (
      version: expected?.version,
      lostAfter: _firstHoleAfter(expected?.entry),
    );
  }

  /// The first hole after [entry] in the logbook, or after nothing when
  /// [entry] is null: a hole's kind and chain are in its lost bytes, so it
  /// may be any entry that would follow [entry].
  ObjectId? _firstHoleAfter(ObjectId? entry) {
    final after = entry == null ? -1 : _position[entry]!;
    return _holes.where((hole) => _position[hole]! > after).firstOrNull;
  }

  /// The latest entry on a chain [trajectory] owns, its assignment at the
  /// earliest. The logbook accepted it, so no hole before it is the
  /// trajectory's close or its mission's end: either would have refused it.
  /// A decision's chain is not counted, since a take outlives a close.
  ObjectId _latestOwnedBy(_Trajectory trajectory) {
    if (_holes.isEmpty) return trajectory.assignment;
    final assigned = _position[trajectory.assignment]!;
    for (var at = _order.length - 1; at >= 0; at--) {
      final entry = _order[at].entry;
      if (_position[entry]! <= assigned) break;
      if (_ownerAt(_chainOf[entry])
          case _OwnedByTrajectory(trajectory: final owner)
          when owner.id == trajectory.id) {
        return entry;
      }
    }
    return trajectory.assignment;
  }

  /// The earlier of the entries whose ids are [trajectory] and [mission];
  /// null unless the logbook holds both. The docking station names a
  /// trajectory or mission by the entry that started it, so its close or
  /// end comes after that entry; without both, any hole may be one.
  ObjectId? _earlierNamed(ObjectId trajectory, ObjectId mission) {
    final (t, m) = (_position[trajectory], _position[mission]);
    if (t == null || m == null) return null;
    return t <= m ? trajectory : mission;
  }

  /// Why [process], sent by [user], is not [user]'s live driver process;
  /// null when it is, or may become it. It must be running in the unit
  /// [user]'s `driver:` line names. While the process [user] last wrote from
  /// is alive, or its life cannot be read, no other may write for [user].
  /// Once it has ended, the next one takes its place on its first accepted
  /// write.
  WriteRefusal? _refuseDriverProcess(UserId user, _SenderProcess process) {
    final unit = _senders.driverOf(user)?.unit;
    final ProcessLife life;
    switch (process.read) {
      case DriverProcessRead(unit: final running, process: final sender)
          when running == unit:
        life = sender.life();
      case DriverProcessRead() || DriverProcessUnread():
        return const RefusedWithoutDetail(.notInTheDriverUnit);
    }
    final int pid;
    switch (life) {
      case Alive(pid: final alive):
        pid = alive;
      // Ended since it connected: its write never lands.
      case Ended() || LifeUnknown():
        return const RefusedWithoutDetail(.notInTheDriverUnit);
    }
    final refusal = switch (_liveProcess[user]?.life()) {
      null || Ended() => null,
      Alive(pid: final held) when held == pid => null,
      Alive() ||
      LifeUnknown() => const RefusedWithoutDetail(.takingDriverProcessAlive),
    };
    process.approved = refusal == null;
    return refusal;
  }

  /// After [user]'s write from [process] is accepted: [process] is [user]'s
  /// live driver process from now, unless the one held already is it.
  void _holdDriverProcess(UserId user, _SenderProcess process) {
    if (process.read case DriverProcessRead(process: final sender)) {
      final held = _liveProcess[user];
      if (held != null) {
        if ((held.life(), sender.life())
            case (Alive(pid: final a), Alive(pid: final b)) when a == b) {
          return;
        }
        held.close();
      }
      _liveProcess[user] = sender;
      process.kept = true;
    }
  }

  /// Why [decision], a root, may not attach to the entry it names; null when
  /// it may. It joins that entry's trajectory, and is the entry's only
  /// decision. A deny may attach to an entry of any kind, on any chain or
  /// none, and after close, since it dispatches nothing. An `Allow` needs a
  /// trajectory, and is refused once it is closed or its mission ended. A
  /// hole after the
  /// entry may be a decision on it whose bytes are lost, so none is accepted
  /// until the hole's bytes are sent again. A live permission attaches to an
  /// `Allow` that is not one itself, and to nothing else.
  WriteRefusal? _refuseDecision(DecisionBody decision) {
    final proposal = decision.proposal;
    if (!_entries.containsKey(proposal)) return RefusedUnknown(proposal);
    final livePermission = switch (decision.head) {
      AllowHead(:final liveText) => liveText,
      DenyHead() => false,
    };
    // Before `decided-again`, which then says only that the call has a live
    // permission already.
    if (livePermission && _callAt(proposal) == null) {
      return switch (_ownerAt(_chainOf[proposal])) {
        _OwnerUnread(:final hole) => RefusedHole(hole),
        _DecisionChain() ||
        _ServiceChain() ||
        _NoTrajectory() ||
        _OwnedByTrajectory() => const RefusedWithoutDetail(
          .liveTextNotOnAnAllow,
        ),
      };
    }
    if (_decisionOn.containsKey(proposal)) {
      return RefusedDecidedAgain(proposal);
    }
    // No chain for an entry the logbook holds with no header: a deny may
    // still attach to it; an Allow, needing a trajectory, may not.
    final owner = livePermission
        ? _trajectoryOwnerAt(_chainOf[proposal])
        : _ownerAt(_chainOf[proposal]);
    switch (owner) {
      // An entry on a decision chain (the decision, or what follows it) is
      // that chain's proposal, decided already.
      case _DecisionChain(proposal: final decided):
        return RefusedDecidedAgain(decided);
      // Whether a trajectory owns the chain waits on bytes that are lost.
      case _OwnerUnread(:final hole):
        return RefusedHole(hole);
      case _NoTrajectory() || _OwnedByTrajectory() || _ServiceChain():
    }
    // Before any final word: a later hole may be a decision on it.
    final at = _position[proposal]!;
    for (final hole in _holes) {
      if (_position[hole]! > at) return RefusedHole(hole);
    }
    // A deny dispatches nothing, so it needs no trajectory, open or not.
    if (decision.head case AllowHead(:final reads)) {
      if (owner case _OwnedByTrajectory(:final trajectory)) {
        if (_endedMissions.contains(trajectory.mission)) {
          return RefusedMissionEnded(trajectory.mission.asObjectId);
        }
        if (_closedTrajectories.contains(trajectory.id)) {
          return RefusedTrajectoryClosed(trajectory.id.asObjectId);
        }
        for (final read in reads) {
          if (_refuseRead(read, trajectory) case final refusal?) {
            return refusal;
          }
        }
      } else {
        return const RefusedWithoutDetail(.parentUnowned);
      }
    }
    return null;
  }

  /// Why an `Allow` on [trajectory] may not list [read] in its `reads`
  /// lines; null when it may (see [_readableOn]). An `Allow` never lets its
  /// driver read another trajectory's entries, a decision's chain, or the
  /// service's. A hole after [read] may be the admission that names it.
  WriteRefusal? _refuseRead(ObjectId read, _Trajectory trajectory) {
    if (_holes.contains(read)) return RefusedHole(read);
    if (!_entries.containsKey(read)) return RefusedUnknown(read);
    if (_readableOn(trajectory.id, read)) return null;
    return switch (_ownerAt(_chainOf[read])) {
      _OwnerUnread(:final hole) => RefusedHole(hole),
      _NoTrajectory() => switch (_firstHoleAfter(read)) {
        final hole? => RefusedHole(hole),
        null => RefusedReadsNotOnTrajectory(read),
      },
      _OwnedByTrajectory() ||
      _DecisionChain() ||
      _ServiceChain() => RefusedReadsNotOnTrajectory(read),
    };
  }

  /// Why [header], sent by [user], breaks a trajectory's ownership; null when it
  /// does not. Called before the tip check, so a previous entry is one the
  /// logbook holds but not necessarily its chain's tip.
  WriteRefusal? _ownership(
    UserId user,
    _Header header,
    Uint8List request,
    _SenderProcess process,
  ) {
    final body = _bodyOf(request);
    final kind = header.kind;
    final ownership = OwnershipKind.of(kind);
    if (kind == Kind.eventAdmittedToMission &&
        AdmissionTrajectory.parse(body) == null) {
      return const RefusedWithoutDetail(.eventAdmittedToMissionBody);
    }
    final WriteRefusal? unreadableBody = switch (ownership) {
      OwnershipKind.missionEnded =>
        _MissionId.missionEndedIn(body) == null
            ? const RefusedWithoutDetail(.missionEndedBody)
            : null,
      OwnershipKind.trajectoryClosed =>
        _TrajectoryId.trajectoryClosedIn(body) == null
            ? const RefusedWithoutDetail(.trajectoryClosedBody)
            : null,
      OwnershipKind.driverVersionExpected =>
        DriverVersionExpectedBody.parse(body) == null
            ? const RefusedWithoutDetail(.driverVersionExpectedBody)
            : null,
      // No sender may send a `users-assigned-uids`: the table refuses it. A
      // take's body is read once its chain says whose it may be.
      OwnershipKind.usersAssignedToTrajectory ||
      OwnershipKind.usersAssignedUids ||
      OwnershipKind.decisionOnAction ||
      OwnershipKind.take ||
      null => null,
    };
    if (unreadableBody != null) return unreadableBody;
    if (ownership == OwnershipKind.take) {
      return _refuseTake(user, header.previous, body, process);
    }
    if (kind == Kind.driverProcessServing ||
        kind == Kind.driverProcessStopped) {
      // Who may speak for a driver: a user the `driver:` line gives it.
      final named = DriverHeadedBody.parse(body);
      if (named == null) return const RefusedWithoutDetail(.driverLine);
      if (_senders.driverOf(user)?.driver != named.driver) {
        return const RefusedWithoutDetail(.notAUserOfTheDriver);
      }
    }
    final decides = ownership == OwnershipKind.decisionOnAction;
    final DecisionBody? decision;
    if (decides) {
      decision = DecisionBody.parse(body);
      if (decision == null) return const RefusedWithoutDetail(.decisionBody);
    } else {
      decision = null;
    }
    final assigns = ownership == OwnershipKind.usersAssignedToTrajectory;
    final outcome = kind == Kind.outcomeOfProposedAction;
    if (header.previous case final previous?) {
      // Only ever a root, so each one went through the attach rules.
      if (_senders.attachesAs(kind)) {
        return const RefusedWithoutDetail(.kindMayNotFollow);
      }
      if (assigns) return const RefusedWithoutDetail(.usersAssignedNotRoot);
      if (ownership == OwnershipKind.driverVersionExpected) {
        return _refuseVersionFollowing(previous, body);
      }
      final start = _chainOf[previous]!;
      return switch (_ownerAt(start)) {
        final _DecisionChain chain => _extendDecision(
          user,
          decides,
          chain,
          firstExtension: previous == start,
          process: process,
        ),
        // Who may extend it, and whether it is a decision chain, waits on
        // bytes that are lost.
        _OwnerUnread(:final hole) => RefusedHole(hole),
        _ when decides => const RefusedWithoutDetail(.decisionNotRoot),
        // An outcome extends a decision's chain, through its owner, or
        // nothing.
        _ when outcome => const RefusedWithoutDetail(.outcomeNotRoot),
        // Whatever the table says: the service writes these chains alone.
        _ServiceChain() => const RefusedWithoutDetail(.notOwner),
        _OwnedByTrajectory(:final trajectory) => _owned(user, trajectory),
        // Only what an `extends:` line allows: the previous entry is on a
        // chain whose start is no hole, so the logbook holds its header.
        _NoTrajectory() => _senders.refuseFollowing(kind, _kindOf(previous)),
      };
    }
    if (assigns) {
      return _refuseUsersAssigned(body);
    }
    if (decision != null) return _refuseDecision(decision);
    if (outcome) return const RefusedWithoutDetail(.outcomeNotRoot);
    // An attaching root starts a chain its parent's trajectory owns, which
    // the attach rules below govern, never an `extends:` line.
    // The table in force says so too: `_attaching` is read from the last
    // `started` whose bytes are here, which may be an earlier run's.
    if (!_attaching.contains(kind) && !_senders.attachesAs(kind)) {
      return _senders.refuseRoot(kind);
    }
    final parent = _parentIn(body);
    if (parent == null) return const RefusedWithoutDetail(.noParent);
    final start = _chainOf[parent];
    if (start == null) return RefusedUnknown(parent);
    return switch (_trajectoryOwnerAt(start)) {
      _OwnerUnread(:final hole) => RefusedHole(hole),
      _NoTrajectory() => const RefusedWithoutDetail(.parentUnowned),
      // A hole may be the trajectory's close or its mission's end, which
      // no extension check sees for a new chain.
      _OwnedByTrajectory(:final trajectory) =>
        (_senders.attachesAs(kind)
                ? _refuseAttachingAs(user, start, trajectory, process)
                : _owned(user, trajectory)) ??
            switch (_firstHoleAfter(_latestOwnedBy(trajectory))) {
              final hole? => RefusedHole(hole),
              null => null,
            },
    };
  }

  /// Why a `driver-version-expected` with [body] may not follow [previous]:
  /// only one naming the same driver may come before it, so a driver's
  /// versions are a chain of their own, holding nothing else and no other
  /// driver's versions.
  WriteRefusal? _refuseVersionFollowing(ObjectId previous, Uint8List body) {
    final previousDriver = _versionDriverOf[previous];
    return switch (_ownerAt(_chainOf[previous]!)) {
      _OwnerUnread(:final hole) => RefusedHole(hole),
      _NoTrajectory()
          when previousDriver != null &&
              previousDriver == DriverVersionExpectedBody.parse(body)?.driver =>
        null,
      _NoTrajectory() ||
      _OwnedByTrajectory() ||
      _DecisionChain() ||
      _ServiceChain() => const RefusedWithoutDetail(.kindMayNotFollow),
    };
  }

  /// Why a `users-assigned-to-trajectory` with [body] cannot root a
  /// trajectory's chain: its body is not one, its trajectory was assigned
  /// before, it was closed or its mission ended, a user it names is not one, or an
  /// open trajectory holds either user. A trajectory's two users are never
  /// the same user, and no user is in use by two open trajectories, as
  /// either. Under a `one-user:` line, both users must be that one user,
  /// and its own trajectories may share it; any other open trajectory still
  /// keeps its users to itself.
  WriteRefusal? _refuseUsersAssigned(Uint8List body) {
    final a = _UsersAssigned.parse(body);
    if (a == null) return const RefusedWithoutDetail(.usersAssignedBody);
    if (_trajectories.containsKey(a.trajectory)) {
      return RefusedUsersAssignedAgain(a.trajectory.asObjectId);
    }
    // A trajectory can be closed before its users are assigned.
    if (_closedTrajectories.contains(a.trajectory)) {
      return RefusedTrajectoryClosed(a.trajectory.asObjectId);
    }
    if (_endedMissions.contains(a.mission)) {
      return RefusedMissionEnded(a.mission.asObjectId);
    }
    // A hole's kind is in its lost bytes: it may be this trajectory's close
    // or its mission's end, unless it comes before the entry that names it.
    if (_firstHoleAfter(
          _earlierNamed(a.trajectory.asObjectId, a.mission.asObjectId),
        )
        case final hole?) {
      return RefusedHole(hole);
    }
    final loopUser = _uid(a.loopUser);
    if (loopUser == null) return RefusedNoUser(a.loopUser);
    final suit = _uid(a.suit);
    if (suit == null) return RefusedNoUser(a.suit);
    // The line's user, looked up as the assignment's are, so both sides of
    // the comparison come from one lookup.
    final oneName = _senders._oneUser;
    final one = oneName == null ? null : _uid(oneName);
    if (oneName != null && one == null) return RefusedNoUser(oneName);
    if (one != null) {
      if (loopUser != one) return RefusedNotOneUser(a.loopUser);
      if (suit != one) return RefusedNotOneUser(a.suit);
    } else if (loopUser == suit) {
      return RefusedInUse(a.suit);
    }
    for (final open in _trajectories.values) {
      if (_endedMissions.contains(open.mission) ||
          _closedTrajectories.contains(open.id)) {
        continue;
      }
      // The one user's own trajectories share it by design. Any other open
      // trajectory (one assigned before the line was added) still keeps its
      // users to itself.
      if (one != null && open.loopUser == one && open.suit == one) continue;
      final inUse = {open.loopUser, open.suit};
      if (inUse.contains(loopUser)) return RefusedInUse(a.loopUser);
      if (inUse.contains(suit)) return RefusedInUse(a.suit);
    }
    return null;
  }

  UserId? _uid(UserName user) =>
      _uids.putIfAbsent(user, () => _uidOf(user.wire));

  bool _isTip(ObjectId entry) => switch (_chainOf[entry]) {
    final start? => _tipOf[start] == entry,
    null => false,
  };

  void _link(ObjectId entry, ObjectId? previous) {
    final start = previous == null ? entry : _chainOf[previous]!;
    _chainOf[entry] = start;
    _tipOf[start] = entry;
  }

  void _append(Kind kind, ObjectId? previous, Uint8List rest) {
    final bytes = _entryBytes(kind, previous, rest);
    _added(record.addEntry(bytes), _Header(kind, previous), bytes);
  }

  static Uint8List _entryBytes(Kind kind, ObjectId? previous, Uint8List rest) =>
      Uint8List.fromList([
        ...utf8.encode('$kind\n${previous?.hex ?? '-'}\n'),
        ...rest,
      ]);

  Future<void> _serve(Socket socket) async {
    if (_closing) {
      socket.destroy();
      return;
    }
    _accepted.add(socket);
    final reading = _socketUserReader.read(socket);
    final process = _SenderProcess(() => _readDriverProcess(socket));
    final request = BytesBuilder(copy: false);
    var tooLarge = false;
    try {
      await for (final chunk in socket) {
        if (request.length + chunk.length > maxRequest) {
          tooLarge = true;
          break;
        }
        request.add(chunk);
      }
      // Closed while it was read: the logbook takes nothing more.
      if (_closing) return;
      final bytes = request.takeBytes();
      final answer = tooLarge
          ? const RefusedWithoutDetail(.tooLarge).toLine()
          : LiveTextRequest.starts(bytes)
          ? _passOn(reading, bytes, process).toLine()
          : _answer(reading, bytes, process).toLine();
      socket.add(utf8.encode('$answer\n'));
      await socket.close();
    } on SocketException {
      socket.destroy();
    } finally {
      _accepted.remove(socket);
      process.done();
    }
  }

  /// The chain of [entry] when [entry] is an `Allow` that is not a live
  /// permission, which is what a live permission may attach to; null
  /// otherwise.
  _DecisionChain? _callAt(ObjectId entry) => switch (_ownerAt(entry)) {
    final _DecisionChain chain
        when chain.allow != null && !chain.allow!.liveText =>
      chain,
    _DecisionChain() ||
    _ServiceChain() ||
    _NoTrajectory() ||
    _OwnedByTrajectory() ||
    _OwnerUnread() => null,
  };

  /// Passes the text in [request], a [LiveTextRequest] from the user in
  /// [reading], to the driver listening on its call's live permission, and
  /// records nothing.
  LiveTextAnswer _passOn(
    SocketUserReading reading,
    Uint8List request,
    _SenderProcess process,
  ) {
    if (request.length > LiveTextRequest.maxBytes) {
      return const LiveTextRefused(RefusedWithoutDetail(.tooLarge));
    }
    final live = LiveTextRequest.parse(request);
    if (live == null) {
      return const LiveTextRefused(RefusedWithoutDetail(.liveTextRequest));
    }
    final UserId user;
    switch (reading) {
      case UserRead(user: final read):
        user = read;
      case Unread():
        return const LiveTextRefused(
          RefusedWithoutDetail(.notAUserOfTheDriver),
        );
    }
    if (_refuseLiveText(user, live.call, process) case final refusal?) {
      return LiveTextRefused(refusal);
    }
    _holdDriverProcess(user, process);
    final permission = _decisionOn[live.call];
    return permission != null &&
            (_reads?.passOn(permission, live.text) ?? false)
        ? const LiveTextPassed()
        : const NobodyListening();
  }

  /// Why [user] may not send the live text of [call]; null when it may (see
  /// [_refuseUnlessTaker]). Anything but a call allowed to [user]'s own driver
  /// is `unknown`, held or not, so nothing is told of any other entry.
  WriteRefusal? _refuseLiveText(
    UserId user,
    ObjectId call,
    _SenderProcess process,
  ) {
    final driver = _senders.driverOf(user)?.driver;
    if (driver == null) return const RefusedWithoutDetail(.notAUserOfTheDriver);
    final chain = _callAt(call);
    if (chain == null || chain.driver != driver) return RefusedUnknown(call);
    return switch (chain.trajectoryOwner) {
      _OwnedByTrajectory(:final trajectory) => _refuseUnlessTaker(
        user,
        call,
        chain,
        trajectory,
        process,
      ),
      _OwnerUnread(:final hole) => RefusedHole(hole),
      _NoTrajectory() => const RefusedWithoutDetail(.notOwner),
    };
  }

  /// Whether no more text can pass under the live permission [permission]:
  /// its take or its call's has an entry after it, its call was never taken
  /// and can't be now, or their trajectory has ended. Not while any of that
  /// is in lost bytes.
  bool _liveTextEnded(ObjectId permission) {
    final _DecisionChain chain;
    switch (_ownerAt(permission)) {
      case final _DecisionChain decision:
        chain = decision;
      case _ServiceChain() ||
          _NoTrajectory() ||
          _OwnedByTrajectory() ||
          _OwnerUnread():
        return false;
    }
    if (chain.trajectoryOwner case _OwnedByTrajectory(:final trajectory)
        when !_open(trajectory)) {
      return true;
    }
    // Only a taken permission is listened on, so a take that is not here is
    // in lost bytes.
    if (chain.taken case final taken?) {
      if (!taken.open) return true;
    } else {
      return false;
    }
    final call = chain.proposal;
    return switch (_callAt(call)) {
      _DecisionChain(:final taken?) => !taken.open,
      _DecisionChain() => _tipOf[call] != call,
      null => false,
    };
  }

  /// Checks [request] from the user in [reading] and adds it, all in one
  /// synchronous step, so no other request comes between the check and the
  /// add. A request whose user the kernel did not name is refused with why,
  /// which `WhyUnread` prints on one line. [process] is the sending process,
  /// read only if a check needs it.
  WriteAnswer _answer(
    SocketUserReading reading,
    Uint8List request,
    _SenderProcess process,
  ) {
    final header = _Header.parse(request);
    if (header == null) return const RefusedWithoutDetail(.noHeader);
    final kind = header.kind;
    final UserId user;
    switch (reading) {
      case UserRead(user: final read):
        user = read;
      case Unread(:final why):
        return RefusedKindForUnreadUser(kind, '$why');
    }
    if (!_senders.allows(user, kind)) {
      return RefusedKindForUser(kind, user);
    }
    final entry = ObjectId.of(request);
    if (_holes.contains(entry)) return _heal(request, entry);
    if (_entries.containsKey(entry)) return RefusedDuplicate(entry);
    final previous = header.previous;
    if (previous != null && !_chainOf.containsKey(previous)) {
      return RefusedUnknown(previous);
    }
    // Ownership before the tip, so a sender is only ever told the tip of a
    // chain it may extend.
    if (_ownership(user, header, request, process) case final refusal?) {
      return refusal;
    }
    if (_senders.once(kind)) {
      if (_kindsHeld.contains(kind)) {
        return const RefusedWithoutDetail(.onceKindAgain);
      }
      // A hole's kind is in its lost bytes: it may be the first.
      if (_holes.firstOrNull case final hole?) return RefusedHole(hole);
    }
    if (previous != null) {
      final start = _chainOf[previous]!;
      if (_tipOf[start] != previous) {
        return RefusedNotTip(_tipOf[start]!);
      }
    }
    // After ownership, so a chain that is closed for good says so.
    if (previous != null) {
      if (_holeOn(_chainOf[previous]!) case final hole?) {
        return RefusedHole(hole);
      }
    }
    try {
      _added(record.addEntry(request), header, request);
      if (OwnershipKind.of(kind) == OwnershipKind.usersAssignedToTrajectory) {
        _recordUids(entry);
      }
      if (process.approved) _holdDriverProcess(user, process);
      return EntryAdded(entry);
    } on FileSystemException catch (e) {
      // An add that failed keeping the object added nothing, but one that
      // failed writing the entry line may have left it in: read the chains
      // back rather than guess. A write that landed holds its process as
      // one that answered `ok` would.
      _load();
      if (process.approved && _entries.containsKey(entry)) {
        _holdDriverProcess(user, process);
      }
      return WriteFailure(e.message);
    }
  }

  /// Keeps [request], the lost bytes of the hole [entry], and reads the
  /// logbook back with them. The entry went through every check when it was
  /// recorded, so none runs again, and no entry is added.
  WriteAnswer _heal(Uint8List request, ObjectId entry) {
    try {
      if (!record.keep(request)) return RefusedUnknown(entry);
    } on FileSystemException catch (e) {
      return WriteFailure(e.message);
    } finally {
      _load();
      _reads?.added();
    }
    return EntryAdded(entry);
  }
}

/// The read socket's way into the service: a [_ReaderView] for each reader,
/// and read records written as the service's own entries.
final class _Readers implements ReadableLogbook {
  _Readers(this._service);

  final LogbookService _service;

  /// A driver's user reads as its driver only from inside the unit its
  /// `driver:` line names: another process of the same user (an agent's
  /// program, say) reads nothing by that line.
  @override
  LogAsReaderSeesIt viewFor(UserId reader, Socket connection) {
    final senders = _service._senders;
    final driverUser = senders.driverOf(reader);
    DriverName? driver;
    if (driverUser != null) {
      final read = _service._readDriverProcess(connection);
      if (read case DriverProcessRead(:final unit, :final process)) {
        if (unit == driverUser.unit && process.life() is Alive) {
          driver = driverUser.driver;
        }
        process.close();
      }
    }
    return _ReaderView(
      _service,
      senders._reads[reader],
      driver,
      reader,
      connection,
    );
  }

  /// Adds [read] as a root naming the `started` entry of this run, so no
  /// two runs' records are the same bytes.
  @override
  bool record(ReadRecord read) {
    try {
      _service._append(
        read.kind,
        null,
        utf8.encode(
          jsonEncode({'started': _service._lastStarted?.hex, ...read.fields}),
        ),
      );
      return true;
    } on FileSystemException catch (e) {
      _service._load();
      // A record the logbook promises but could not write is said where
      // the operator looks, not only to the reader.
      stderr.writeln('is_logbook_service: a ${read.kind} was not recorded: $e');
      return false;
    }
  }
}

/// The logbook as a reader granted [_grant] may see it (null: nothing),
/// when it serves [_driver] (null: none). The one place the read socket's
/// answers are filtered: an entry is visible when [_grant] covers its kind,
/// or it is on a decision chain whose `Allow` names [_driver]. An entry
/// with no kind (no header, or lost bytes) is visible only to a reader
/// granted every kind. `get` alone also reaches the kinds a `driver-reads:`
/// line gives [_driver], for an entry an `Allow` to it lists in its `reads`
/// lines, on an open trajectory: that grant starts after the entries it
/// covers, so a subscription, which has passed them, never sends them.
final class _ReaderView implements LogAsReaderSeesIt {
  _ReaderView(
    this._service,
    this._grant,
    this._driver,
    this._reader,
    this._connection,
  );

  final LogbookService _service;
  final _KindsRead? _grant;
  final DriverName? _driver;
  final UserId _reader;
  final Socket _connection;

  /// The kinds on a decision chain, which a driver's users subscribe to.
  static final _decisionChainKinds = {
    OwnershipKind.decisionOnAction.kind,
    OwnershipKind.take.kind,
    Kind.outcomeOfProposedAction,
  };

  bool _visible(ObjectId entry) =>
      (_grant?.covers(switch (_service._at[entry]) {
            final at? => _service._order[at].header.kind,
            null => null,
          }) ??
          false) ||
      _onDriversChain(entry);

  /// Whether [entry] is on a decision chain whose `Allow` names [_driver].
  bool _onDriversChain(ObjectId entry) =>
      _driver != null &&
      switch (_service._ownerAt(_service._chainOf[entry])) {
        _DecisionChain(:final driver) => driver == _driver,
        _ServiceChain() ||
        _NoTrajectory() ||
        _OwnedByTrajectory() ||
        _OwnerUnread() => false,
      };

  /// Whether `get` reaches [entry] by [_driver]'s `driver-reads:` line: its
  /// kind is on the line, an `Allow` to [_driver] on an open trajectory
  /// lists it in its `reads` lines, and that trajectory may read it (see
  /// [LogbookService._readableOn]). A hole after the trajectory's start may be what ended the
  /// grant (its close, its mission's end, or what followed a take), so none
  /// is given while one is there.
  bool _readByDriver(ObjectId entry) {
    final driver = _driver;
    final at = _service._at[entry];
    if (driver == null || at == null) return false;
    final kinds = _service._senders._driverReads[driver];
    if (kinds == null || !kinds.contains(_service._order[at].header.kind)) {
      return false;
    }
    return _service._driversReading[entry]?.any((listed) {
          if (listed.driver != driver) return false;
          final trajectory = _service._trajectories[listed.trajectory];
          return trajectory != null &&
              _service._readableOn(trajectory.id, entry) &&
              _service._firstHoleAfter(trajectory.assignment) == null &&
              (_service._open(trajectory) ||
                  _service._hasOpenTake(trajectory, driver));
        }) ??
        false;
  }

  @override
  bool get grantsEveryKind => _grant is _EveryKind;

  @override
  bool grants(Kind kind) =>
      (_grant?.covers(kind) ?? false) ||
      (_driver != null && _decisionChainKinds.contains(kind));

  @override
  EntryFeed feed(KindsAsked kinds) => _Feed(this, kinds);

  @override
  EntryFeed? feedAfter(KindsAsked kinds, ObjectId entry) {
    final at = _service._at[entry];
    if (at == null || !_visible(entry)) return null;
    return _Feed(this, kinds)..pass(entry, at + 1);
  }

  @override
  ObjectId? get last {
    final order = _service._order;
    for (var at = order.length - 1; at >= 0; at--) {
      if (_visible(order[at].entry)) return order[at].entry;
    }
    return null;
  }

  /// The chain's tip when the reader may see it; else the last entry on the
  /// chain it may see, so an entry it may not see joining the chain changes
  /// nothing it is told. A hole is in no order, so the chain of a hole alone
  /// has [entry] as its last visible entry.
  @override
  TipAnswer tip(ObjectId entry) {
    if (!_service._entries.containsKey(entry) || !_visible(entry)) {
      return const TipNotHeld();
    }
    final start = _service._chainOf[entry];
    if (start == null) return const InNoChain();
    final tip = _service._tipOf[start]!;
    if (_visible(tip)) return TipFound(tip);
    final order = _service._order;
    for (var at = order.length - 1; at >= 0; at--) {
      final e = order[at].entry;
      if (_service._chainOf[e] == start && _visible(e)) return TipFound(e);
    }
    return TipFound(entry);
  }

  @override
  GetAnswer get(ObjectId entry) {
    final raw = _service._entries[entry];
    if (raw == null || !(_visible(entry) || _readByDriver(entry))) {
      return const NotHeld();
    }
    final Uint8List? bytes;
    try {
      bytes = _service.record.get(entry);
    } on CorruptObject {
      return const Unreadable(LostBytes.corrupt);
    } on FileSystemException catch (e) {
      return GetFailed(OneLine.of(e.message));
    }
    if (bytes == null) return const Unreadable(LostBytes.missing);
    // The 96 bytes name the entry before this one in the whole logbook, so
    // only a reader that may see every entry is sent them.
    return Got(_seen(entry, _Header.parse(bytes), bytes), switch (_grant) {
      _EveryKind() => raw,
      _SomeKinds() || null => null,
    });
  }

  /// A live permission is its driver's to know of, and the user's whose take
  /// took it to listen on, from that user's live driver process.
  @override
  ListenAnswer listen(ObjectId permission) {
    final _DecisionChain chain;
    switch (_service._ownerAt(permission)) {
      case final _DecisionChain decision
          when _driver != null &&
              decision.driver == _driver &&
              (decision.allow?.liveText ?? false):
        chain = decision;
      case _DecisionChain() ||
          _ServiceChain() ||
          _NoTrajectory() ||
          _OwnedByTrajectory() ||
          _OwnerUnread():
        return MayNotListen(Unknown(permission));
    }
    final taken = chain.taken;
    if (taken == null || taken.user == _reader) {
      // The take, or the outcome after it, may be in the lost bytes.
      if (_service._holeOn(permission) case final hole?) {
        return MayNotListen(MayBeLost(hole));
      }
    }
    if (taken == null || taken.user != _reader || !taken.open) {
      return MayNotListen(NotTaken(permission));
    }
    final process = _SenderProcess(
      () => _service._readDriverProcess(_connection),
    );
    try {
      if (_service._refuseDriverProcess(_reader, process) != null) {
        return MayNotListen(NotTaken(permission));
      }
      _service._holdDriverProcess(_reader, process);
    } finally {
      process.done();
    }
    return MayListen(() => _service._liveTextEnded(permission));
  }

  SeenEntry _seen(ObjectId entry, _Header? header, Uint8List bytes) => (
    id: entry,
    kind: header?.kind,
    previous: header?.previous,
    trajectory: switch (_service._trajectoryOwnerAt(_service._chainOf[entry])) {
      _OwnedByTrajectory(:final trajectory) => trajectory.id,
      _NoTrajectory() || _OwnerUnread() => null,
    },
    bytes: bytes,
  );
}

/// A walk through the service's order for one subscription, sending the
/// entries of [_kinds] its [_view] may see.
final class _Feed implements EntryFeed {
  _Feed(this._view, this._kinds);

  final _ReaderView _view;
  final KindsAsked _kinds;

  /// The last entry passed, sent or not; null before the first.
  ObjectId? _passed;

  /// Where the entry after [_passed] was, for when the order is read back
  /// without [_passed] in it.
  var _next = 0;

  /// Marks [entry], at [next] - 1 in the order, as passed.
  void pass(ObjectId entry, int next) {
    _passed = entry;
    _next = next;
  }

  @override
  FeedStep? next() {
    final service = _view._service;
    final order = service._order;
    // The order is read back whenever another process adds, so where to go
    // on from is found by the last entry passed, not a position alone.
    var at = switch (_passed) {
      null => 0,
      final passed => switch (service._at[passed]) {
        final i? => i + 1,
        null => _next,
      },
    };
    while (at < order.length) {
      final indexed = order[at++];
      pass(indexed.entry, at);
      if (!_kinds.wants(indexed.header.kind)) continue;
      if (!_view._visible(indexed.entry)) continue;
      // Every way the bytes cannot be read is a step of its own.
      try {
        return switch (service.record.get(indexed.entry)) {
          final bytes? => Fed(
            _view._seen(indexed.entry, indexed.header, bytes),
          ),
          null => FedLost(indexed.entry, LostBytes.missing),
        };
      } on CorruptObject {
        return FedLost(indexed.entry, LostBytes.corrupt);
      } on FileSystemException catch (e) {
        return FedFailed(OneLine.of(e.message));
      }
    }
    return null;
  }
}

/// The process that sent one write, read from the kernel the first time a
/// check asks, and never for a write no check asks about.
final class _SenderProcess {
  _SenderProcess(this._readNow);

  final DriverProcessReading Function() _readNow;
  DriverProcessReading? _read;

  /// Whether the service now holds the process as a user's live driver
  /// process, so it must not be closed with the write.
  var kept = false;

  /// Whether a check found it the writing user's live driver process, or
  /// one that may become it once the write is added.
  var approved = false;

  DriverProcessReading get read => _read ??= _readNow();

  /// Lets go of the process once the write is answered, unless [kept].
  void done() {
    if (kept) return;
    if (_read case DriverProcessRead(:final process)) process.close();
  }
}

/// An entry the service knows: its id and its header.
final class _Indexed {
  _Indexed(this.entry, this.header);

  final ObjectId entry;
  final _Header header;
}

/// The id of a trajectory, which only one
/// `users-assigned-to-trajectory` ever names.
final class _TrajectoryId extends Sha256Name {
  _TrajectoryId._(super.digest);

  static _TrajectoryId? parse(String s) => switch (Sha256Name.digestOfHex(s)) {
    final d? => _TrajectoryId._(d),
    null => null,
  };

  /// The trajectory an admission names by [id].
  factory _TrajectoryId.of(ObjectId id) => _TrajectoryId._(id.bytes);

  /// The same 32 bytes as the [ObjectId] a write refusal names it by.
  ObjectId get asObjectId => ObjectId.fromDigest(bytes)!;

  /// The trajectory a `trajectory-closed` entry's [body] names: a JSON object
  /// whose `trajectory` is a trajectory id. The rest of the body is the
  /// docking station's to read. Null when it names none.
  static _TrajectoryId? trajectoryClosedIn(Uint8List body) =>
      _readRecordedJson(body, (json) => parse(json.string('trajectory')));
}

/// The id of a mission, which a `mission-ended` closes.
final class _MissionId extends Sha256Name {
  _MissionId._(super.digest);

  static _MissionId? parse(String s) => switch (Sha256Name.digestOfHex(s)) {
    final d? => _MissionId._(d),
    null => null,
  };

  /// The same 32 bytes as the [ObjectId] a write refusal names it by.
  ObjectId get asObjectId => ObjectId.fromDigest(bytes)!;

  /// The mission a `mission-ended` entry's [body] names: a JSON object whose
  /// `mission` is a mission id. The rest of the body is the docking
  /// station's to read. Null when it names none.
  static _MissionId? missionEndedIn(Uint8List body) =>
      _readRecordedJson(body, (json) => parse(json.string('mission')));
}

/// What [read] makes of [body] as a JSON object, or null when [body] is not
/// one or [read] refuses it. `JsonObject.decode` also refuses a key named
/// twice, so the logbook never acts on one value of a field while another
/// reader of the same entry refuses it.
T? _readJson<T>(Uint8List body, T? Function(JsonObject json) read) {
  try {
    return read(JsonObject.decode(utf8.decode(body)));
  } on FormatException {
    return null;
  }
}

/// [_readJson] for a body that records something already done, whose other
/// fields are the docking station's and may carry a person's text: a lone
/// surrogate or noncharacter there becomes U+FFFD rather than refusing the
/// close. A key named twice is still refused.
T? _readRecordedJson<T>(Uint8List body, T? Function(JsonObject json) read) {
  try {
    return read(
      JsonObject.decodeReplacingNonInterchangeCharacters(utf8.decode(body)),
    );
  } on FormatException {
    return null;
  }
}

/// A trajectory as its `users-assigned-to-trajectory` entry handed it
/// out: its id, its mission, the one user who may extend its chains, and the
/// suit. A user that could not be found is null, and
/// matches no sender.
final class _Trajectory {
  _Trajectory(this.id, this.mission, this.assignment, this.names);

  final _TrajectoryId id;
  final _MissionId mission;

  /// The `users-assigned-to-trajectory` entry that roots its chain.
  final ObjectId assignment;

  /// Its two users as that entry names them.
  final ({UserName loopUser, UserName suit}) names;

  /// Its two users' uids: as its `users-assigned-uids` records them once
  /// [uidsRecorded], or else as they were last looked up.
  UserId? loopUser;
  UserId? suit;

  /// Whether a `users-assigned-uids` gave [loopUser] and [suit].
  var uidsRecorded = false;
}

/// Who may extend a chain, as the logbook read it back, by the chain's
/// start.
sealed class _ChainOwner {
  const _ChainOwner();
}

/// Which trajectory a chain belongs to: none, one, or one whose bytes are
/// lost. An attached chain and a decision take this from their parent's
/// chain, so it is never a decision's chain itself.
sealed class _TrajectoryOwner extends _ChainOwner {
  const _TrajectoryOwner();
}

/// No trajectory owns the chain: any user the table lets send a kind
/// extends it.
final class _NoTrajectory extends _TrajectoryOwner {
  const _NoTrajectory();
}

/// The chain is [trajectory]'s: its loop user extends it while it is open.
final class _OwnedByTrajectory extends _TrajectoryOwner {
  const _OwnedByTrajectory(this.trajectory);

  final _Trajectory trajectory;
}

/// Who owns the chain is in the lost bytes of [hole]: the chain's start
/// itself, or an entry on the chain an attached chain's parent is on.
final class _OwnerUnread extends _TrajectoryOwner {
  const _OwnerUnread(this.hole);

  final ObjectId hole;
}

/// A chain the service writes and no sender may extend: its `started`
/// entries, each after the last whether or not it is still the tip, and the
/// roots it writes for itself (`users-assigned-uids`, read records).
final class _ServiceChain extends _ChainOwner {
  const _ServiceChain();
}

/// The chain a decision on [proposal] starts: the flight director's to extend until
/// a take, whatever [trajectoryOwner] says, and the taking user's after. It
/// belongs to the trajectory of [proposal]'s chain, as [trajectoryOwner]. An
/// `Allow` is its [allow], naming the driver it is addressed to; a deny's is
/// null.
final class _DecisionChain extends _ChainOwner {
  _DecisionChain(this.proposal, this.trajectoryOwner, this.allow);

  final ObjectId proposal;
  final _TrajectoryOwner trajectoryOwner;
  final AllowHead? allow;

  /// The take that extended it, once one has.
  _Take? taken;

  DriverName? get driver => allow?.driver;
}

/// A take the logbook accepted: the [entry], and the [user] it hands its
/// chain to. [open] until an entry follows it.
final class _Take {
  _Take(this.entry, this.user);

  final ObjectId entry;
  final UserId user;
  var open = true;
}

/// A `users-assigned-uids` entry's body, which the service writes itself:
/// exactly `{"assignment","loopUser","suit"}`, the assignment's id in
/// lower-case hex and the two uids as numbers.
final class _UsersAssignedUids {
  _UsersAssignedUids(this.assignment, this.loopUser, this.suit);

  final ObjectId assignment;
  final UserId loopUser;
  final UserId suit;

  Uint8List encode() => utf8.encode(
    jsonEncode({
      'assignment': assignment.hex,
      'loopUser': loopUser.number,
      'suit': suit.number,
    }),
  );

  static _UsersAssignedUids? parse(Uint8List body) => _readJson(
    body,
    (json) => json.strictly(
      (r) => switch ((
        ObjectId.parse(r.string('assignment')),
        UserId.parse(r.integer('loopUser')),
        UserId.parse(r.integer('suit')),
      )) {
        (final a?, final l?, final s?) => _UsersAssignedUids(a, l, s),
        _ => null,
      },
    ),
  );
}

/// A `users-assigned-to-trajectory` entry's body, read strictly: exactly
/// `{"trajectory","mission","loopUser","suit"}`, the ids in lower-case
/// hex and the users as names or uids.
final class _UsersAssigned {
  _UsersAssigned(this.trajectory, this.mission, this.loopUser, this.suit);

  final _TrajectoryId trajectory;
  final _MissionId mission;
  final UserName loopUser;
  final UserName suit;

  /// A user's name or uid, never one `id` could read as an option.
  static final _user = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9._-]*$');

  static _UsersAssigned? parse(Uint8List body) => _readJson(
    body,
    (json) => json.strictly((r) {
      final trajectory = r.string('trajectory');
      final mission = r.string('mission');
      final loopUser = r.string('loopUser');
      final suit = r.string('suit');
      if (!_user.hasMatch(loopUser) || !_user.hasMatch(suit)) return null;
      return switch ((
        _TrajectoryId.parse(trajectory),
        _MissionId.parse(mission),
        UserName.parse(loopUser),
        UserName.parse(suit),
      )) {
        (final t?, final m?, final l?, final s?) => _UsersAssigned(t, m, l, s),
        _ => null,
      };
    }),
  );
}

/// What follows an entry's two header lines.
Uint8List _bodyOf(Uint8List bytes) {
  final first = bytes.indexOf(0x0a);
  return Uint8List.sublistView(bytes, bytes.indexOf(0x0a, first + 1) + 1);
}

/// The parent an attached root names on its body's first line: an entry's
/// id and a newline. Null when it names none.
ObjectId? _parentIn(Uint8List body) {
  final nl = body.indexOf(0x0a);
  if (nl < 0) return null;
  return ObjectId.parse(
    ascii.decode(Uint8List.sublistView(body, 0, nl), allowInvalid: true),
  );
}

/// The first two lines of an entry the service writes: its kind and the
/// entry before it in its chain, null for none.
final class _Header {
  _Header(this.kind, this.previous);

  final Kind kind;
  final ObjectId? previous;

  static _Header? parse(Uint8List bytes) {
    final first = bytes.indexOf(0x0a);
    if (first < 0) return null;
    final second = bytes.indexOf(0x0a, first + 1);
    if (second < 0) return null;
    final kindText = ascii.decode(bytes.sublist(0, first), allowInvalid: true);
    final kind = Kind.read(kindText);
    final previousText = ascii.decode(
      bytes.sublist(first + 1, second),
      allowInvalid: true,
    );
    final previous = previousText == '-' ? null : ObjectId.parse(previousText);
    if (kind == null || (previousText != '-' && previous == null)) return null;
    return _Header(kind, previous);
  }
}
