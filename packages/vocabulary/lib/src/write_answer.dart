import 'package:is_content_id/is_content_id.dart';

import 'body_lines.dart';
import 'kind.dart';
import 'user_id.dart';

/// The one line the logbook's write socket answers a request with: the
/// entry it added, why it refused the request, or why adding it failed.
///
/// The service writes [toLine] followed by `\n`; a client reads the line
/// back with [parse]. Every answer is one line, so free text in an answer
/// has its line breaks made spaces when the answer is built.
sealed class WriteAnswer {
  const WriteAnswer();

  /// This answer as the service writes it, without the newline after it.
  String toLine();

  static const _ok = 'ok ';
  static const _failed = 'failed ';
  static const _refused = 'refused ';

  /// [line], without its newline, as the answer it is; null when it is no
  /// answer the service writes.
  static WriteAnswer? parse(String line) {
    if (line.contains(_lineBreak)) return null;
    if (line.startsWith(_ok)) {
      return switch (ObjectId.parse(line.substring(_ok.length))) {
        final entry? => EntryAdded(entry),
        null => null,
      };
    }
    if (line.startsWith(_failed)) {
      return WriteFailure(line.substring(_failed.length));
    }
    if (line.startsWith(_refused)) {
      return WriteRefusal._parse(line.substring(_refused.length));
    }
    return null;
  }

  /// Two answers are equal when the service writes them as the same line.
  @override
  bool operator ==(Object other) =>
      other is WriteAnswer &&
      other.runtimeType == runtimeType &&
      other.toLine() == toLine();

  @override
  int get hashCode => toLine().hashCode;

  @override
  String toString() => toLine();
}

/// `ok <entry>`: the request was added as [entry], or was the lost bytes of
/// the hole [entry] and is now kept.
final class EntryAdded extends WriteAnswer {
  const EntryAdded(this.entry);

  final ObjectId entry;

  @override
  String toLine() => '${WriteAnswer._ok}${entry.hex}';
}

/// `failed <why>`: keeping the request failed, so it may or may not have
/// been added. [why] is the file system's message, on one line.
final class WriteFailure extends WriteAnswer {
  const WriteFailure._(this.why);

  /// [why] with each line break made a space.
  factory WriteFailure(String why) => WriteFailure._(_oneLine(why));

  final String why;

  @override
  String toLine() => '${WriteAnswer._failed}$why';
}

/// `refused <why>`: nothing was added, for one of a closed set of reasons.
sealed class WriteRefusal extends WriteAnswer {
  const WriteRefusal();

  /// The line after `refused `.
  String get why;

  /// Whether the same request, sent again unchanged, can later be accepted
  /// without the sender doing anything else. A new refusal must be decided
  /// here: the switch has no default.
  ///
  /// A hole heals when anyone resends its bytes, which may never happen, so
  /// bound the retries. `in-use` is false because one of its causes, the
  /// loop user and the suit being the same user, never heals.
  bool get retryLater => switch (this) {
    RefusedWithoutDetail(:final reason) => reason.retryLater,
    RefusedHole() => true,
    RefusedKindForUnreadUser() ||
    RefusedKindForUser() ||
    RefusedDuplicate() ||
    RefusedUnknown() ||
    RefusedNotTip() ||
    RefusedReadsNotOnTrajectory() ||
    RefusedMissionEnded() ||
    RefusedTrajectoryClosed() ||
    RefusedUsersAssignedAgain() ||
    RefusedDecidedAgain() ||
    RefusedNoUser() ||
    RefusedNotOneUser() ||
    RefusedInUse() => false,
  };

  @override
  String toLine() => '${WriteAnswer._refused}$why';

  static const _kind = 'kind ';
  static const _forUser = ' for user ';
  static const _unknownUser = 'unknown: ';

