/// Adds entries to a record from a process of its own, for the test that
/// processes writing one record take turns. Arguments: the record's
/// directory and how many to add. Prints `open` once it can add.
library;

import 'dart:io';
import 'dart:typed_data';

import 'test_writer.dart';

Future<void> main(List<String> args) async {
  final record = openForTest(Directory(args[0]))!;
  stdout.writeln('open');
  await stdout.flush();
  for (var i = 0; i < int.parse(args[1]); i++) {
    record.add(Uint8List.fromList('other $i'.codeUnits));
  }
  record.close();
}
