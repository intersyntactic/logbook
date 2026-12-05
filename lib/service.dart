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
/// previous, so no two are the same bytes. Which names exist is the table's to say,
/// and every kind means nothing to the service but two.
///
/// A trajectory's chain is owned. An entry of kind
/// [Kind.usersAssignedToTrajectory] starts it and names the one user who
/// may extend it, its loop user, and the user that wears its suit. No
/// trajectory is assigned twice, and no user is in use by two open
/// trajectories, unless the table has a `one-user:` line (see
/// [SenderTable]). Straight after one it accepts, the service writes a
/// `users-assigned-uids` root of its own recording the two users' uids, so a
/// restart never looks them up again; an open trajectory without one gets one
/// at the next start. An entry of kind [Kind.missionEnded] closes every chain of
/// its mission, and one of kind [Kind.trajectoryClosed] every chain of one
/// trajectory, even one whose users are not assigned yet. A kind the table
/// lists as attaching starts a chain that names its parent entry on its
/// first body line, and belongs to that entry's trajectory. Every other chain takes an entry from any user the
/// table lets send its kind. Who owns what is read back from the logbook on
/// every start, so a restart refuses exactly what the live service did.
///
/// Once a [Kind.dispatchThroughLogbookStarted] is in the logbook, every chain
/// rooted after it is held to dispatch's rules. A [Kind.airlockDecisionOnAction]
/// is a root that attaches, by itself, to the entry its body names: it joins
/// that entry's trajectory, and is its only decision (a second is refused
/// `decided-again <id>`). A deny may attach after the trajectory closes; an
/// `Allow` may not. Until a take, only a user the sender table lets send
/// decisions extends a decision's chain, and closing never freezes it. A
/// [Kind.outcomeOfProposedAction] is never a root. A chain rooted before the
/// marker keeps the old rules for every kind but a decision: any decision
/// sent after the marker is held to these, so none can extend an old chain.
/// Until a marker is read, any hole may be it, so while there is one no
/// decision or outcome is judged by the old rules: each is refused
/// `hole <id>` unless it extends a decision chain already known.
///
/// An entry whose bytes are missing or corrupt is a hole: the logbook
/// recorded it, but not what it said, so not which chain it extended. A
/// chain the hole starts, or whose tip comes before it, is refused
/// `refused hole <id>` until the hole's bytes are sent again, which keeps
/// them and answers `ok <id>`. A `mission-ended` or `trajectory-closed`
/// closes whatever it names even when a hole cuts its chain.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_format/is_logbook_format.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';

import 'is_logbook.dart';
import 'src/read_socket.dart';

