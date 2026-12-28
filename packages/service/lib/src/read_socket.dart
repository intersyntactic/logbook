/// The logbook's read socket: the requests a reader may make, and every
/// answer it is sent.
///
/// Nothing in this library can reach the logbook except through a
/// [LogAsReaderSeesIt], the logbook as one reader may see it. So no answer
/// built here can carry an entry, a tip or a position the reader may not
/// see: deciding what a reader may see is the view's job alone.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:is_unix_socket_user_check/is_unix_socket_user_check.dart';

/// An entry as a reader is sent it: its id, its header (null kind and
/// previous for an entry with none), the trajectory that owns its chain,
/// and its bytes.
typedef SeenEntry = ({
  ObjectId id,
  Kind? kind,
  ObjectId? previous,
  Sha256Name? trajectory,
  Uint8List bytes,
});

/// The logbook as one reader may see it. Every answer on the read socket is
/// built from this alone, and each member answers only from the entries the
/// reader may see.
abstract interface class LogAsReaderSeesIt {
  /// Whether the reader may read every kind, and entries with no header.
  bool get grantsEveryKind;

  /// Whether the reader may read entries of [kind].
  bool grants(Kind kind);

  /// The entries of [kinds] the reader may see, in the logbook's order, from
  /// its start.
  EntryFeed feed(KindsAsked kinds);

  /// The entries of [kinds] the reader may see, in the logbook's order,
  /// after [entry]. Null when [entry] is one the reader may not see, or one
  /// the logbook does not hold: the two are the same to the reader.
  EntryFeed? feedAfter(KindsAsked kinds, ObjectId entry);

  /// The last entry in the logbook's order the reader may see; null when
  /// there is none.
  ObjectId? get last;

  /// [entry] as the reader may have it.
  GetAnswer get(ObjectId entry);

  /// The last entry the reader may see on [entry]'s chain.
  TipAnswer tip(ObjectId entry);

  /// Whether the reader may be passed the live text under [permission].
  ListenAnswer listen(ObjectId permission);
}

/// What `listen` finds.
sealed class ListenAnswer {
  const ListenAnswer();
}

/// The reader may listen, until [ended] says no more text can come.
final class MayListen extends ListenAnswer {
  const MayListen(this.ended);

  /// Whether the text has ended, read now.
  final bool Function() ended;
}

/// The reader may not listen, for [refusal].
final class MayNotListen extends ListenAnswer {
  const MayNotListen(this.refusal);

  final ReadRefusal refusal;
}

/// A subscription's walk through the logbook's order.
abstract interface class EntryFeed {
  /// The next step for the reader; null when it has been sent every entry
  /// the logbook holds now. Called again after an add, it goes on from
  /// there. An entry it is owed whose bytes cannot be read is a step of its
  /// own, never skipped.
  FeedStep? next();
}

/// What a subscription's walk comes to next.
sealed class FeedStep {
  const FeedStep();
}

/// An entry to send.
final class Fed extends FeedStep {
  const Fed(this.entry);

  final SeenEntry entry;
}

/// An entry the reader is owed whose bytes are `missing` or `corrupt`.
final class FedLost extends FeedStep {
  const FedLost(this.entry, this.why);

  final ObjectId entry;
  final LostBytes why;
}

/// An entry the reader is owed whose bytes could not be read.
final class FedFailed extends FeedStep {
  const FedFailed(this.why);

  final OneLine why;
}

/// Text that is one line, so it cannot add a line to the protocol.
final class OneLine {
  const OneLine._(this.text);

  /// [text] with each line break made a space.
  factory OneLine.of(String text) =>
      OneLine._(text.replaceAll(RegExp(r'[\r\n]'), ' '));

  final String text;

  @override
  String toString() => text;
}

/// What the read socket needs of the logbook: a view for each reader, and a
/// way to record reads.
abstract interface class ReadableLogbook {
  /// The logbook as [reader], on the other end of [connection], may see it.
  LogAsReaderSeesIt viewFor(UserId reader, Socket connection);

  /// Adds [read] to the logbook as an entry the service writes. False when
  /// it could not be added.
  bool record(ReadRecord read);
}

