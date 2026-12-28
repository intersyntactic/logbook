/// The kind of an entry, the first line of its bytes: a name of letters,
/// digits, `.`, `_` and `-`. Never `-`, which reads as "no previous entry".
///
/// A kind is either a [SenderWritableKind], which a sender may write, or one
/// only the service writes: [started], [kindsEachUserMaySend],
/// [usersAssignedUids], [readAccepted] and [readRefused]. [parse] returns only the first, so code that takes a
/// [SenderWritableKind] cannot be handed one of the service's.
final class Kind {
  Kind._(this.name);

  final String name;

  /// The kind of the entry the service adds on every start.
  static final started = Kind._('started');

  /// The root the service writes right after each [started], recording the
  /// kinds each user may send under its table, by the uids it enforces; its
  /// body is a `KindsEachUserMaySend`.
  static final kindsEachUserMaySend = Kind._('kinds-each-user-may-send');

  /// The root the service writes right after accepting a
  /// [usersAssignedToTrajectory], recording its two users' uids.
  static final usersAssignedUids = Kind._('users-assigned-uids');

  /// The service's record of a read it served.
  static final readAccepted = Kind._('read-accepted');

  /// The service's record of a read it refused.
  static final readRefused = Kind._('read-refused');

  /// The kind that roots a trajectory's chain and names the one user who
  /// may extend it.
  static final usersAssignedToTrajectory = SenderWritableKind._(
    'users-assigned-to-trajectory',
  );

  /// The kind that closes every chain of a mission.
  static final missionEnded = SenderWritableKind._('mission-ended');

  /// The kind that closes every chain of one trajectory.
  static final trajectoryClosed = SenderWritableKind._('trajectory-closed');

  /// The docking station admitting an entry to a mission, and to a
  /// trajectory of it or none; its body holds an `AdmissionTrajectory`.
  static final eventAdmittedToMission = SenderWritableKind._(
    'event-admitted-to-mission',
  );

  /// The flight director's decision on one proposed action, attached to the
  /// proposal; its body is a `DecisionBody`.
  static final flightDirectorDecisionOnAction = SenderWritableKind._(
    'flight-director-decision-on-action',
  );

  /// A driver claiming an `Allow` decision, extending its chain; its body
  /// is a `TakeBody`.
  static final take = SenderWritableKind._('take');

  /// What happened to a proposed action, extending its decision's chain.
  /// Only the chain's owner may write one.
  static final outcomeOfProposedAction = SenderWritableKind._(
    'outcome-of-proposed-action',
  );

  /// The version a driver is expected to run.
  static final driverVersionExpected = SenderWritableKind._(
    'driver-version-expected',
  );

  /// A driver process, one run of a driver unit, started serving; its body
  /// is a `DriverHeadedBody`. Only a user the sender table's `driver:` line
  /// gives that driver may write one.
  static final driverProcessServing = SenderWritableKind._(
    'driver-process-serving',
  );

  /// A driver process stopped; its body is a `DriverHeadedBody`, written by
  /// the same users as [driverProcessServing].
  static final driverProcessStopped = SenderWritableKind._(
    'driver-process-stopped',
  );

  /// Every kind above, by name, so [parse] and [read] return the static
  /// itself. A test checks that every static in this file is here.
  static final _named = {
    for (final kind in [
      started,
      kindsEachUserMaySend,
      usersAssignedUids,
      readAccepted,
      readRefused,
      usersAssignedToTrajectory,
      missionEnded,
      trajectoryClosed,
      eventAdmittedToMission,
      flightDirectorDecisionOnAction,
      take,
      outcomeOfProposedAction,
      driverVersionExpected,
      driverProcessServing,
      driverProcessStopped,
    ])
      kind.name: kind,
  };

  /// Whether only the service writes entries of this kind: true exactly
  /// when it is not a [SenderWritableKind].
  bool get writtenOnlyByService => this is! SenderWritableKind;

  static final _name = RegExp(r'^[A-Za-z0-9._-]+$');

  /// [s] as a kind a sender may write; null unless it is one. Never a kind
  /// [writtenOnlyByService].
  static SenderWritableKind? parse(String s) => switch (_named[s]) {
    final SenderWritableKind kind => kind,
    Kind() => null,
    null => s != '-' && _name.hasMatch(s) ? SenderWritableKind._(s) : null,
  };

  /// [s] as the kind of an entry the logbook holds: any kind [parse] takes,
  /// and the kinds only the service writes. Null unless it is one.
  static Kind? read(String s) => _named[s] ?? parse(s);

  @override
  bool operator ==(Object other) => other is Kind && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

/// A [Kind] a sender may write: any kind but the service's own. Only
/// [Kind.parse] and the statics on [Kind] make one.
final class SenderWritableKind extends Kind {
  SenderWritableKind._(super.name) : super._();
}