  static WriteRefusal? _parse(String why) {
    if (RefusalWithoutDetail._byWire[why] case final reason?) {
      return RefusedWithoutDetail(reason);
    }
    if (why.startsWith(_kind)) return _parseKindForUser(why);
    final space = why.indexOf(' ');
    if (space < 0) return null;
    final rest = why.substring(space + 1);
    return switch (why.substring(0, space)) {
      RefusedDuplicate._word => _withId(rest, RefusedDuplicate.new),
      RefusedUnknown._word => _withId(rest, RefusedUnknown.new),
      RefusedNotTip._word => _withId(rest, RefusedNotTip.new),
      RefusedHole._word => _withId(rest, RefusedHole.new),
      RefusedReadsNotOnTrajectory._word => _withId(
        rest,
        RefusedReadsNotOnTrajectory.new,
      ),
      RefusedMissionEnded._word => _withId(rest, RefusedMissionEnded.new),
      RefusedTrajectoryClosed._word => _withId(
        rest,
        RefusedTrajectoryClosed.new,
      ),
      RefusedUsersAssignedAgain._word => _withId(
        rest,
        RefusedUsersAssignedAgain.new,
      ),
      RefusedDecidedAgain._word => _withId(rest, RefusedDecidedAgain.new),
      RefusedNoUser._word => _withName(rest, RefusedNoUser.new),
      RefusedNotOneUser._word => _withName(rest, RefusedNotOneUser.new),
      RefusedInUse._word => _withName(rest, RefusedInUse.new),
      _ => null,
    };
  }

  static WriteRefusal? _withName(
    String name,
    WriteRefusal Function(UserName) refusal,
  ) => switch (UserName.parse(name)) {
    final user? => refusal(user),
    null => null,
  };

  static WriteRefusal? _withId(
    String hex,
    WriteRefusal Function(ObjectId) refusal,
  ) => switch (ObjectId.parse(hex)) {
    final id? => refusal(id),
    null => null,
  };

  /// `kind <kind> for user unknown: <why>` or `kind <kind> for user <uid>`.
  /// A kind has no space in it, so the first space ends it.
  static WriteRefusal? _parseKindForUser(String why) {
    final afterKind = why.substring(_kind.length);
    final space = afterKind.indexOf(' ');
    if (space < 0) return null;
    final kind = Kind.read(afterKind.substring(0, space));
    final afterName = afterKind.substring(space);
    if (kind == null || !afterName.startsWith(_forUser)) return null;
    final user = afterName.substring(_forUser.length);
    if (user.startsWith(_unknownUser)) {
      return RefusedKindForUnreadUser(
        kind,
        user.substring(_unknownUser.length),
      );
    }
    return switch (userIdText(user)) {
      final id? => RefusedKindForUser(kind, id),
      null => null,
    };
  }
}

/// The refusals whose line is only their reason.
///
/// A new reason ships as a patch, so match the reasons you handle or ask
/// [retryLater]; don't switch over every reason.
enum RefusalWithoutDetail {
  /// The request is larger than the service reads.
  tooLarge('too-large'),

  /// The request does not start with a kind line and a previous line.
  noHeader('no-header'),

  /// A `mission-ended` whose body names no mission.
  missionEndedBody('mission-ended-body'),

  /// A `trajectory-closed` whose body names no trajectory.
  trajectoryClosedBody('trajectory-closed-body'),

  /// An `event-admitted-to-mission` whose body is not an
  /// `AdmissionTrajectory`.
  eventAdmittedToMissionBody('event-admitted-to-mission-body'),

  /// A `users-assigned-to-trajectory` that names a previous entry; it only
  /// ever roots a chain.
  usersAssignedNotRoot('users-assigned-not-root'),

  /// An attaching kind whose body names no parent.
  noParent('no-parent'),

  /// An attaching kind whose parent's chain no trajectory owns.
  parentUnowned('parent-unowned'),

  /// The chain belongs to a trajectory whose loop user is not the sender.
  notOwner('not-owner'),

  /// A `users-assigned-to-trajectory` whose body is not one.
  usersAssignedBody('users-assigned-body'),

  /// A take that arrived after its decision's `valid-until`.
  expired('expired'),

  /// The flight director's own expiry of an untaken `Allow`, sent before its
  /// `valid-until`.
  notYet('not-yet'),

  /// A take, or a write on a taken chain, from a process outside the
  /// driver unit. Final: the sender is never this unit's.
  notInTheDriverUnit('not-in-the-driver-unit'),

  /// A take, or a write on a taken chain, from a driver process of the
  /// unit while the one that took the chain is alive. Worth retrying: it
  /// is accepted once that process has ended.
  takingDriverProcessAlive('taking-driver-process-alive'),

  /// A take from a process whose driver version is not the expected one.
  wrongVersion('wrong-version'),

  /// A `flight-director-decision-on-action` whose body is not a `DecisionBody`.
  decisionBody('decision-body'),

  /// An `outcome-of-proposed-action` sent as a chain's root.
  outcomeNotRoot('outcome-not-root'),

  /// A `flight-director-decision-on-action` that names a previous entry on a
  /// chain that is not a decision's.
  decisionNotRoot('decision-not-root'),

