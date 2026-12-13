/// The kind of an entry, the first line of its bytes: a name of letters,
/// digits, `.`, `_` and `-`. Never `-`, which reads as "no previous entry".
/// A sender never writes a kind [writtenOnlyByService], and [parse] never
/// returns one.
final class Kind {
  Kind._(this.name);

  final String name;

  /// The kind of the entry the service adds on every start.
  static final started = Kind._('started');

  /// The root the service writes right after accepting a
  /// [usersAssignedToTrajectory], recording its two users' uids.
  static final usersAssignedUids = Kind._('users-assigned-uids');

  /// The service's record of a read it served.
  static final readAccepted = Kind._('read-accepted');

  /// The service's record of a read it refused.
  static final readRefused = Kind._('read-refused');

  static final _writtenOnlyByService = {
    for (final kind in [started, usersAssignedUids, readAccepted, readRefused])
      kind.name: kind,
  };

  /// Whether the service writes every entry of this kind itself, on a chain
  /// no sender may extend. [parse] refuses these, so no sender table can
  /// name one.
  bool get writtenOnlyByService => _writtenOnlyByService.containsKey(name);

  /// The kind that roots a trajectory's chain and names the one user who
  /// may extend it.
  static final usersAssignedToTrajectory = Kind._(
    'users-assigned-to-trajectory',
  );

  /// The kind that closes every chain of a mission.
  static final missionEnded = Kind._('mission-ended');

  /// The kind that closes every chain of one trajectory.
  static final trajectoryClosed = Kind._('trajectory-closed');

  /// The airlock's decision on one proposed action, attached to the
  /// proposal; its body is a `DecisionBody`.
  static final airlockDecisionOnAction = Kind._('airlock-decision-on-action');

  /// A driver claiming an `Allow` decision, extending its chain; its body
  /// is a `TakeBody`.
  static final take = Kind._('take');

  /// What happened to a proposed action, extending its decision's chain.
  /// Only the chain's owner may write one.
  static final outcomeOfProposedAction = Kind._('outcome-of-proposed-action');

  /// The version a driver is expected to run.
  static final driverVersionExpected = Kind._('driver-version-expected');

  /// A driver process, one run of a driver unit, started serving; its body
  /// is a `DriverHeadedBody`. Only a user the sender table's `driver:` line
  /// gives that driver may write one.
  static final driverProcessServing = Kind._('driver-process-serving');

  /// A driver process stopped; its body is a `DriverHeadedBody`, written by
  /// the same users as [driverProcessServing].
  static final driverProcessStopped = Kind._('driver-process-stopped');

  static final _name = RegExp(r'^[A-Za-z0-9._-]+$');

  /// [s] as a kind a sender may write; null unless it is one. Never a kind
  /// [writtenOnlyByService].
  static Kind? parse(String s) =>
      s != '-' && !_writtenOnlyByService.containsKey(s) && _name.hasMatch(s)
      ? Kind._(s)
      : null;

  /// [s] as the kind of an entry the logbook holds: any kind [parse] takes,
  /// and the kinds [writtenOnlyByService] as their own static. Null unless
  /// it is one.
  static Kind? read(String s) => _writtenOnlyByService[s] ?? parse(s);

  @override
  bool operator ==(Object other) => other is Kind && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}
