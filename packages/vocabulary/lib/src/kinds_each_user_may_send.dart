import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';

import 'body_lines.dart';
import 'kind.dart';
import 'user_id.dart';

/// The body of a [Kind.kindsEachUserMaySend] entry: the kinds each user may
/// send under the sender table one `started` entry holds, with every user
/// as the uid the service found for it at that start and enforces.
///
/// Written one way only: the [started] entry's id on the first line, then a
/// line per user, `<uid> <kind> <kind>…`, users by ascending uid and each
/// user's kinds by name, every line ending in a newline. A user with no
/// kinds has no line.
final class KindsEachUserMaySend {
  KindsEachUserMaySend._(this.started, this._kinds);

  /// The kinds each user in [kinds] may send under the table [started]
  /// holds. Users given no kinds are left out.
  factory KindsEachUserMaySend.of(
    ObjectId started,
    Map<UserId, Set<SenderWritableKind>> kinds,
  ) => KindsEachUserMaySend._(started, {
    for (final MapEntry(key: user, value: sent) in kinds.entries)
      if (sent.isNotEmpty) user: Set.unmodifiable(sent),
  });

  /// The `started` entry whose table this is.
  final ObjectId started;

  final Map<UserId, Set<SenderWritableKind>> _kinds;

  /// Every user who may send [kind].
  Set<UserId> sendersOf(SenderWritableKind kind) => {
    for (final MapEntry(key: user, value: sent) in _kinds.entries)
      if (sent.contains(kind)) user,
  };

  /// Every kind some user may send.
  Set<SenderWritableKind> get sendable => {
    for (final sent in _kinds.values) ...sent,
  };

  /// The kinds [user] may send; empty when none.
  Set<SenderWritableKind> kindsOf(UserId user) => _kinds[user] ?? const {};

  /// [body] read back; null unless it is written exactly the one way
  /// [encode] writes it.
  static KindsEachUserMaySend? parse(Uint8List body) {
    final first = firstLine(body);
    if (first == null) return null;
    final (startedText, rest) = first;
    final started = ObjectId.parse(startedText);
    if (started == null) return null;
    final kinds = <UserId, Set<SenderWritableKind>>{};
    var remaining = rest;
    while (remaining.isNotEmpty) {
      final next = firstLine(remaining);
      if (next == null) return null;
      final (line, after) = next;
      final [userText, ...kindTexts] = line.split(' ');
      final user = userIdText(userText);
      if (user == null || kindTexts.isEmpty) return null;
      final sent = <SenderWritableKind>{};
      for (final text in kindTexts) {
        final kind = Kind.parse(text);
        if (kind == null) return null;
        sent.add(kind);
      }
      kinds[user] = sent;
      remaining = after;
    }
    final read = KindsEachUserMaySend.of(started, kinds);
    // Only the one written form: anything else (an order, a repeat, a
    // second space) encodes to other bytes.
    return _sameBytes(read.encode(), body) ? read : null;
  }

  Uint8List encode() {
    final users = _kinds.keys.toList()
      ..sort((a, b) => a.number.compareTo(b.number));
    final text = StringBuffer('${started.hex}\n');
    for (final user in users) {
      final names = [for (final kind in _kinds[user]!) kind.name]..sort();
      text.writeln('${user.number} ${names.join(' ')}');
    }
    return ascii.encode(text.toString());
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