/// The kinds a subscription asks for: every kind, or some.
sealed class KindsAsked {
  const KindsAsked();

  /// `*`, or kind names joined by commas; null when any name is no kind.
  static KindsAsked? parse(String words) {
    if (words == '*') return const EveryKindAsked();
    final kinds = <Kind>{};
    for (final name in words.split(',')) {
      final kind = Kind.read(name);
      if (kind == null) return null;
      kinds.add(kind);
    }
    return SomeKindsAsked(kinds);
  }

  /// Whether an entry of [kind] is one asked for.
  bool wants(Kind kind);
}

final class EveryKindAsked extends KindsAsked {
  const EveryKindAsked();

  @override
  bool wants(Kind kind) => true;

  @override
  String toString() => '*';
}

final class SomeKindsAsked extends KindsAsked {
  const SomeKindsAsked(this.kinds);

  final Set<Kind> kinds;

  @override
  bool wants(Kind kind) => kinds.contains(kind);

  @override
  String toString() => kinds.join(',');
}

/// Where a subscription starts: the logbook's start, or just after an entry.
sealed class SubscribeFrom {
  const SubscribeFrom();

  /// `start`, or an entry's id; null when [word] is neither.
  static SubscribeFrom? parse(String word) => word == 'start'
      ? const FromStart()
      : switch (ObjectId.parse(word)) {
          final entry? => FromAfter(entry),
          null => null,
        };
}

final class FromStart extends SubscribeFrom {
  const FromStart();

  @override
  String toString() => 'start';
}

final class FromAfter extends SubscribeFrom {
  const FromAfter(this.entry);

  final ObjectId entry;

  @override
  String toString() => entry.hex;
}

/// What `get` finds.
sealed class GetAnswer {
  const GetAnswer();
}

/// The entry, and the 96 bytes that record it when the reader may see every
/// entry (they name the entry before it in the whole logbook). Sent as
/// `subscribe` sends an entry, with the 96 bytes in hex after the
/// trajectory, or `-`. The bytes alone prove themselves: they hash to the
/// entry's id. The 96 bytes name it as their object, for a reader that also
/// checks the logbook's chain.
final class Got extends GetAnswer {
  const Got(this.entry, this.record);

  final SeenEntry entry;
  final Uint8List? record;
}

/// An entry the logbook does not hold, or one the reader may not see.
final class NotHeld extends GetAnswer {
  const NotHeld();
}

/// An entry the reader may see whose bytes are `missing` or `corrupt`.
final class Unreadable extends GetAnswer {
  const Unreadable(this.why);

  final LostBytes why;
}

enum LostBytes { missing, corrupt }

/// What `tip` finds.
sealed class TipAnswer {
  const TipAnswer();
}

/// The last entry the reader may see on the entry's chain.
final class TipFound extends TipAnswer {
  const TipFound(this.tip);

  final ObjectId tip;
}

/// An entry the reader may see that is in no chain: it has no header, or
/// could not join the chain its header names. It has no tip.
final class InNoChain extends TipAnswer {
  const InNoChain();
}

/// An entry the logbook does not hold, or one the reader may not see.
final class TipNotHeld extends TipAnswer {
  const TipNotHeld();
}

/// An entry whose bytes could not be read, with why on one line.
final class GetFailed extends GetAnswer {
  const GetFailed(this.why);

  final OneLine why;
}

/// Why a read is refused. Two refusals are equal when they are counted
/// together, which is by case alone: nothing a reader chooses (an entry's
/// id, a kind's name) is part of the count, so a reader cannot make a new
/// count, and a new record, by choosing a new one.
sealed class ReadRefusal {
  const ReadRefusal();

  /// What follows `refused ` on the wire.
  String get why;

  /// The refusal's name in a `read-refused` record.
  String get name;

  /// What a `read-refused` record holds beyond [name]; empty for none.
  Map<String, Object> get detail => const {};
}

/// The kernel did not name the user on the other end.
final class UserUnknown extends ReadRefusal {
  const UserUnknown(this.reason);

  final WhyUnread reason;

  @override
  String get why => 'user unknown: $reason';

  @override
  String get name => 'user-unknown';

  @override
  Map<String, Object> get detail => {'why': '$reason'};

