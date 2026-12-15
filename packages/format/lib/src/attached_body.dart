import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart';

/// The body of an entry whose kind attaches: its parent entry's id on the
/// first line, then whatever the kind carries.
final class AttachedBody {
  const AttachedBody(this.parent, this.rest);

  /// The entry this one attaches to.
  final ObjectId parent;

  /// The bytes after the parent line.
  final Uint8List rest;

  /// [body] read back; null unless its first line is an entry's id.
  static AttachedBody? parse(Uint8List body) {
    final nl = body.indexOf(0x0a);
    if (nl < 0) return null;
    return switch (ObjectId.parse(
      ascii.decode(Uint8List.sublistView(body, 0, nl), allowInvalid: true),
    )) {
      final parent? => AttachedBody(
        parent,
        Uint8List.sublistView(body, nl + 1),
      ),
      null => null,
    };
  }

  Uint8List encode() =>
      Uint8List.fromList([...ascii.encode('${parent.hex}\n'), ...rest]);
}
