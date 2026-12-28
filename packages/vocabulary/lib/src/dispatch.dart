import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';

import 'attached_body.dart';
import 'body_lines.dart';

/// The name of a driver, as the sender table's `driver:` line and an
/// `Allow` decision's `driver` line write it: letters, digits, `.`, `_`
/// and `-`.
final class DriverName {
  DriverName._(this.name);

  final String name;

  static final _name = RegExp(r'^[A-Za-z0-9._-]+$');

  /// [s] as a driver name; null unless it is one.
  static DriverName? parse(String s) =>
      _name.hasMatch(s) ? DriverName._(s) : null;

  @override
  bool operator ==(Object other) => other is DriverName && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

/// The lines of a decision the logbook reads, after its parent line and up
/// to the first empty line. An `Allow` names the driver that may take it,
/// the instant it stops being takeable, whether it is a live permission, and
/// the entries the driver may get; a deny writes no lines, so its empty line follows the parent.
sealed class DecisionHead {
  const DecisionHead();
}

/// An `Allow`'s head: `driver <name>`, `valid-until <milliseconds>`,
/// `live-text` when it is a live permission, then a `reads <id>` line for each
/// entry the driver may get, in order.
final class AllowHead extends DecisionHead {
  AllowHead._(this.driver, this.validUntil, this.reads, this.liveText);

  /// [validUntil] as UTC, to the millisecond, and [reads] in its iteration
  /// order. Throws [ArgumentError] when [validUntil] is before 1970, which
  /// [DecisionBody.parse] can't read back.
  factory AllowHead(
    DriverName driver,
    DateTime validUntil, {
    required Set<ObjectId> reads,
    bool liveText = false,
  }) {
    if (validUntil.millisecondsSinceEpoch < 0) {
      throw ArgumentError.value(validUntil, 'validUntil', 'is before 1970');
    }
    return AllowHead._(
      driver,
      DateTime.fromMillisecondsSinceEpoch(
        validUntil.millisecondsSinceEpoch,
        isUtc: true,
      ),
      List.unmodifiable(reads),
      liveText,
    );
  }

  final DriverName driver;

  /// The last instant a take is accepted, by the logbook's clock.
  final DateTime validUntil;

  /// The entries the driver may `get` under this Allow, possibly none, each
  /// once, in the order written.
  final List<ObjectId> reads;

  /// Whether this is a live permission: its proposal is another `Allow`, and
  /// whoever takes it is passed the live text of the call that `Allow`
  /// started.
  final bool liveText;
}

/// A deny's head, which has no lines.
final class DenyHead extends DecisionHead {
  const DenyHead._();

  static const deny = DenyHead._();
}

/// The body of an [Kind.flightDirectorDecisionOnAction] entry: the proposal it
/// attaches to, its [DecisionHead], an empty line, and the flight director's own
/// bytes after it.
final class DecisionBody {
  const DecisionBody._(this.proposal, this.head, this.rest);

  factory DecisionBody(ObjectId proposal, DecisionHead head, Uint8List rest) =>
      DecisionBody._(proposal, head, _frozen(rest));

  final ObjectId proposal;
  final DecisionHead head;

  /// The flight director's bytes after the head's empty line, which the logbook
  /// never reads; an unmodifiable copy.
  final Uint8List rest;

  static const _driver = 'driver ';
  static const _validUntil = 'valid-until ';
  static const _liveText = 'live-text';
  static const _reads = 'reads ';

  /// The largest millisecond count a [DateTime] holds.
  static const _maxMs = 8640000000000000;

  /// [body] read back; null when it has no parent line, no empty line ending
  /// the head, or a head that is neither empty nor a whole [AllowHead].
  static DecisionBody? parse(Uint8List body) {
    final attached = AttachedBody.parse(body);
    if (attached == null) return null;
    final headLines = <String>[];
    var after = attached.rest;
    while (true) {
      final read = firstLine(after);
      if (read == null) return null;
      final (line, next) = read;
      after = next;
      if (line.isEmpty) break;
      headLines.add(line);
    }
    final head = switch (headLines) {
      [] => DenyHead.deny,
      [final driverLine, final untilLine, _liveText, ...final readsLines] =>
        _allow(driverLine, untilLine, readsLines, liveText: true),
      [final driverLine, final untilLine, ...final readsLines] => _allow(
        driverLine,
        untilLine,
        readsLines,
        liveText: false,
      ),
      _ => null,
    };
    return head == null
        ? null
        : DecisionBody._(attached.parent, head, _frozen(after));
  }

  static AllowHead? _allow(
    String driverLine,
    String untilLine,
    List<String> readsLines, {
    required bool liveText,
  }) {
    if (!driverLine.startsWith(_driver) || !untilLine.startsWith(_validUntil)) {
      return null;
    }
    final driver = DriverName.parse(driverLine.substring(_driver.length));
    final ms = naturalNumber(untilLine.substring(_validUntil.length));
    if (driver == null || ms == null || ms > _maxMs) return null;
    final reads = <ObjectId>{};
    for (final line in readsLines) {
      if (!line.startsWith(_reads)) return null;
      final id = ObjectId.parse(line.substring(_reads.length));
      if (id == null || !reads.add(id)) return null;
    }
    return AllowHead._(
      driver,
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      List.unmodifiable(reads),
      liveText,
    );
  }

  Uint8List encode() => AttachedBody(
    proposal,
    Uint8List.fromList([
      ...ascii.encode(switch (head) {
        AllowHead(
          :final driver,
          :final validUntil,
          :final reads,
          :final liveText,
        ) =>
          [
            '$_driver$driver\n',
            '$_validUntil${validUntil.millisecondsSinceEpoch}\n',
            if (liveText) '$_liveText\n',
            for (final id in reads) '$_reads${id.hex}\n',
            '\n',
          ].join(),
        DenyHead() => '\n',
      }),
      ...rest,
    ]),
  ).encode();
}

/// The body of a [Kind.driverProcessServing] or [Kind.driverProcessStopped]
/// entry: `driver <name>`, the driver the entry speaks for, then the
/// flight director's lines, which the logbook never reads. For a suit's driver
/// it is the driver derived from the suit, so the logbook checks the
/// sender against the sender table without knowing suits.
final class DriverHeadedBody {
  const DriverHeadedBody._(this.driver, this.rest);

  factory DriverHeadedBody(DriverName driver, Uint8List rest) =>
      DriverHeadedBody._(driver, _frozen(rest));

  final DriverName driver;

  /// The bytes after the driver line, which the logbook never reads; an
  /// unmodifiable copy.
  final Uint8List rest;

  static const _driver = 'driver ';

  /// [body] read back; null unless its first line is a whole
  /// `driver <name>`.
  static DriverHeadedBody? parse(Uint8List body) {
    final read = firstLine(body);
    if (read == null) return null;
    final (driverLine, rest) = read;
    if (!driverLine.startsWith(_driver)) return null;
    return switch (DriverName.parse(driverLine.substring(_driver.length))) {
      final driver? => DriverHeadedBody(driver, rest),
      null => null,
    };
  }

  Uint8List encode() =>
      Uint8List.fromList([...ascii.encode('$_driver$driver\n'), ...rest]);
}

/// An unmodifiable copy of [bytes], so a body never shares the buffer it
/// was read from or built with.
Uint8List _frozen(Uint8List bytes) =>
    Uint8List.fromList(bytes).asUnmodifiableView();