  @override
  bool operator ==(Object other) => other is UserUnknown;

  @override
  int get hashCode => (UserUnknown).hashCode;
}

/// A line that is no request.
final class NotARequest extends ReadRefusal {
  const NotARequest();

  @override
  String get why => 'not-a-request';

  @override
  String get name => 'not-a-request';

  @override
  bool operator ==(Object other) => other is NotARequest;

  @override
  int get hashCode => (NotARequest).hashCode;
}

/// A subscription naming [kind] (null for `*`), which the reader's grant
/// does not give it.
final class NotGranted extends ReadRefusal {
  const NotGranted(this.kind);

  final Kind? kind;

  @override
  String get why => 'not-granted ${kind ?? '*'}';

  @override
  String get name => 'not-granted';

  @override
  Map<String, Object> get detail => {'kind': '${kind ?? '*'}'};

  /// Counted without its kind: any name can be a kind, so a reader naming
  /// new ones would otherwise write a record per name.
  @override
  bool operator ==(Object other) => other is NotGranted;

  @override
  int get hashCode => (NotGranted).hashCode;
}

/// An entry the reader may not see, or one the logbook does not hold.
final class Unknown extends ReadRefusal {
  const Unknown(this.entry);

  final ObjectId entry;

  @override
  String get why => 'unknown ${entry.hex}';

  @override
  String get name => 'unknown';

  @override
  bool operator ==(Object other) => other is Unknown;

  @override
  int get hashCode => (Unknown).hashCode;
}

/// A live permission of the reader's driver that the reader may not listen
/// on: its user has no open take of it, or another process of that user is the
/// live one.
final class NotTaken extends ReadRefusal {
  const NotTaken(this.permission);

  final ObjectId permission;

  @override
  String get why => 'not-taken ${permission.hex}';

  @override
  String get name => 'not-taken';

  @override
  bool operator ==(Object other) => other is NotTaken;

  @override
  int get hashCode => (NotTaken).hashCode;
}

/// A live permission whose take, or the outcome after it, may be in the lost
/// bytes of [hole].
final class MayBeLost extends ReadRefusal {
  const MayBeLost(this.hole);

  final ObjectId hole;

  @override
  String get why => 'hole ${hole.hex}';

  @override
  String get name => 'hole';

  @override
  bool operator ==(Object other) => other is MayBeLost;

  @override
  int get hashCode => (MayBeLost).hashCode;
}

/// A read the service records: an accepted subscription, or a refusal.
sealed class ReadRecord {
  const ReadRecord();

  /// The kind of entry this record is, [Kind.readAccepted] or
  /// [Kind.readRefused]; no sender may send either.
  Kind get kind;

  /// The record's fields, which the service writes as a JSON object.
  Map<String, Object?> get fields;
}

/// A subscription of [user] to [kinds] from [from], accepted: the [count]th
/// of [user]'s since the service started.
final class ReadAccepted extends ReadRecord {
  const ReadAccepted(this.user, this.kinds, this.from, this.count);

  final UserId user;
  final KindsAsked kinds;
  final SubscribeFrom from;
  final int count;

  @override
  Kind get kind => Kind.readAccepted;

  @override
  Map<String, Object?> get fields => {
    'count': count,
    'user': user.number,
    'kinds': switch (kinds) {
      EveryKindAsked() => '*',
      SomeKindsAsked(:final kinds) => [for (final k in kinds) k.name],
    },
    'from': '$from',
  };
}

/// [refusal] of [user] (null when the kernel named none), the [count]th
/// time since the service started.
final class ReadRefused extends ReadRecord {
  const ReadRefused(this.user, this.refusal, this.count);

  final UserId? user;
  final ReadRefusal refusal;
  final int count;

  @override
  Kind get kind => Kind.readRefused;

  @override
  Map<String, Object?> get fields => {
    'user': user?.number,
    'refused': refusal.name,
    ...refusal.detail,
    'count': count,
  };
}

/// Serves the read socket for [_logbook], reading who is on the other end
/// of each connection with [_socketUserReader].
///
/// Accepted subscriptions are counted per user, refusals per user and
/// refusal, and each is recorded when its count is 1, 2, 4, 8 and so on, so
/// a reader that reconnects in a loop adds a few entries, not one per
/// attempt. Neither count is keyed on anything the reader names, so a
/// reader cannot add records by asking in new ways.
final class ReadSocket {
  ReadSocket(this._logbook, this._socketUserReader);

