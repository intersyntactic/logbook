import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';

import 'body_lines.dart';
import 'write_answer.dart';

/// All of a reply's text so far, which the logbook service passes to one
/// driver and never records. Empty text takes back what was shown.
final class LiveText {
  const LiveText._(this.text, this.bytes);

  /// The most bytes of UTF-8 a text may be.
  static const maxBytes = 64 << 10;

  /// [text], or null when it is over [maxBytes] or holds half a surrogate
  /// pair, which UTF-8 can't carry.
  static LiveText? of(String text) {
    // Each UTF-16 unit is a byte or more, so this is over without encoding.
    if (text.length > maxBytes) return null;
    // A rune is a whole character, so a surrogate among them is half a pair.
    if (text.runes.any((rune) => rune >= 0xd800 && rune <= 0xdfff)) return null;
    final bytes = utf8.encode(text);
    if (bytes.length > maxBytes) return null;
    return LiveText._(text, bytes.asUnmodifiableView());
  }

  /// [bytes] read back; null unless they are at most [maxBytes] of UTF-8.
  static LiveText? parse(Uint8List bytes) {
    if (bytes.length > maxBytes) return null;
    final String decoded;
    try {
      decoded = utf8.decode(bytes);
    } on FormatException {
      return null;
    }
    // Decoding drops a byte order mark at the start, which is part of the
    // text here.
    final marked = switch (bytes) {
      [0xef, 0xbb, 0xbf, ...] => true,
      _ => false,
    };
    return LiveText._(
      marked ? '\uFEFF$decoded' : decoded,
      Uint8List.fromList(bytes).asUnmodifiableView(),
    );
  }

  final String text;

  /// [text] as UTF-8, which can't be changed.
  final Uint8List bytes;

  @override
  bool operator ==(Object other) => other is LiveText && other.text == text;

  @override
  int get hashCode => text.hashCode;
}

/// The request that passes [text] on, for the model call that [call], an
/// `Allow`, started: `live <call> <length>`, then the text's [LiveText.bytes].
/// Sent on the write socket. No kind has a space in it, so its first line is
/// never an entry's.
final class LiveTextRequest {
  const LiveTextRequest(this.call, this.text);

  final ObjectId call;
  final LiveText text;

  static const _live = 'live ';

  /// The longest request there is: the first line of a text of
  /// [LiveText.maxBytes], and that text.
  static const maxBytes = _live.length + 64 + 1 + 5 + 1 + LiveText.maxBytes;

  /// Whether [request] is meant as one of these, whole or not, and never an
  /// entry to record.
  static bool starts(Uint8List request) {
    if (request.length < _live.length) return false;
    for (var i = 0; i < _live.length; i++) {
      if (request[i] != _live.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// [request] read back; null unless it is the form [encode] writes, with
  /// as many bytes of text as it says.
  static LiveTextRequest? parse(Uint8List request) {
    if (!starts(request)) return null;
    final read = firstLine(request);
    if (read == null) return null;
    final (line, bytes) = read;
    return switch (line.substring(_live.length).split(' ')) {
      [final id, final length] when naturalNumber(length) == bytes.length =>
        switch ((ObjectId.parse(id), LiveText.parse(bytes))) {
          (final call?, final text?) => LiveTextRequest(call, text),
          _ => null,
        },
      _ => null,
    };
  }

  Uint8List encode() => Uint8List.fromList([
    ...ascii.encode('$_live${call.hex} ${text.bytes.length}\n'),
    ...text.bytes,
  ]);
}

/// The one line a [LiveTextRequest] is answered with. Nothing was recorded,
/// whichever it is.
sealed class LiveTextAnswer {
  const LiveTextAnswer();

  /// This answer as the service writes it, without the newline after it.
  String toLine();

  static const _passed = 'passed';
  static const _nobodyListening = 'nobody-listening';

  /// [line], without its newline, as the answer it is; null when it is no
  /// answer the service writes.
  static LiveTextAnswer? parse(String line) => switch (line) {
    _passed => const LiveTextPassed(),
    _nobodyListening => const NobodyListening(),
    _ => switch (WriteAnswer.parse(line)) {
      final WriteRefusal refusal => LiveTextRefused(refusal),
      EntryAdded() || WriteFailure() || null => null,
    },
  };
}

/// `passed`: handed to the listener's connection, or kept as the next text
/// for it until a newer one replaces it. Not that anyone has read it.
final class LiveTextPassed extends LiveTextAnswer {
  const LiveTextPassed();

  @override
  String toLine() => LiveTextAnswer._passed;
}

/// `nobody-listening`: the text was dropped, since the call has no live
/// permission or no driver is listening on it.
final class NobodyListening extends LiveTextAnswer {
  const NobodyListening();

  @override
  String toLine() => LiveTextAnswer._nobodyListening;
}

/// `refused <why>`: the text was dropped, and the sender should send no more
/// for the call.
final class LiveTextRefused extends LiveTextAnswer {
  const LiveTextRefused(this.refusal);

  final WriteRefusal refusal;

  @override
  String toLine() => refusal.toLine();
}
