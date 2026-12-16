import 'dart:convert';
import 'dart:typed_data';

import 'user_id.dart';

/// The first line of [bytes] without its newline, and what follows it; null
/// when [bytes] has no newline or the line is not ASCII.
(String, Uint8List)? firstLine(Uint8List bytes) {
  final newline = bytes.indexOf(0x0a);
  if (newline < 0) return null;
  final line = Uint8List.sublistView(bytes, 0, newline);
  if (line.any((b) => b > 0x7f)) return null;
  return (ascii.decode(line), Uint8List.sublistView(bytes, newline + 1));
}

/// What follows [firstPrefix] and [secondPrefix] when [bytes] is exactly two
/// newline-ended ASCII lines that start with them; null otherwise.
(String, String)? twoPrefixedLines(
  Uint8List bytes,
  String firstPrefix,
  String secondPrefix,
) {
  if (firstLine(bytes) case (final first, final afterFirst)
      when first.startsWith(firstPrefix)) {
    if (firstLine(afterFirst) case (final second, final afterSecond)
        when afterSecond.isEmpty && second.startsWith(secondPrefix)) {
      return (
        first.substring(firstPrefix.length),
        second.substring(secondPrefix.length),
      );
    }
  }
  return null;
}

final _natural = RegExp(r'^(0|[1-9][0-9]{0,15})$');

/// [s] as a non-negative integer written one way only: digits, no sign, no
/// leading zero, at most 16 of them so it fits a Dart int. Null otherwise.
int? naturalNumber(String s) => _natural.hasMatch(s) ? int.parse(s) : null;

/// [s] as a user id: a [naturalNumber] that [UserId.parse] takes. Null
/// otherwise.
UserId? userIdText(String s) => switch (naturalNumber(s)) {
  final n? => UserId.parse(n),
  null => null,
};