  /// About how many bytes are sent before waiting for the reader to take them.
  static const batchBytes = 64 << 10;

  final ReadableLogbook _logbook;
  final SocketUserReader _socketUserReader;
  final _subscriptions = <_Subscription>{};

  /// The one listener on each live permission that has one.
  final _listeners = <ObjectId, _Listener>{};
  final _refusals = <(UserId?, ReadRefusal), int>{};
  final _accepted = <UserId, int>{};

  /// Every connection not yet dropped, subscribed or not.
  final _connections = <Socket>{};

  /// Whether [close] has run: nothing more is answered, so nothing more is
  /// recorded in a logbook that may be closed.
  var _closed = false;

  /// Reads one request line from a reader, then answers it. A reader only
  /// ever reads: what it sends is never written to the logbook, though the
  /// service may record that it read.
  void serve(Socket socket) {
    if (_closed) return socket.destroy();
    _connections.add(socket);
    final reading = _socketUserReader.read(socket);
    final line = BytesBuilder();
    var answered = false;
    socket.listen(
      (chunk) {
        if (answered || _closed) return;
        // A request is one line of at most 4096 bytes: no more is kept, and
        // a longer one is answered as no request.
        final nl = chunk.indexOf(0x0a);
        final end = nl < 0 ? chunk.length : nl;
        final room = 4097 - line.length;
        line.add(Uint8List.sublistView(chunk, 0, end < room ? end : room));
        if (nl < 0 && line.length <= 4096) return;
        answered = true;
        final request = line.takeBytes();
        // A line past the limit is never parsed, so no prefix of one can
        // read as a request.
        _answer(
          socket,
          reading,
          request.length > 4096
              ? ''
              : ascii.decode(request, allowInvalid: true),
        );
      },
      onDone: () => _drop(socket),
      onError: (Object _) => _drop(socket),
    );
    socket.done.catchError((Object _) => _drop(socket));
  }

  /// Sends each subscriber what the logbook now holds for it.
  void added() {
    for (final subscription in _subscriptions.toList()) {
      _pump(subscription);
    }
    for (final listener in _listeners.values.toList()) {
      _sendNext(listener);
    }
  }

  /// Passes [text] to whoever listens on [permission], in place of any text
  /// still waiting for it. False when nobody does, or no more may come.
  bool passOn(ObjectId permission, LiveText text) {
    final listener = _listeners[permission];
    if (listener == null || listener.ended()) return false;
    listener.waiting = text;
    _sendNext(listener);
    return true;
  }

  /// Sends [listener] the text waiting for it, or `ended` when none is and
  /// none can come. Nothing while an earlier text is on its way, so a listener
  /// that stops reading holds one text here and one in its socket.
  void _sendNext(_Listener listener) {
    if (listener.sending) return;
    final socket = listener.socket;
    final text = listener.waiting;
    if (text == null) {
      if (!listener.ended()) return;
      _listeners.remove(listener.permission);
      socket
        ..add(ascii.encode('ended\n'))
        ..close();
      return;
    }
    listener.waiting = null;
    socket
      ..add(ascii.encode('text ${text.bytes.length}\n'))
      ..add(text.bytes);
    _flush(listener);
  }

  /// Waits for what was just added to go to [listener], then sends the next.
  void _flush(_Listener listener) {
    listener.sending = true;
    listener.socket.flush().then((_) {
      listener.sending = false;
      if (_listeners[listener.permission] == listener) _sendNext(listener);
    }, onError: (Object _) => _drop(listener.socket));
  }

  /// Ends every connection, subscribed or still sending its request, and
  /// answers nothing after.
  void close() {
    _closed = true;
    for (final subscription in _subscriptions) {
      subscription.dropped = true;
    }
    _subscriptions.clear();
    _listeners.clear();
    for (final socket in _connections.toList()) {
      socket.destroy();
    }
    _connections.clear();
  }