  /// A root of a kind the sender table's `extends:` lines do not allow to
  /// root a chain.
  kindMayNotBeRoot('kind-may-not-be-root'),

  /// An entry whose kind the sender table's `extends:` lines do not let
  /// follow the kind of the entry it names as previous. It names neither
  /// kind, since a sender may not be allowed to read the previous entry.
  kindMayNotFollow('kind-may-not-follow'),

  /// A second entry of a kind the sender table's `once:` line allows once
  /// in the log, with other bytes. It does not name the first, which the
  /// sender may not be allowed to read.
  onceKindAgain('once-kind-again'),

  /// A `driver-process-serving` or `driver-process-stopped` whose body has
  /// no whole `driver <name>` first line.
  driverLine('driver-line'),

  /// The sender is not on the sender table's `driver:` line for the driver
  /// the entry names: a driver process entry, or a take of a decision for
  /// that driver.
  notAUserOfTheDriver('not-a-user-of-the-driver'),

  /// A `take` whose body is not a take body.
  takeBody('take-body'),

  /// A `take` whose body is a take body whose `user` line is not the
  /// sender's uid.
  takeUserNotSender('take-user-not-sender'),

  /// A `driver-version-expected` whose body is not a driver version
  /// expected body.
  driverVersionExpectedBody('driver-version-expected-body'),

  /// An `Allow` with a `live-text` line whose proposal is not an `Allow`
  /// without one.
  liveTextNotOnAnAllow('live-text-not-on-an-allow'),

  /// A `live` request that is not `live <id> <length>` and then that many
  /// bytes of UTF-8.
  liveTextRequest('live-text-request');

  const RefusalWithoutDetail(this.wire);

  /// The reason as the line writes it.
  final String wire;

  /// Whether the same request can later be accepted unchanged; see
  /// [WriteRefusal.retryLater].
  bool get retryLater => switch (this) {
    takingDriverProcessAlive || notYet => true,
    tooLarge ||
    noHeader ||
    missionEndedBody ||
    trajectoryClosedBody ||
    eventAdmittedToMissionBody ||
    usersAssignedNotRoot ||
    noParent ||
    parentUnowned ||
    notOwner ||
    usersAssignedBody ||
    expired ||
    notInTheDriverUnit ||
    wrongVersion ||
    decisionBody ||
    outcomeNotRoot ||
    decisionNotRoot ||
    kindMayNotBeRoot ||
    kindMayNotFollow ||
    onceKindAgain ||
    driverLine ||
    notAUserOfTheDriver ||
    takeBody ||
    takeUserNotSender ||
    driverVersionExpectedBody ||
    liveTextNotOnAnAllow ||
    liveTextRequest => false,
  };

  static final _byWire = {for (final r in values) r.wire: r};
}

/// `refused <reason>`, for a [RefusalWithoutDetail].
final class RefusedWithoutDetail extends WriteRefusal {
  const RefusedWithoutDetail(this.reason);

  final RefusalWithoutDetail reason;

  @override
  String get why => reason.wire;
}

/// `refused kind <kind> for user unknown: <why>`: the kernel did not name
/// the sender, so no kind is allowed it. [why] is on one line.
final class RefusedKindForUnreadUser extends WriteRefusal {
  const RefusedKindForUnreadUser._(this.kind, this.whyUnread);

  /// [whyUnread] with each line break made a space.
  factory RefusedKindForUnreadUser(Kind kind, String whyUnread) =>
      RefusedKindForUnreadUser._(kind, _oneLine(whyUnread));

  final Kind kind;

  /// Why the kernel did not name the sender, on one line.
  final String whyUnread;

  @override
  String get why =>
      '${WriteRefusal._kind}$kind'
      '${WriteRefusal._forUser}${WriteRefusal._unknownUser}$whyUnread';
}

/// `refused kind <kind> for user <uid>`: the sender table does not give
/// [kind] to [user]. A sender the kernel does not name is
/// [RefusedKindForUnreadUser] instead.
final class RefusedKindForUser extends WriteRefusal {
  const RefusedKindForUser(this.kind, this.user);

  final Kind kind;

  /// The sender, as the kernel named it.
  final UserId user;

  @override
  String get why =>
      '${WriteRefusal._kind}$kind${WriteRefusal._forUser}${user.number}';
}

/// `refused duplicate <entry>`: exactly these bytes are already [entry].
final class RefusedDuplicate extends WriteRefusal {
  const RefusedDuplicate(this.entry);

  static const _word = 'duplicate';

  final ObjectId entry;