/// The kinds that decide who owns a chain: the only kinds whose body the
/// service reads, and no sender table can list one as attaching (a decision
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

  /// The first one starts dispatch through the logbook: every chain rooted
  /// after it is held to the rules for decisions and outcomes.
  dispatchStarted,

  /// After [dispatchStarted], a decision attaches to the entry its body
  /// names, one per entry, and its chain is the airlock's to extend.
  decisionOnAction;

  static final _usersAssignedUids = Kind.parse('users-assigned-uids')!;

  Kind get kind => switch (this) {
    usersAssignedToTrajectory => Kind.usersAssignedToTrajectory,
    usersAssignedUids => _usersAssignedUids,
    missionEnded => Kind.missionEnded,
    trajectoryClosed => Kind.trajectoryClosed,
    dispatchStarted => Kind.dispatchThroughLogbookStarted,
    decisionOnAction => Kind.airlockDecisionOnAction,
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
/// A line `reads: <user> <kinds>` lets that user read every entry of those
/// kinds on the read socket; `*` alone is every kind, including entries with
/// no header. A user no `reads:` line names reads nothing.
///
/// A line `one-user: <user>` is for a box one person runs as one user: every
/// trajectory's loop user and suit must be that user, and those
/// trajectories may share it; one still open from before the line keeps
/// its users to itself. Without it, a
/// trajectory's two users are distinct, and no user is in use by two open
/// trajectories.
final class SenderTable {
  SenderTable._(
    this.bytes,
    this._kinds,
    this.attaching,
    this._reads,
    this._oneUser,
  );

  /// The table as it was read, which the `started` entry holds.
  final Uint8List bytes;
  final Map<UserId, Set<Kind>> _kinds;

  /// The kinds that attach.
  final Set<Kind> attaching;

  final Map<UserId, _KindsRead> _reads;

  /// The one user every trajectory is assigned, as the `one-user:` line
  /// names it, when there is one. Kept as named, so the service looks it up
  /// the way it looks up an assignment's users.
  final String? _oneUser;

  static const _attachingLabel = 'attaching:';
  static const _readsLabel = 'reads:';
  static const _oneUserLabel = 'one-user:';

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
    final kinds = <UserId, Set<Kind>>{};
    final attaching = <Kind>{};
    final reads = <UserId, _KindsRead>{};
    String? oneUser;
    final lines = utf8.decode(bytes).split('\n');
    for (var n = 0; n < lines.length; n++) {
      final words = lines[n].trim().split(RegExp(r'\s+'));
      if (words.first.isEmpty || words.first.startsWith('#')) continue;
      if (words.length < 2) {
        throw FormatException(
          words.first == _oneUserLabel
              ? 'line ${n + 1}: one-user: names one user'
              : 'line ${n + 1}: ${words.first} has no kinds',
        );
      }
      if (words.first == _attachingLabel) {
        for (final word in words.skip(1)) {
          final kind = Kind.parse(word);
          if (kind == null ||
              OwnershipKind.of(kind) != null ||
              kind == ReadRecord.acceptedKind ||
              kind == ReadRecord.refusedKind) {
            throw FormatException('line ${n + 1}: $word cannot attach');
          }
          attaching.add(kind);
        }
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
        oneUser = words[1];
        continue;
      }
      final user = uidOf(words.first);
      if (user == null) {
        throw FormatException('line ${n + 1}: no user ${words.first}');
      }
      for (final word in words.skip(1)) {
        final kind = Kind.parse(word);
        if (kind == null) {
          throw FormatException('line ${n + 1}: $word is not a kind');
        }
        if (OwnershipKind.of(kind) == OwnershipKind.usersAssignedUids ||
            kind == ReadRecord.acceptedKind ||
            kind == ReadRecord.refusedKind) {
          throw FormatException('line ${n + 1}: only the service writes $word');
        }
        (kinds[user] ??= {}).add(kind);
      }
    }
    // A copy no one can change, so the table `started` records is the one
    // the service enforces.
    return SenderTable._(
      Uint8List.fromList(bytes).asUnmodifiableView(),
      kinds,
      attaching,
      reads,
      oneUser,
    );
  }

  /// The attaching kinds of the table [bytes], as a `started` entry holds
  /// it, read back without looking any user up: what attached when an entry
  /// was added is what the table in force then said. Never throws: a kind
  /// it cannot read attaches nothing.
  static Set<Kind> attachingIn(Uint8List bytes) => {
    for (final line in utf8.decode(bytes, allowMalformed: true).split('\n'))
      if (line.trim().split(RegExp(r'\s+')) case [
        _attachingLabel,
        ...final words,
      ])
        for (final word in words)
          if (Kind.parse(word) case final kind?
              when OwnershipKind.of(kind) == null)
            kind,
  };

  /// Whether [user] may send [kind].
  bool allows(UserId user, Kind kind) => _kinds[user]?.contains(kind) ?? false;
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
      switch (Process.runSync('id', ['-u', user])) {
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

/// The writer of [logbook], listening on [socket].
final class LogbookService {
  LogbookService._(
    this.logbook,
    this._senders,
    this._socket,
    this._server,
    this._uidOf,
    this._socketUserReader,
  );

  /// The largest request it reads, in bytes.
  static const maxRequest = 64 << 20;

  final Logbook logbook;
  final SenderTable _senders;
  final File _socket;
  final ServerSocket _server;
  final UserId? Function(String user) _uidOf;
  final SocketUserReader _socketUserReader;
  File? _readSocket;
  ServerSocket? _readServer;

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

  /// Each chain the trajectory that owns it, by the chain's start: its
  /// `users-assigned-to-trajectory` root, or an attached root.
  final _trajectoryOf = <ObjectId, _Trajectory>{};

  /// The missions a `mission-ended` closed.
  final _endedMissions = <_MissionId>{};

  /// The trajectories a `trajectory-closed` closed, whether or not their users were assigned.
  final _closedTrajectories = <_TrajectoryId>{};

  /// The kinds that attach, as the last `started` entry's table says.
  var _attaching = <Kind>{};

  /// Whether a `dispatch-through-logbook-started` has been read. A root is
  /// held to dispatch's rules when it is added, or read back, after one.
  var _dispatching = false;

  /// The first hole, while no marker has been read: its bytes may be the
  /// marker's, so nothing is judged by the rules from before dispatch on
  /// the strength of a marker not being there. Null once a marker is read,
  /// or while nothing is lost.
  ObjectId? get _markerMayBeLost => _dispatching ? null : _holes.firstOrNull;

  /// Each proposal's decision, for proposals decided after dispatch started.
  final _decisionOn = <ObjectId, ObjectId>{};

  /// Each decision chain's proposal, by the chain's start: the decision.
  final _proposalOf = <ObjectId, ObjectId>{};

  /// Users looked up since the chains were last read back.
  final _uids = <String, UserId?>{};

  /// The read socket's server, when there is one.
  ReadSocket? _reads;

  /// Starts writing [logbook] for the senders in [senders], listening on
  /// [socket], and for readers on [readSocket] when it is given. Reads the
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
  static Future<LogbookService> start(
    Logbook logbook,
    SenderTable senders,
    File socket, {
    File? readSocket,
    UserId? Function(String user) uidOf = _uidOfUser,
    SocketUserReader? socketUserReader,
    bool Function(File socket) othersMayConnect = otherUsersMayConnect,
  }) async {
    final reader = socketUserReader ?? SocketUserReader();
    final service = LogbookService._(
      logbook,
      senders,
      socket,
      await _bind(socket),
      uidOf,
      reader,
    );
    // Everything after the first bind fails into one place, which closes
    // what this start bound and only that: a read socket another service
    // listens on is never bound here, so it is left alone. Nothing listens
    // yet, so unbinding answers no one.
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
      service._recordMissingUids();
    } on Object {
      // Both listeners are released before any file is touched, so a file
      // that cannot be removed leaves no socket bound.
      await service._server.close();
      await readServer?.close();
      _removeLeftSocket(socket);
      if (readServer != null) _removeLeftSocket(readSocket!);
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
    await _server.close();
    await _readServer?.close();
    _reads?.close();
    for (final socket in [_socket, ?_readSocket]) {
      if (socket.existsSync()) socket.deleteSync();
    }
    logbook.close();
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
    _trajectoryOf.clear();
    _endedMissions.clear();
    _closedTrajectories.clear();
    _attaching = {};
    _dispatching = false;
    _decisionOn.clear();
    _proposalOf.clear();
    _uids.clear();
    final entries = File('${logbook.dir.path}/entries');
    if (!entries.existsSync()) return;
    final raw = entries.readAsBytesSync();
    for (var at = 0; at + LogbookEntry.length <= raw.length;) {
      final bytes = Uint8List.sublistView(raw, at, at += LogbookEntry.length);
      final entry = LogbookEntry.parse(bytes)!.object;
      _head = EntryHash.of(bytes);
      _entries[entry] = bytes;
      _position[entry] = _recorded++;
      final Uint8List? object;
      try {
        object = logbook.get(entry);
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
    final trajectory = _trajectoryOf[assignment]!;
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
        if (logbook.keep(bytes)) _load();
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
    if (_holes.contains(ObjectId.of(bytes)) && logbook.keep(bytes)) _load();
  }

  void _index(ObjectId entry, _Header header) {
    _at[entry] = _order.length;
    _order.add(_Indexed(entry, header));
  }

  /// Indexes and links [bytes], just added as the 96 bytes [link], and moves
  /// each subscriber on to it.
  void _added(EntryHash link, _Header header, Uint8List bytes) {
    final entry = ObjectId.of(bytes);
    final raw = LogbookEntry(_head, logbook.codeHash, entry).encode();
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

  /// What [entry], just linked, does to who owns which chain: a
  /// `users-assigned-to-trajectory` root hands its chain to a trajectory, an
  /// attached root joins its parent's trajectory, a `mission-ended` closes a
  /// mission, and a `started` sets the kinds that attach. The same for an
  /// entry added now and one read back, so a restart refuses what the live
  /// service did. Whatever it cannot read was refused when it was sent, and
  /// owns nothing.
  void _own(ObjectId entry, _Header header, Uint8List bytes) {
    final body = _bodyOf(bytes);
    final kind = header.kind;
    if (_close(kind, body)) return;
    final ownership = OwnershipKind.of(kind);
    if (kind == Kind.started) {
      _attaching = SenderTable.attachingIn(body);
      _lastStarted = entry;
    } else if (ownership == OwnershipKind.dispatchStarted) {
      _dispatching = true;
    } else if (header.previous != null) {
      return;
    } else if (ownership == OwnershipKind.decisionOnAction) {
      // Only a decision rooted after dispatch started attaches; one before it
      // is a plain root, read by its own body as it always was. After a
      // hole, with no marker read, the hole may be the marker.
      if (!_dispatching && _holes.isEmpty) return;
      // Registered from its own body, so losing the bytes of the entry it
      // decides on, or of that entry's trajectory, never unregisters it.
      if (DecisionBody.parse(body) case DecisionBody(:final proposal)) {
        _proposalOf[entry] = proposal;
        _decisionOn.putIfAbsent(proposal, () => entry);
        if (_trajectoryOf[_chainOf[proposal]] case final trajectory?) {
          _trajectoryOf[entry] = trajectory;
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
        _trajectoryOf[entry] = trajectory;
      }
    } else if (OwnershipKind.of(kind) == OwnershipKind.usersAssignedUids) {
      // The first one for an assignment holds; any later one changes nothing.
      if (_UsersAssignedUids.parse(body) case final uids?) {
        if (_trajectoryOf[uids.assignment] case final trajectory?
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
        if (_trajectoryOf[_chainOf[parent]] case final trajectory?) {
          _trajectoryOf[entry] = trajectory;
        }
      }
    }
  }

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
          OwnershipKind.dispatchStarted ||
          OwnershipKind.decisionOnAction ||
          null:
        return false;
    }
  }

  /// Why [user] may not extend a chain [trajectory] owns; null when it may,
  /// or no trajectory owns it. Ownership first, so only the chain's owner is
  /// told its mission or trajectory.
  String? _owned(UserId user, _Trajectory? trajectory) => switch (trajectory) {
    null => null,
    _ when trajectory.loopUser != user => 'not-owner',
    _ when _endedMissions.contains(trajectory.mission) =>
      'mission-ended ${trajectory.mission.hex}',
    _ when _closedTrajectories.contains(trajectory.id) =>
      'trajectory-closed ${trajectory.id.hex}',
    _ => null,
  };

  /// Why [user] may not extend the decision chain on [proposal]; null when it
  /// may. Until a take, the chain is the airlock's: any user the sender table
  /// in force lets send a decision, which a restart can read back where it
  /// cannot read who sent one. A trajectory closing never freezes it, so the
  /// airlock can always end it. Another decision on it ([decides]) is a
  /// second decision on [proposal].
  String? _extendDecision(UserId user, bool decides, ObjectId proposal) {
    if (decides) return 'decided-again ${proposal.hex}';
    if (!_senders.allows(user, OwnershipKind.decisionOnAction.kind)) {
      return 'not-owner';
    }
    return null;
  }

  /// Why [decision], a root sent after dispatch started, may not attach to
  /// the entry it names; null when it may. It joins that entry's trajectory,
  /// and is the entry's only decision. A deny may attach to an entry of any
  /// kind and after close, since it dispatches nothing. An `Allow` is refused
  /// once its trajectory is closed or its mission ended. A hole after the
  /// entry may be a decision on it whose bytes are lost, so none is accepted
  /// until the hole's bytes are sent again.
  String? _refuseDecision(DecisionBody decision) {
    final proposal = decision.proposal;
    final start = _chainOf[proposal];
    if (start == null) return 'unknown ${proposal.hex}';
    if (_decisionOn.containsKey(proposal)) {
      return 'decided-again ${proposal.hex}';
    }
    // An entry on a decision chain (the decision, or what follows it) is
    // that chain's proposal, decided already.
    if (_proposalOf[start] case final decided?) {
      return 'decided-again ${decided.hex}';
    }
    // A chain whose start is a hole has not been read: whether a trajectory
    // owns it waits on those bytes.
    if (_holes.contains(start)) return 'hole ${start.hex}';
    final trajectory = _trajectoryOf[start];
    if (trajectory == null) return 'parent-unowned';
    final at = _position[proposal]!;
    for (final hole in _holes) {
      if (_position[hole]! > at) return 'hole ${hole.hex}';
    }
    if (decision.head case AllowHead()) {
      if (_endedMissions.contains(trajectory.mission)) {
        return 'mission-ended ${trajectory.mission.hex}';
      }
      if (_closedTrajectories.contains(trajectory.id)) {
        return 'trajectory-closed ${trajectory.id.hex}';
      }
    }
    return null;
  }

  /// Why [header], sent by [user], breaks a trajectory's ownership; null when it
  /// does not. Called before the tip check, so a previous entry is one the
  /// logbook holds but not necessarily its chain's tip.
  String? _ownership(UserId user, _Header header, Uint8List request) {
    final body = _bodyOf(request);
    final kind = header.kind;
    String? owned(_Trajectory? trajectory) => _owned(user, trajectory);
    final ownership = OwnershipKind.of(kind);
    final unreadableBody = switch (ownership) {
      OwnershipKind.missionEnded =>
        _MissionId.missionEndedIn(body) == null ? 'mission-ended-body' : null,
      OwnershipKind.trajectoryClosed =>
        _TrajectoryId.trajectoryClosedIn(body) == null
            ? 'trajectory-closed-body'
            : null,
      // No sender may send a `users-assigned-uids`: the table refuses it.
      OwnershipKind.usersAssignedToTrajectory ||
      OwnershipKind.usersAssignedUids ||
      OwnershipKind.dispatchStarted ||
      OwnershipKind.decisionOnAction ||
      null => null,
    };
    if (unreadableBody != null) return unreadableBody;
    final decisionKind = ownership == OwnershipKind.decisionOnAction;
    final previousStart = switch (header.previous) {
      final previous? => _chainOf[previous],
      null => null,
    };
    // A decision or an outcome is judged by dispatch's rules or by the old
    // ones, and which depends on the marker; while it may be lost, only a
    // decision chain already known is judged at all.
    if (_markerMayBeLost case final hole?
        when (decisionKind || kind == Kind.outcomeOfProposedAction) &&
            !_proposalOf.containsKey(previousStart)) {
      return 'hole ${hole.hex}';
    }
    final assigns = ownership == OwnershipKind.usersAssignedToTrajectory;
    final decides = _dispatching && decisionKind;
    final DecisionBody? decision;
    if (decides) {
      decision = DecisionBody.parse(body);
      if (decision == null) return 'decision-body';
    } else {
      decision = null;
    }
    if (header.previous != null) {
      if (assigns) return 'users-assigned-not-root';
      if (_proposalOf[previousStart] case final proposal?) {
        return _extendDecision(user, decisionKind, proposal);
      }
      if (decides) return 'decision-not-root';
      return owned(_trajectoryOf[previousStart]);
    }
    if (assigns) {
      return _refuseUsersAssigned(body);
    }
    if (decision != null) return _refuseDecision(decision);
    if (_dispatching && kind == Kind.outcomeOfProposedAction) {
      return 'outcome-not-root';
    }
    if (!_attaching.contains(kind)) return null;
    final parent = _parentIn(body);
    if (parent == null) return 'no-parent';
    final start = _chainOf[parent];
    if (start == null) return 'unknown ${parent.hex}';
    if (_holes.contains(start)) return 'hole ${start.hex}';
    final trajectory = _trajectoryOf[start];
    return trajectory == null ? 'parent-unowned' : owned(trajectory);
  }

  /// Why a `users-assigned-to-trajectory` with [body] cannot root a
  /// trajectory's chain: its body is not one, its trajectory was assigned
  /// before, it was closed or its mission ended, a user it names is not one, or an
  /// open trajectory holds either user. A trajectory's two users are never
  /// the same user, and no user is in use by two open trajectories, as
  /// either. Under a `one-user:` line, both users must be that one user,
  /// and its own trajectories may share it; any other open trajectory still
  /// keeps its users to itself.
  String? _refuseUsersAssigned(Uint8List body) {
    final a = _UsersAssigned.parse(body);
    if (a == null) return 'users-assigned-body';
    if (_trajectories.containsKey(a.trajectory)) {
      return 'users-assigned-again ${a.trajectory.hex}';
    }
    // A trajectory can be closed before its users are assigned.
    if (_closedTrajectories.contains(a.trajectory)) {
      return 'trajectory-closed ${a.trajectory.hex}';
    }
    if (_endedMissions.contains(a.mission)) {
      return 'mission-ended ${a.mission.hex}';
    }
    final loopUser = _uid(a.loopUser);
    if (loopUser == null) return 'no-user ${a.loopUser}';
    final suit = _uid(a.suit);
    if (suit == null) return 'no-user ${a.suit}';
    // The line's user, looked up as the assignment's are, so both sides of
    // the comparison come from one lookup.
    final oneName = _senders._oneUser;
    final one = oneName == null ? null : _uid(oneName);
    if (oneName != null && one == null) return 'no-user $oneName';
    if (one != null) {
      if (loopUser != one) return 'not-one-user ${a.loopUser}';
      if (suit != one) return 'not-one-user ${a.suit}';
    } else if (loopUser == suit) {
      return 'in-use ${a.suit}';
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
      if (inUse.contains(loopUser)) return 'in-use ${a.loopUser}';
      if (inUse.contains(suit)) return 'in-use ${a.suit}';
    }
    return null;
  }

  UserId? _uid(String user) => _uids.putIfAbsent(user, () => _uidOf(user));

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
    _added(logbook.addEntry(bytes), _Header(kind, previous), bytes);
  }

  static Uint8List _entryBytes(Kind kind, ObjectId? previous, Uint8List rest) =>
      Uint8List.fromList([
        ...utf8.encode('$kind\n${previous?.hex ?? '-'}\n'),
        ...rest,
      ]);

  Future<void> _serve(Socket socket) async {
    final reading = _socketUserReader.read(socket);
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
      final answer = tooLarge
          ? 'refused too-large'
          : _answer(reading, request.takeBytes());
      socket.add(utf8.encode('${OneLine.of(answer)}\n'));
      await socket.close();
    } on SocketException {
      socket.destroy();
    }
  }

  /// Checks [request] from the user in [reading] and adds it, all in one
  /// synchronous step, so no other request comes between the check and the
  /// add. A request whose user the kernel did not name is refused with why,
  /// which `WhyUnread` prints on one line.
  String _answer(SocketUserReading reading, Uint8List request) {
    final header = _Header.parse(request);
    if (header == null) return 'refused no-header';
    final Kind(:name) = header.kind;
    final UserId user;
    switch (reading) {
      case UserRead(user: final read):
        user = read;
      case Unread(:final why):
        return 'refused kind $name for user unknown: $why';
    }
    if (!_senders.allows(user, header.kind)) {
      return 'refused kind $name for user $user';
    }
    final entry = ObjectId.of(request);
    if (_holes.contains(entry)) return _heal(request, entry);
    if (_entries.containsKey(entry)) return 'refused duplicate ${entry.hex}';
    final previous = header.previous;
    if (previous != null && !_chainOf.containsKey(previous)) {
      return 'refused unknown ${previous.hex}';
    }
    // Ownership before the tip, so a sender is only ever told the tip of a
    // chain it may extend.
    if (_ownership(user, header, request) case final why?) {
      return 'refused $why';
    }
    if (previous != null) {
      final start = _chainOf[previous]!;
      if (_tipOf[start] != previous) {
        return 'refused not-tip ${_tipOf[start]!.hex}';
      }
    }
    // After ownership, so a chain that is closed for good says so.
    if (previous != null) {
      if (_holeOn(_chainOf[previous]!) case final hole?) {
        return 'refused hole ${hole.hex}';
      }
    }
    try {
      _added(logbook.addEntry(request), header, request);
      if (OwnershipKind.of(header.kind) ==
          OwnershipKind.usersAssignedToTrajectory) {
        _recordUids(entry);
      }
      return 'ok ${entry.hex}';
    } on FileSystemException catch (e) {
      // An add that failed keeping the object added nothing, but one that
      // failed writing the entry line may have left it in: read the chains
      // back rather than guess.
      _load();
      return 'failed ${e.message}';
    }
  }

  /// Keeps [request], the lost bytes of the hole [entry], and reads the
  /// logbook back with them. The entry went through every check when it was
  /// recorded, so none runs again, and no entry is added.
  String _heal(Uint8List request, ObjectId entry) {
    try {
      if (!logbook.keep(request)) return 'refused unknown ${entry.hex}';
    } on FileSystemException catch (e) {
      return 'failed ${e.message}';
    } finally {
      _load();
      _reads?.added();
    }
    return 'ok ${entry.hex}';
  }
}

/// The read socket's way into the service: a [_ReaderView] for each reader,
/// and read records written as the service's own entries.
final class _Readers implements ReadableLogbook {
  _Readers(this._service);

  final LogbookService _service;

  @override
  LogAsReaderSeesIt viewFor(UserId reader) =>
      _ReaderView(_service, _service._senders._reads[reader]);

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
      stderr.writeln('is_logbook service: a ${read.kind} was not recorded: $e');
      return false;
    }
  }
}

/// The logbook as a reader granted [_grant] may see it (null: nothing).
/// The one place the read socket's answers are filtered: an entry is
/// visible when [_grant] covers its kind, and an entry with no kind (no
/// header, or lost bytes) only to a reader granted every kind.
final class _ReaderView implements LogAsReaderSeesIt {
  _ReaderView(this._service, this._grant);

  final LogbookService _service;
  final _KindsRead? _grant;

  bool _visible(ObjectId entry) =>
      _grant?.covers(switch (_service._at[entry]) {
        final at? => _service._order[at].header.kind,
        null => null,
      }) ??
      false;

  @override
  bool get grantsEveryKind => _grant is _EveryKind;

  @override
  bool grants(Kind kind) => _grant?.covers(kind) ?? false;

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
    if (raw == null || !_visible(entry)) return const NotHeld();
    final Uint8List? bytes;
    try {
      bytes = _service.logbook.get(entry);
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

  SeenEntry _seen(ObjectId entry, _Header? header, Uint8List bytes) => (
    id: entry,
    kind: header?.kind,
    previous: header?.previous,
    trajectory: _service._trajectoryOf[_service._chainOf[entry]]?.id,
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
        return switch (service.logbook.get(indexed.entry)) {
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

  /// The trajectory a `trajectory-closed` entry's [body] names: a JSON object
  /// whose `trajectory` is a trajectory id. The rest of the body is the
  /// docking station's to read. Null when it names none.
  static _TrajectoryId? trajectoryClosedIn(Uint8List body) =>
      switch (_json(body)) {
        {'trajectory': final String trajectory} => parse(trajectory),
        _ => null,
      };
}

/// The id of a mission, which a `mission-ended` closes.
final class _MissionId extends Sha256Name {
  _MissionId._(super.digest);

  static _MissionId? parse(String s) => switch (Sha256Name.digestOfHex(s)) {
    final d? => _MissionId._(d),
    null => null,
  };

  /// The mission a `mission-ended` entry's [body] names: a JSON object whose
  /// `mission` is a mission id. The rest of the body is the docking
  /// station's to read. Null when it names none.
  static _MissionId? missionEndedIn(Uint8List body) => switch (_json(body)) {
    {'mission': final String mission} => parse(mission),
    _ => null,
  };
}

/// [body] as JSON, or null when it is not.
Object? _json(Uint8List body) {
  try {
    return jsonDecode(utf8.decode(body));
  } on FormatException {
    return null;
  }
}

/// A trajectory as its `users-assigned-to-trajectory` entry handed it
/// out: its id, its mission, the one user who may extend its chains, and the
/// user that wears its suit. A user that could not be found is null, and
/// matches no sender.
final class _Trajectory {
  _Trajectory(this.id, this.mission, this.assignment, this.names);

  final _TrajectoryId id;
  final _MissionId mission;

  /// The `users-assigned-to-trajectory` entry that roots its chain.
  final ObjectId assignment;

  /// Its two users as that entry names them.
  final ({String loopUser, String suit}) names;

  /// Its two users' uids: as its `users-assigned-uids` records them once
  /// [uidsRecorded], or else as they were last looked up.
  UserId? loopUser;
  UserId? suit;

  /// Whether a `users-assigned-uids` gave [loopUser] and [suit].
  var uidsRecorded = false;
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

  static _UsersAssignedUids? parse(Uint8List body) {
    final json = _json(body);
    if (json
        case {
          'assignment': final String assignment,
          'loopUser': final int loopUser,
          'suit': final int suit,
        }
        when json.length == 3) {
      return switch ((
        ObjectId.parse(assignment),
        UserId.parse(loopUser),
        UserId.parse(suit),
      )) {
        (final a?, final l?, final s?) => _UsersAssignedUids(a, l, s),
        _ => null,
      };
    }
    return null;
  }
}

/// A `users-assigned-to-trajectory` entry's body, read strictly: exactly
/// `{"trajectory","mission","loopUser","suit"}`, the ids in lower-case
/// hex and the users as names or uids.
final class _UsersAssigned {
  _UsersAssigned(this.trajectory, this.mission, this.loopUser, this.suit);

  final _TrajectoryId trajectory;
  final _MissionId mission;
  final String loopUser;
  final String suit;

  /// A user's name or uid, never one `id` could read as an option.
  static final _user = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9._-]*$');

  static _UsersAssigned? parse(Uint8List body) {
    final json = _json(body);
    if (json
        case {
          'trajectory': final String trajectory,
          'mission': final String mission,
          'loopUser': final String loopUser,
          'suit': final String suit,
        }
        when json.length == 4 &&
            _user.hasMatch(loopUser) &&
            _user.hasMatch(suit)) {
      return switch ((
        _TrajectoryId.parse(trajectory),
        _MissionId.parse(mission),
      )) {
        (final t?, final m?) => _UsersAssigned(t, m, loopUser, suit),
        _ => null,
      };
    }
    return null;
  }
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