  void _drop(Socket socket) {
    _connections.remove(socket);
    _listeners.removeWhere((_, listener) => listener.socket == socket);
    _subscriptions.removeWhere((subscription) {
      if (subscription.socket != socket) return false;
      subscription.dropped = true;
      return true;
    });
    socket.destroy();
  }

  /// Counts [refusal] of [user], and records it when the count is a power
  /// of two: the refusal is answered either way.
  void _count(UserId? user, ReadRefusal refusal) {
    final key = (user, refusal);
    final count = _refusals[key] = (_refusals[key] ?? 0) + 1;
    // Counted whether or not its record is written: a refusal grants
    // nothing, and retrying a failed record at every refusal would write
    // one entry per attempt while storage fails.
    if (_isRecorded(count)) {
      _logbook.record(ReadRefused(user, refusal, count));
    }
  }

  /// Whether the [count]th of something is recorded: when it is a power of
  /// two.
  static bool _isRecorded(int count) => count & (count - 1) == 0;

  /// `get <entry>`, `tip <entry>`, `listen <permission>`, or `subscribe <kinds> from <entry>`, from
  /// the user in [reading]: `<kinds>` is `*` or names joined by commas, and
  /// what comes after `from` is an entry, or `start` for the logbook's start.
  void _answer(Socket socket, SocketUserReading reading, String request) {
    void say(String line) {
      socket.add(utf8.encode('${OneLine.of(line)}\n'));
      socket.close();
    }

    void refuse(UserId? user, ReadRefusal refusal) {
      say('refused ${refusal.why}');
      _count(user, refusal);
    }

    final UserId user;
    switch (reading) {
      case UserRead(user: final read):
        user = read;
      case Unread(:final why):
        return refuse(null, UserUnknown(why));
    }
    final view = _logbook.viewFor(user, socket);
    switch (request.split(' ')) {
      case ['get', final hex] when ObjectId.parse(hex) != null:
        final entry = ObjectId.parse(hex)!;
        switch (view.get(entry)) {
          case Got(entry: final seen, :final record):
            final hex = record == null ? '-' : _hex(record);
            socket
              ..add(utf8.encode('${_entryLine(seen)} $hex\n'))
              ..add(seen.bytes)
              ..close();
          case NotHeld():
            say('none ${entry.hex}');
            _count(user, Unknown(entry));
          case Unreadable(:final why):
            say('unreadable ${entry.hex} ${why.name}');
          case GetFailed(:final why):
            say('failed $why');
        }
      case ['tip', final hex] when ObjectId.parse(hex) != null:
        final entry = ObjectId.parse(hex)!;
        switch (view.tip(entry)) {
          case TipFound(:final tip):
            say('tip ${tip.hex}');
          case InNoChain():
            say('nochain ${entry.hex}');
          case TipNotHeld():
            refuse(user, Unknown(entry));
        }
      case ['listen', final hex] when ObjectId.parse(hex) != null:
        final permission = ObjectId.parse(hex)!;
        switch (view.listen(permission)) {
          case MayNotListen(:final refusal):
            refuse(user, refusal);
          case MayListen(:final ended):
            // This is the user's live process, so an earlier connection is
            // one it has left, whether or not its close has been read yet.
            if (_listeners[permission] case final left?) _drop(left.socket);
            // No record: the take this listener holds is one.
            final listener = _Listener(socket, permission, ended);
            _listeners[permission] = listener;
            socket.add(ascii.encode('listening\n'));
            _flush(listener);
        }
      case ['subscribe', final words, 'from', final after]:
        final kinds = KindsAsked.parse(words);
        final from = SubscribeFrom.parse(after);
        if (kinds == null || from == null) {
          return refuse(user, const NotARequest());
        }
        if (_notGranted(view, kinds) case final refusal?) {
          return refuse(user, refusal);
        }
        final EntryFeed feed;
        switch (from) {
          case FromStart():
            feed = view.feed(kinds);
          case FromAfter(:final entry):
            final after = view.feedAfter(kinds, entry);
            if (after == null) return refuse(user, Unknown(entry));
            feed = after;
        }
        // Counted only once its record, when one is due, is written: a
        // subscription whose record failed is refused, and is not counted.
        final count = (_accepted[user] ?? 0) + 1;
        if (_isRecorded(count) &&
            !_logbook.record(ReadAccepted(user, kinds, from, count))) {
          return say('failed the read could not be recorded');
        }
        _accepted[user] = count;
        // The backlog and the live entries are one walk through the order,
        // so none is missed or sent twice.
        final subscription = _Subscription(socket, view, feed);
        _subscriptions.add(subscription);
        _pump(subscription);
      case _:
        refuse(user, const NotARequest());
    }
  }