  @override
  String get why => '$_word ${entry.hex}';
}

/// `refused unknown <entry>`: the request names [entry], as its previous
/// entry or its parent, and the logbook holds no such entry; or the request
/// was taken for a hole's bytes and is not them.
final class RefusedUnknown extends WriteRefusal {
  const RefusedUnknown(this.entry);

  static const _word = 'unknown';

  final ObjectId entry;

  @override
  String get why => '$_word ${entry.hex}';
}

/// `refused not-tip <tip>`: the previous entry is not its chain's tip;
/// [tip] is. Safe to send again naming [tip].
final class RefusedNotTip extends WriteRefusal {
  const RefusedNotTip(this.tip);

  static const _word = 'not-tip';

  final ObjectId tip;

  @override
  String get why => '$_word ${tip.hex}';
}

/// `refused hole <entry>`: the chain is missing [entry]'s bytes, and takes
/// nothing more until they are sent again.
final class RefusedHole extends WriteRefusal {
  const RefusedHole(this.entry);

  static const _word = 'hole';

  final ObjectId entry;

  @override
  String get why => '$_word ${entry.hex}';
}

/// `refused reads-not-on-trajectory <entry>`: an Allow's `reads` line names
/// [entry], which the logbook holds but not on a chain of the trajectory
/// the Allow decides on.
final class RefusedReadsNotOnTrajectory extends WriteRefusal {
  const RefusedReadsNotOnTrajectory(this.entry);

  static const _word = 'reads-not-on-trajectory';

  final ObjectId entry;

  @override
  String get why => '$_word ${entry.hex}';
}

/// `refused mission-ended <mission>`: [mission] has ended.
final class RefusedMissionEnded extends WriteRefusal {
  const RefusedMissionEnded(this.mission);

  static const _word = 'mission-ended';

  final ObjectId mission;

  @override
  String get why => '$_word ${mission.hex}';
}

/// `refused trajectory-closed <trajectory>`: [trajectory] is closed.
final class RefusedTrajectoryClosed extends WriteRefusal {
  const RefusedTrajectoryClosed(this.trajectory);

  static const _word = 'trajectory-closed';

  final ObjectId trajectory;

  @override
  String get why => '$_word ${trajectory.hex}';
}

/// `refused users-assigned-again <trajectory>`: [trajectory]'s users were
/// assigned before.
final class RefusedUsersAssignedAgain extends WriteRefusal {
  const RefusedUsersAssignedAgain(this.trajectory);

  static const _word = 'users-assigned-again';

  final ObjectId trajectory;

  @override
  String get why => '$_word ${trajectory.hex}';
}

/// `refused decided-again <proposal>`: [proposal] already has a decision.
final class RefusedDecidedAgain extends WriteRefusal {
  const RefusedDecidedAgain(this.proposal);

  static const _word = 'decided-again';

  final ObjectId proposal;

  @override
  String get why => '$_word ${proposal.hex}';
}

/// The name of an OS user as a refusal line carries it: one word, not
/// empty, with no space or line break, so it is always the last word of
/// the line.
final class UserName {
  const UserName._(this.wire);

  /// [s] as a user name; null unless it is one word.
  static UserName? parse(String s) => _word.hasMatch(s) ? UserName._(s) : null;

  static final _word = RegExp(r'^\S+$');

  /// The name as the line writes it.
  final String wire;

  @override
  bool operator ==(Object other) => other is UserName && other.wire == wire;

  @override
  int get hashCode => wire.hashCode;

  @override
  String toString() => wire;
}

/// `refused no-user <name>`: no user is called [name].
final class RefusedNoUser extends WriteRefusal {
  const RefusedNoUser(this.name);

  static const _word = 'no-user';

  final UserName name;

  @override
  String get why => '$_word $name';
}

/// `refused not-one-user <name>`: the sender table has a `one-user:` line,
/// and [name] is not that user.
final class RefusedNotOneUser extends WriteRefusal {
  const RefusedNotOneUser(this.name);

  static const _word = 'not-one-user';

  final UserName name;

  @override
  String get why => '$_word $name';
}

/// `refused in-use <name>`: an open trajectory already has [name] as one of
/// its users, or the assignment names [name] as both.
final class RefusedInUse extends WriteRefusal {
  const RefusedInUse(this.name);

  static const _word = 'in-use';

  final UserName name;

  @override
  String get why => '$_word $name';
}

final _lineBreak = RegExp(r'[\r\n]');

String _oneLine(String text) => text.replaceAll(_lineBreak, ' ');
