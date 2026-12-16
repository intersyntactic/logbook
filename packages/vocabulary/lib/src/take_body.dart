import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'body_lines.dart';
import 'kind.dart';
import 'user_id.dart';

/// Sixteen random bytes a driver's process mints once at start and names
/// in each take, so the logbook tells one process's takes from another's.
final class TakeNonce {
  const TakeNonce._(this.hex);

  static const length = 16;

  /// The nonce as [length] bytes in lowercase hex, the form it is written
  /// and compared in.
  final String hex;

  static final _hex = RegExp('^[0-9a-f]{${length * 2}}\$');

  /// A fresh nonce from a secure random source. There is no way to pass
  /// another source, so no nonce can be predicted; a fixed one comes only
  /// from [parse].
  factory TakeNonce.generate() {
    final source = Random.secure();
    return TakeNonce._(
      List.generate(
        length,
        (_) => source.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
    );
  }

  /// [s] as a nonce: [length] bytes in lowercase hex. Null otherwise.
  static TakeNonce? parse(String s) => _hex.hasMatch(s) ? TakeNonce._(s) : null;

  Uint8List get bytes => Uint8List.fromList([
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);

  @override
  bool operator ==(Object other) => other is TakeNonce && other.hex == hex;

  @override
  int get hashCode => hex.hashCode;

  @override
  String toString() => hex;
}

/// The body of a [Kind.take] entry: `user <uid>` and `nonce <hex>`, and
/// nothing else.
final class TakeBody {
  const TakeBody(this.user, this.nonce);

  /// The uid of the user taking, which the logbook checks against the
  /// writer's own.
  final UserId user;
  final TakeNonce nonce;

  static const _user = 'user ';
  static const _nonce = 'nonce ';

  /// [body] read back; null unless it is exactly the two lines.
  static TakeBody? parse(Uint8List body) {
    final lines = twoPrefixedLines(body, _user, _nonce);
    if (lines == null) return null;
    final (userText, nonceText) = lines;
    return switch ((userIdText(userText), TakeNonce.parse(nonceText))) {
      (final user?, final nonce?) => TakeBody(user, nonce),
      _ => null,
    };
  }

  Uint8List encode() =>
      ascii.encode('$_user${user.number}\n$_nonce${nonce.hex}\n');

  @override
  bool operator ==(Object other) =>
      other is TakeBody && other.user == user && other.nonce == nonce;

  @override
  int get hashCode => Object.hash(user, nonce);
}