  /// Why [view]'s reader may not subscribe to [kinds]; null when it may.
  static NotGranted? _notGranted(LogAsReaderSeesIt view, KindsAsked kinds) =>
      switch (kinds) {
        EveryKindAsked() =>
          view.grantsEveryKind ? null : const NotGranted(null),
        SomeKindsAsked(:final kinds) => switch (kinds.where(
          (k) => !view.grants(k),
        )) {
          final refused when refused.isEmpty => null,
          final refused => NotGranted(refused.first),
        },
      };

  /// Sends [subscription] what its feed holds, a batch at a time, and the
  /// next batch only once the last has gone to the reader: a reader that
  /// stops reading holds one batch here, no more. Says `caught-up` the first
  /// time the feed runs out.
  void _pump(_Subscription subscription) {
    if (subscription.sending || subscription.dropped) return;
    final socket = subscription.socket;
    var batch = 0;
    while (batch < batchBytes) {
      switch (subscription.feed.next()) {
        case Fed(entry: final seen):
          final line = utf8.encode('${_entryLine(seen)}\n');
          socket
            ..add(line)
            ..add(seen.bytes);
          batch += line.length + seen.bytes.length;
          continue;
        case null:
          if (!subscription.caughtUp) {
            subscription.caughtUp = true;
            final head = subscription.view.last?.hex ?? 'start';
            final line = utf8.encode('caught-up $head\n');
            socket.add(line);
            batch += line.length;
          }
        // An entry the reader is owed that cannot be read ends the
        // subscription with why, rather than be skipped for the rest.
        case FedLost(:final entry, :final why):
          return _end(
            subscription,
            'failed unreadable ${entry.hex} ${why.name}',
          );
        case FedFailed(:final why):
          return _end(subscription, 'failed $why');
      }
      break;
    }
    if (batch == 0) return;
    // Dart refuses an add while a flush is running, so nothing more is sent
    // until this batch has gone.
    subscription.sending = true;
    socket.flush().then((_) {
      subscription.sending = false;
      _pump(subscription);
    }, onError: (Object _) => _drop(socket));
  }

  /// Sends [subscription] its last [line] after what is already on its way,
  /// and ends it.
  void _end(_Subscription subscription, String line) {
    subscription.dropped = true;
    _subscriptions.remove(subscription);
    subscription.socket
      ..add(utf8.encode('${OneLine.of(line)}\n'))
      ..close();
  }

  /// `entry <id> <kind> <previous> <length> <trajectory>` for [seen] (`-`
  /// for its kind and previous when it has no header): `<trajectory>` owns
  /// the entry's chain, `-` when none does.
  static String _entryLine(SeenEntry seen) =>
      'entry ${seen.id.hex} ${seen.kind ?? '-'} '
      '${seen.previous?.hex ?? '-'} ${seen.bytes.length} '
      '${seen.trajectory?.hex ?? '-'}';

  static String _hex(Uint8List bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// A reader passed the live text under [permission], on [socket].
final class _Listener {
  _Listener(this.socket, this.permission, this.ended);

  final Socket socket;
  final ObjectId permission;

  /// Whether no more text can come, read now.
  final bool Function() ended;

  /// The newest text not yet on its way.
  LiveText? waiting;

  /// Whether something is on its way to the reader.
  var sending = false;
}

/// A reader subscribed through [view], on [socket], walking [feed].
final class _Subscription {
  _Subscription(this.socket, this.view, this.feed);

  final Socket socket;
  final LogAsReaderSeesIt view;
  final EntryFeed feed;

  /// Whether a batch is on its way to the reader.
  var sending = false;

  var caughtUp = false;

  /// Whether the reader has gone: nothing more is sent.
  var dropped = false;
}
